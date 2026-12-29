import Foundation

@main enum Smoke {
    static func main() throws {
        recoveryAndChat()
        try cloudChat()
        precondition(Endpoint("example.org")?.port == 9987)
        precondition(Endpoint("ts3server://example.org?port=9999")?.port == 9999)
        precondition(Endpoint("example.org:70000") == nil)
        precondition(Endpoint("https://example.org") == nil)
        precondition(Endpoint("example.org:0") == nil)
        let data = Data(#"""
        {"phase":"connected","serverName":"回响","ownId":1,"ownChannel":3,
        "away":false,"inputMuted":true,"outputMuted":false,"tree":[
        {"id":2,"codec":4,"name":"大厅","topic":"","password":false,"spacer":false,"clients":[],"children":[
        {"id":3,"codec":5,"name":"小队","topic":"","password":true,"spacer":false,"children":[],
        "clients":[{"id":1,"uid":"test","nickname":"guest","away":false,"talking":false,"inputMuted":true,"outputMuted":false}]}]}]}
        """#.utf8)
        let state = try JSONDecoder().decode(Snapshot.self, from: data)
        precondition(state.channels.count == 2)
        precondition(state.current?.clients.first?.id == state.ownId)
        precondition(state.current?.password == true)
    }
}

extension Smoke {
    static func recoveryAndChat() {
        var retry = RetryPolicy()
        let sequence = (0..<7).compactMap { _ in retry.nextDelay() }
        precondition(sequence == [1, 2, 4, 8, 16])
        var log = Transcript()
        let room = Chat(name: "A", text: "one", peerUid: nil, from: 2, channel: 3, mode: 2, time: 20)
        let direct = Chat(name: "B", text: "two", peerUid: "B", from: 3, channel: 1, mode: 1, time: 30)
        let earlier = Chat(name: "C", text: "three", peerUid: nil, from: 4, channel: 3, mode: 2, time: 10)
        log.visible = .channel(3)
        log.append(room, ownID: 1)
        log.append(direct, ownID: 1)
        precondition(log.unread == [.member("B"): 1])
        log.visible = .member("B")
        precondition(log.unread.isEmpty)
        log.merge([earlier, room])
        precondition(log.lines == [earlier, room, direct])
        log.merge([earlier, room])
        precondition(log.lines.count == 3 && log.unread.isEmpty)
        log.append(room, ownID: 2)
        precondition(log.unread.isEmpty)
    }
}

extension Smoke {
    static func cloudChat() throws {
        var inbox = CloudInbox()
        func feed(_ raw: String) throws {
            inbox.apply(try JSONDecoder().decode(CloudEvent.self, from: Data(raw.utf8)))
        }
        try feed(#"{"t":"contacts","items":[{"id":"a","name":"小满","subtitle":"","matrixId":"@a:ts"}],"loading":false}"#)
        try feed(#"{"t":"cloud","phase":"connected","userId":"@me:ts"}"#)
        try feed(#"{"t":"cloudChat","friendId":"a","roomId":"r","peer":"@b:ts","messages":[]}"#)
        precondition(inbox.rooms.isEmpty)
        try feed(#"{"t":"cloudChat","friendId":"a","roomId":"r","peer":"@a:ts","messages":[],"more":true}"#)
        precondition(inbox.rooms["a"] == "r" && inbox.more.contains("r"))
        let event = #"{"t":"cloudMessage","roomId":"r","message":{"id":"2","sender":"@a:ts","body":"你好","time":200,"encrypted":false}}"#
        try feed(event)
        try feed(event)
        try feed(#"{"t":"cloudChat","friendId":"","roomId":"r","messages":[{"id":"1","sender":"@a:ts","body":"早","time":100,"encrypted":false}],"more":false}"#)
        precondition(inbox.unread["r"] == 1 && inbox.lines["r"]?.map(\.id) == ["1","2"])
        inbox.drafts["r"] = " 你好 "
        let first = inbox.prepareSend("r")
        let duplicate = inbox.prepareSend("r")
        precondition(first == "你好" && duplicate == nil)
        try feed(#"{"t":"cloudSend","roomId":"r","ok":false,"errorText":"失败"}"#)
        precondition(inbox.drafts["r"] == " 你好 ")
        _ = inbox.prepareSend("r")
        inbox.drafts["r"] = "下一条"
        try feed(#"{"t":"cloudSend","roomId":"r","ok":true}"#)
        precondition(inbox.drafts["r"] == "下一条")
        try feed(#"{"t":"cloudChat","friendId":"","roomId":"r","encrypted":true,"messages":[]}"#)
        let blocked = inbox.prepareSend("r")
        precondition(blocked == nil)
    }
}
