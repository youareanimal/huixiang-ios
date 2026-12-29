//! A single owner thread per connection. Swift copies frames at the ABI boundary.
//! First byte: 1 outgoing audio, 2 incoming audio, otherwise UTF-8 JSON.
use futures::StreamExt;
use serde_json::{json, Value};
use std::{
    sync::mpsc,
    time::{SystemTime, UNIX_EPOCH},
};
use tokio::sync::mpsc as channel;
use tsclientlib::{
    data, events::Event, prelude::*, ChannelId, ClientId, Connection, DisconnectOptions, Identity,
    MessageTarget, StreamItem,
};
use tsproto_packets::packets::{AudioData, CodecType, OutAudio};
type Output = mpsc::SyncSender<Vec<u8>>;
pub struct Link {
    tx: channel::Sender<Vec<u8>>,
    rx: mpsc::Receiver<Vec<u8>>,
}
fn emit(out: &Output, v: Value) {
    let _ = out.try_send(v.to_string().into_bytes());
}
fn text<'a>(v: &'a Value, key: &str) -> &'a str {
    v[key].as_str().unwrap_or("")
}
fn uid(s: &data::Connection, id: ClientId) -> String {
    s.clients
        .get(&id)
        .and_then(|c| c.uid.as_deref())
        .map(ToString::to_string)
        .unwrap_or_default()
}
fn tree(s: &data::Connection, parent: ChannelId, depth: u8) -> Vec<Value> {
    if depth > 24 {
        return vec![];
    }
    let mut channels: Vec<_> = s
        .channels
        .values()
        .filter(|ch| ch.parent == parent)
        .collect();
    channels.sort_by_key(|ch| ch.id.0);
    let mut previous = ChannelId(0);
    let mut result = vec![];
    while !channels.is_empty() {
        let pos = channels
            .iter()
            .position(|ch| ch.order == previous)
            .unwrap_or(0);
        let ch = channels.remove(pos);
        previous = ch.id;
        let clients:Vec<_>=s.clients.values().filter(|c|c.channel==ch.id).map(|c|json!({
            "id":c.id.0,"nickname":c.name,"uid":uid(s,c.id),"talking":false,
            "inputMuted":c.input_muted,"outputMuted":c.output_muted,"away":c.away_message.is_some()
        })).collect();
        result.push(json!({"id":ch.id.0,"codec":ch.codec as u8,"name":ch.name,"topic":ch.topic.as_deref().unwrap_or(""),
            "password":ch.has_password.unwrap_or(false),"spacer":false,"clients":clients,"children":tree(s,ch.id,depth+1)}));
    }
    result
}
fn snapshot(s: &data::Connection, out: &Output) {
    if let Some(me) = s.clients.get(&s.own_client) {
        emit(
            out,
            json!({"t":"state","phase":"connected","serverName":s.server.name,
            "ownId":s.own_client.0,"ownChannel":me.channel.0,"away":me.away_message.is_some(),
            "inputMuted":me.input_muted,"outputMuted":me.output_muted,"tree":tree(s,ChannelId(0),0)}),
        );
    }
}
type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;
fn command(con: &mut Connection, bytes: &[u8]) -> Result<()> {
    if bytes.first() == Some(&1) && bytes.len() >= 2 {
        let codec = if bytes[1] == 5 {
            CodecType::OpusMusic
        } else {
            CodecType::OpusVoice
        };
        if con.can_send_audio() {
            con.send_audio(OutAudio::new(&AudioData::C2S {
                id: 0,
                codec,
                data: &bytes[2..],
            }))?;
        }
        return Ok(());
    }
    let v: Value = serde_json::from_slice(bytes)?;
    let s = con.get_state()?;
    let packet = match text(&v, "t") {
        "channel" => {
            use tsclientlib::{messages::c2s, ChannelType, Reason};
            match text(&v, "act") {
                "create" => {
                    let kind = match text(&v, "kind") {
                        "permanent" => ChannelType::Permanent,
                        "semi" => ChannelType::SemiPermanent,
                        _ => ChannelType::Temporary,
                    };
                    let mut opts = data::ChannelOptions::new(text(&v, "name"))
                        .channel_type(kind)
                        .parent_id(ChannelId(v["parent"].as_u64().unwrap_or(0)));
                    if v["password"] == true {
                        opts = opts.password(text(&v, "newPassword"));
                    }
                    s.server.add_channel(opts)
                }
                "edit" | "delete" => {
                    let channel_id = ChannelId(v["cid"].as_u64().ok_or("频道无效")?);
                    let channel = s.channels.get(&channel_id).ok_or("频道已不存在")?;
                    if v["act"] == "edit" {
                        channel.edit().set_name(text(&v, "name")).to_packet()
                    } else {
                        c2s::OutChannelDeletePart {
                            channel_id,
                            force: false,
                        }
                        .to_packet()
                    }
                }
                "kick" | "ban" => {
                    let client_id = ClientId(u16::try_from(v["clid"].as_u64().ok_or("成员无效")?)?);
                    let client = s.clients.get(&client_id).ok_or("成员已离开")?;
                    if uid(s, client_id) != text(&v, "expectedUID")
                        || text(&v, "expectedUID").is_empty()
                    {
                        return Err("成员身份已变化".into());
                    }
                    let reason = text(&v, "reason");
                    if v["act"] == "kick" {
                        client
                            .kick(Reason::KickServer)
                            .set_reason_message(reason)
                            .to_packet()
                    } else {
                        let seconds = v["seconds"]
                            .as_i64()
                            .filter(|n| *n > 0)
                            .ok_or("封禁时间无效")?;
                        c2s::OutBanClientPart {
                            client_id,
                            time: Some(time::Duration::seconds(seconds)),
                            ban_reason: Some(reason.into()),
                        }
                        .to_packet()
                    }
                }
                _ => return Err("不支持的管理操作".into()),
            }
        }
        "join" => {
            let own = s.clients.get(&s.own_client).ok_or("尚未加入服务器")?;
            let mut mv = own.client_move(ChannelId(v["cid"].as_u64().ok_or("频道无效")?));
            let pwd = text(&v, "password");
            if !pwd.is_empty() {
                mv = mv.set_password(pwd)
            }
            mv.to_packet()
        }
        "mute" => s
            .client_update()
            .set_input_muted(v["input"] == true)
            .set_output_muted(v["output"] == true)
            .to_packet(),
        "away" => s
            .client_update()
            .set_away(if v["away"] == true {
                Some("暂离")
            } else {
                None
            })
            .to_packet(),
        "poke" => s.send_message(
            MessageTarget::Poke(ClientId(v["clid"].as_u64().ok_or("成员无效")? as u16)),
            "戳了你一下",
        ),
        "say" => {
            let target = match v["client"].as_u64().unwrap_or(0) {
                0 => MessageTarget::Channel,
                id => MessageTarget::Client(ClientId(id as u16)),
            };
            s.send_message(target, text(&v, "text"))
        }
        _ => return Ok(()),
    };
    packet.send_with_result(con)?;
    Ok(())
}
async fn run(config: Value, mut rx: channel::Receiver<Vec<u8>>, out: &Output) -> Result<()> {
    let host = text(&config, "host");
    let port = config["port"].as_u64().ok_or("端口无效")?;
    let addr = if host.contains(':') {
        format!("[{host}]:{port}")
    } else {
        format!("{host}:{port}")
    };
    let id = if let Some(saved) = config["identity"].as_str() {
        serde_json::from_str(saved)?
    } else {
        Identity::create()
    };
    emit(out, json!({"t":"identity","v":serde_json::to_string(&id)?}));
    let mut builder = Connection::build(addr)
        .name(text(&config, "nickname").to_owned())
        .identity(id)
        .input_muted(true);
    for key in ["password", "channel", "channelPassword"] {
        let value = text(&config, key).to_owned();
        if !value.is_empty() {
            builder = match key {
                "password" => builder.password(value),
                "channel" => builder.channel(value),
                _ => builder.channel_password(value),
            };
        }
    }
    let mut con = builder.connect()?;
    let mut subscribed = false;
    loop {
        let item = tokio::select! {
            event=async { con.events().next().await }=>event,
            data=rx.recv()=>{
                if let Some(data)=data {
                    if let Err(e)=command(&mut con,&data){emit(out,json!({"t":"error","error":e.to_string()}));}
                    continue
                }
                let _=con.disconnect(DisconnectOptions::new());
                let _=tokio::time::timeout(std::time::Duration::from_secs(1),con.events().for_each(|_|async{})).await;
                return Ok(())
            }
        };
        match item.ok_or("连接已结束")?? {
            StreamItem::BookEvents(events) => {
                if !subscribed {
                    con.get_state()?
                        .server
                        .set_subscribed(true)
                        .send(&mut con)?;
                    subscribed = true;
                }
                let s = con.get_state()?;
                snapshot(s, out);
                for ev in events {
                    if let Event::Message {
                        target,
                        invoker,
                        message,
                    } = ev
                    {
                        let (mode, peer) = match target {
                            MessageTarget::Poke(_) => {
                                emit(out, json!({"t":"poke","name":invoker.name}));
                                continue;
                            }
                            MessageTarget::Client(id) => (
                                1,
                                uid(
                                    s,
                                    if invoker.id == s.own_client {
                                        id
                                    } else {
                                        invoker.id
                                    },
                                ),
                            ),
                            MessageTarget::Channel => (2, String::new()),
                            _ => continue,
                        };
                        emit(
                            out,
                            json!({"t":"chat","mode":mode,"name":invoker.name,"from":invoker.id.0,"peerUid":peer,
                            "channel":s.clients.get(&s.own_client).map(|c|c.channel.0).unwrap_or(0),"text":message,
                            "time":SystemTime::now().duration_since(UNIX_EPOCH)?.as_millis() as u64}),
                        );
                    }
                }
            }
            StreamItem::DisconnectedTemporarily(_) => {
                subscribed = false;
                emit(out, json!({"t":"recovering"}));
            }
            StreamItem::Audio(p) => {
                if let AudioData::S2C {
                    from, codec, data, ..
                } = p.data().data()
                {
                    let mut frame = vec![2, *codec as u8];
                    frame.extend(from.to_be_bytes());
                    frame.extend_from_slice(data);
                    let _ = out.try_send(frame);
                }
            }
            StreamItem::MessageResult(_, Err(e)) => {
                emit(out, json!({"t":"error","error":e.to_string()}))
            }
            _ => {}
        }
    }
}

// All ABI calls for a handle are serialized by DirectLink. No Swift pointers escape.
#[no_mangle]
pub unsafe extern "C" fn hx_open(data: *const u8, len: usize) -> *mut Link {
    let Ok(config) = serde_json::from_slice(std::slice::from_raw_parts(data, len)) else {
        return std::ptr::null_mut();
    };
    let (tx, commands) = channel::channel(128);
    let (out, rx) = mpsc::sync_channel(256);
    std::thread::spawn(move || {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build();
        let result = runtime.map_err(|e| e.to_string()).and_then(|rt| {
            rt.block_on(run(config, commands, &out))
                .map_err(|e| e.to_string())
        });
        if let Err(reason) = result {
            emit(&out, json!({"t":"disconnect","error":reason}));
        }
    });
    Box::into_raw(Box::new(Link { tx, rx }))
}
#[no_mangle]
pub unsafe extern "C" fn hx_send(link: *mut Link, data: *const u8, len: usize) -> bool {
    (*link)
        .tx
        .try_send(std::slice::from_raw_parts(data, len).to_vec())
        .is_ok()
}
#[no_mangle]
pub unsafe extern "C" fn hx_poll(link: *mut Link, bytes: *mut *mut u8) -> isize {
    match (*link).rx.try_recv() {
        Ok(frame) => {
            let n = frame.len();
            *bytes = Box::into_raw(frame.into_boxed_slice()) as *mut u8;
            n as isize
        }
        Err(mpsc::TryRecvError::Empty) => 0,
        Err(_) => -1,
    }
}
#[no_mangle]
pub unsafe extern "C" fn hx_free(bytes: *mut u8, len: usize) {
    drop(Box::from_raw(std::ptr::slice_from_raw_parts_mut(
        bytes, len,
    )))
}
#[no_mangle]
pub unsafe extern "C" fn hx_close(link: *mut Link) {
    drop(Box::from_raw(link))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn abi_roundtrip() {
        let (tx, mut commands) = channel::channel(2);
        let (out, rx) = mpsc::sync_channel(2);
        let link = Box::into_raw(Box::new(Link { tx, rx }));
        let frame = [1, 4, 0, 255];
        unsafe {
            assert!(hx_send(link, frame.as_ptr(), frame.len()));
            assert_eq!(commands.try_recv().unwrap(), frame);
            let mut ptr = std::ptr::null_mut();
            assert_eq!(hx_poll(link, &mut ptr), 0);
            emit(&out, json!({"t":"chat","text":"回响"}));
            let n = hx_poll(link, &mut ptr);
            assert!(n > 0);
            let v: Value =
                serde_json::from_slice(std::slice::from_raw_parts(ptr, n as usize)).unwrap();
            assert_eq!(v["text"], "回响");
            hx_free(ptr, n as usize);
            drop(out);
            assert_eq!(hx_poll(link, &mut ptr), -1);
            hx_close(link);
            assert!(commands.is_closed());
        }
    }

    #[test]
    fn rejects_invalid_config() {
        let bytes = b"invalid";
        unsafe {
            assert!(hx_open(bytes.as_ptr(), bytes.len()).is_null());
        }
    }
}

#[cfg(test)]
mod transport_test {
    use super::*;
    #[test]
    fn direct_starts_udp_without_gateway() {
        let listener = std::net::UdpSocket::bind(("127.0.0.1", 0)).unwrap();
        listener
            .set_read_timeout(Some(std::time::Duration::from_secs(8)))
            .unwrap();
        let config=json!({"host":"127.0.0.1","port":listener.local_addr().unwrap().port(),"nickname":"Test"}).to_string();
        unsafe {
            let link = hx_open(config.as_ptr(), config.len());
            assert!(!link.is_null());
            let mut buf = [0u8; 2048];
            let packet = listener.recv_from(&mut buf);
            hx_close(link);
            let (length, peer) = packet.unwrap();
            assert!(length > 0 && peer.ip().is_loopback());
        }
    }
}
