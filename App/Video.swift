import SwiftUI
import WebRTC
import ReplayKit
import AVFoundation
import Combine

// ReplayKit delivers buffers serially. Preserve the whole application viewport,
// including tall screens and landscape, instead of cropping to a camera aspect ratio.
private final class ScreenFrames {
    let capturer: RTCVideoCapturer
    let source: RTCVideoSource
    private var width = 0
    private var height = 0

    init(capturer: RTCVideoCapturer, source: RTCVideoSource) {
        self.capturer = capturer
        self.source = source
    }

    func consume(_ image: CVPixelBuffer, timestamp: CMTime) {
        let w = CVPixelBufferGetWidth(image)
        let h = CVPixelBufferGetHeight(image)
        guard w > 0, h > 0, timestamp.isNumeric else { return }
        if width != w || height != h {
            width = w
            height = h
            let scale = min(1.0, 1440.0 / Double(max(w, h)))
            let x = max(2, Int32(Double(w) * scale) / 2 * 2)
            let y = max(2, Int32(Double(h) * scale) / 2 * 2)
            source.adaptOutputFormat(toWidth: x, height: y, fps: 15)
        }
        let time = CMTimeConvertScale(timestamp, timescale: 1_000_000_000, method: .default)
        let frame = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: image), rotation: ._0, timeStampNs: time.value)
        source.capturer(capturer, didCapture: frame)
    }
}

private final class PeerListener: NSObject, RTCPeerConnectionDelegate {
    var ice: ((RTCIceCandidate) -> Void)?
    var video: ((RTCVideoTrack) -> Void)?
    var failed: (() -> Void)?
    func peerConnection(_ pc: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) { ice?(candidate) }
    func peerConnection(_ pc: RTCPeerConnection, didAdd receiver: RTCRtpReceiver, streams: [RTCMediaStream]) {
        if let track = receiver.track as? RTCVideoTrack { video?(track) }
    }
    func peerConnection(_ pc: RTCPeerConnection, didChange state: RTCIceConnectionState) {
        if state == .failed { failed?() }
    }
    func peerConnection(_ pc: RTCPeerConnection, didChange state: RTCSignalingState) {}
    func peerConnection(_ pc: RTCPeerConnection, didChange state: RTCIceGatheringState) {}
    func peerConnection(_ pc: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    func peerConnection(_ pc: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ pc: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ pc: RTCPeerConnection) {}
    func peerConnection(_ pc: RTCPeerConnection, didOpen channel: RTCDataChannel) {}
}

@MainActor final class Video: ObservableObject {
    enum Mode: Equatable { case camera, screen, watching(Int) }
    @Published private(set) var mode: Mode?
    @Published private(set) var track: RTCVideoTrack?
    @Published private(set) var status = ""
    @Published var problem = ""
    var signal: ([String: Any]) -> Void = { _ in }
    private lazy var factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        RTCAudioSession.sharedInstance().useManualAudio = true
        RTCAudioSession.sharedInstance().isAudioEnabled = false
        return RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(),
                                        decoderFactory: RTCDefaultVideoDecoderFactory())
    }()
    private var peers: [Int: RTCPeerConnection] = [:]
    private var listeners: [Int: PeerListener] = [:]
    private var early: [Int: [RTCIceCandidate]] = [:]
    private var camera: RTCCameraVideoCapturer?
    private var screen: RTCVideoCapturer?
    private var generation = UUID()
    private let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)

    func reconcile(_ members: Set<Int>) {
        if case .watching(let id) = mode, !members.contains(id) { stop(); return }
        for id in Array(peers.keys) where !members.contains(id) { drop(id) }
    }

    func stop(notify: Bool = true) {
        guard let mode else { return }
        generation = UUID()
        self.mode = nil
        if notify {
            if case .watching = mode { signal(["act":"unwatch"]) }
            else { signal(["act":"stop"]) }
        }
        camera?.stopCapture()
        camera = nil
        if screen != nil { RPScreenRecorder.shared().stopCapture { _ in } }
        screen = nil
        for pc in peers.values { pc.close() }
        peers.removeAll()
        listeners.removeAll()
        early.removeAll()
        track = nil
        status = ""
    }

    private func fail(_ message: String) {
        stop()
        problem = message
    }

    func watch(_ id: Int) {
        stop()
        problem = ""
        mode = .watching(id)
        status = "正在请求画面…"
        signal(["act":"watch","streamer":id])
    }

    func share(camera useCamera: Bool) {
        guard mode == nil else { return }
        problem = ""
        let current = generation
        mode = useCamera ? .camera : .screen
        status = "等待系统授权…"
        let source = useCamera ? factory.videoSource() : factory.videoSource(forScreenCast: true)
        if useCamera { source.adaptOutputFormat(toWidth: 1280, height: 720, fps: 24) }
        let started: (Error?) -> Void = { [weak self] error in
            Task { @MainActor in
                guard let self, current == self.generation else { return }
                if let error { self.fail(error.localizedDescription); return }
                self.track = self.factory.videoTrack(with: source, trackId: "hx-video")
                self.status = "正在发布…"
                self.signal(["act":"share","kind":useCamera ? 1 : 2,
                             "name":useCamera ? "iOS 摄像头" : "回响应用画面","audio":false])
            }
        }
        if useCamera {
            Task {
                let allowed = await AVCaptureDevice.requestAccess(for: .video)
                guard generation == current else { return }
                guard allowed, let device = RTCCameraVideoCapturer.captureDevices().first(where: { $0.position == .front }),
                      let format = RTCCameraVideoCapturer.supportedFormats(for: device)
                        .filter({ $0.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= 24 && $0.maxFrameRate >= 24 } })
                        .min(by: { abs(CMVideoFormatDescriptionGetDimensions($0.formatDescription).width - 1280) <
                                   abs(CMVideoFormatDescriptionGetDimensions($1.formatDescription).width - 1280) })
                else { fail("请检查摄像头权限和设备支持"); return }
                let capturer = RTCCameraVideoCapturer(delegate: source)
                camera = capturer
                capturer.startCapture(with: device, format: format, fps: 24, completionHandler: started)
            }
        } else {
            let recorder = RPScreenRecorder.shared()
            guard recorder.isAvailable else { fail("当前无法共享应用画面"); return }
            recorder.isMicrophoneEnabled = false
            recorder.isCameraEnabled = false
            let capturer = RTCVideoCapturer(delegate: source)
            screen = capturer
            let bridge = ScreenFrames(capturer: capturer, source: source)
            recorder.startCapture(handler: { buffer, kind, error in
                if let error { started(error); return }
                guard kind == .video, let image = CMSampleBufferGetImageBuffer(buffer) else { return }
                bridge.consume(image, timestamp: CMSampleBufferGetPresentationTimeStamp(buffer))
            }, completionHandler: started)
        }
    }

    private func peer(_ id: Int) -> RTCPeerConnection? {
        if let pc = peers[id] { return pc }
        guard peers.count < 8 else { return nil }
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.iceServers = [RTCIceServer(urlStrings: ["stun:turn.teamspeak.com:3478","stun:turn2.teamspeak.com:3478"])]
        let listener = PeerListener()
        guard let pc = factory.peerConnection(with: config, constraints: constraints, delegate: listener) else { return nil }
        listeners[id] = listener
        peers[id] = pc
        listener.ice = { [weak self, weak pc] candidate in
            Task { @MainActor in
                guard let self, let pc, self.peers[id] === pc else { return }
                self.signal(["act":"candidate","to":id,"candidate":candidate.sdp,
                             "mid":candidate.sdpMid ?? "0","mLine":Int(candidate.sdpMLineIndex)])
            }
        }
        listener.video = { [weak self, weak pc] video in
            Task { @MainActor in
                guard let self, let pc, self.peers[id] === pc, self.mode == .watching(id) else { return }
                self.track = video
                self.status = "正在观看"
            }
        }
        listener.failed = { [weak self, weak pc] in
            Task { @MainActor in
                guard let self, let pc, self.peers[id] === pc else { return }
                if self.mode == .watching(id) { self.fail("画面连接失败，请检查网络") }
                else { self.drop(id) }
            }
        }
        return pc
    }

    private func drop(_ id: Int) {
        peers.removeValue(forKey: id)?.close()
        listeners[id] = nil
        early[id] = nil
    }

    private func local(_ pc: RTCPeerConnection, id: Int, offer: Bool) {
        let ready: (RTCSessionDescription?, Error?) -> Void = { [weak self] description, error in
            Task { @MainActor in
                guard let self, self.peers[id] === pc else { return }
                guard let description else { self.fail(error?.localizedDescription ?? "无法协商视频"); return }
                pc.setLocalDescription(description) { [weak self] error in
                    Task { @MainActor in
                        guard let self, self.peers[id] === pc else { return }
                        if let error { self.fail(error.localizedDescription); return }
                        self.signal(["act":offer ? "offer" : "answer","to":id,"sdp":description.sdp])
                    }
                }
            }
        }
        if offer { pc.offer(for: constraints, completionHandler: ready) }
        else { pc.answer(for: constraints, completionHandler: ready) }
    }

    func receive(_ packet: [String:Any], members: Set<Int>) {
        guard let mode, let event = packet["event"] as? String else { return }
        let id = packet["from"] as? Int ?? 0
        switch event {
        case "started": status = "正在共享"
        case "stopped", "ended": stop(notify: false)
        case "failed", "refused": fail(packet["reason"] as? String ?? "服务器拒绝了视频请求")
        case "viewerLeft": if let viewer = packet["viewer"] as? Int { drop(viewer) }
        case "viewer", "reconnect":
            guard mode == .screen || mode == .camera, let track,
                  let viewer = (packet["viewer"] ?? packet["from"]) as? Int, members.contains(viewer) else { return }
            drop(viewer)
            guard let pc = peer(viewer) else { return }
            _ = pc.addTransceiver(of: .audio)
            _ = pc.add(track, streamIds: ["huixiang"])
            local(pc, id: viewer, offer: true)
        case "candidate":
            guard id > 0, peers[id] != nil || mode == .watching(id),
                  let value = packet["candidate"] as? String else { return }
            let ice = RTCIceCandidate(sdp: value, sdpMLineIndex: Int32(clamping: packet["mLine"] as? Int ?? 0),
                                      sdpMid: packet["mid"] as? String ?? "0")
            if let pc = peers[id], pc.remoteDescription != nil { pc.add(ice) { _ in } }
            else if early[id, default: []].count < 64 { early[id, default: []].append(ice) }
        case "offer", "answer":
            let offer = event == "offer"
            let remote: Int
            if case .watching(let streamer) = mode {
                guard offer, id == 0 || id == streamer else { return }
                remote = streamer
            } else {
                guard !offer, peers[id] != nil else { return }
                remote = id
            }
            guard let sdp = packet["sdp"] as? String, let pc = peer(remote) else { return }
            pc.setRemoteDescription(RTCSessionDescription(type: offer ? .offer : .answer, sdp: sdp)) { [weak self] error in
                Task { @MainActor in
                    guard let self, self.peers[remote] === pc else { return }
                    if let error { self.fail(error.localizedDescription); return }
                    for ice in self.early.removeValue(forKey: remote) ?? [] { pc.add(ice) { _ in } }
                    if offer { self.local(pc, id: remote, offer: false) }
                }
            }
        default: break
        }
    }
}

struct VideoSurface: UIViewRepresentable {
    let track: RTCVideoTrack
    func makeUIView(context: Context) -> RTCMTLVideoView {
        let view = RTCMTLVideoView()
        view.videoContentMode = .scaleAspectFit
        track.add(view)
        return view
    }
    func updateUIView(_ view: RTCMTLVideoView, context: Context) {}
}

struct VideoPanel: View {
    @ObservedObject var video: Video
    let snapshot: Snapshot
    var body: some View {
        NavigationStack {
            List {
                if let mode = video.mode {
                    if let track = video.track, mode != .screen {
                        VideoSurface(track: track).id(ObjectIdentifier(track)).frame(height: 300)
                    }
                    Text(video.status)
                    Button("停止视频", role: .destructive) { video.stop() }
                } else {
                    Section {
                        Button("共享摄像头", systemImage: "video") { video.share(camera: true) }
                        Button("共享应用画面", systemImage: "rectangle.on.rectangle") { video.share(camera: false) }
                    } footer: {
                        Text("频道成员可观看。应用画面包含你在回响中打开的聊天和文件。仅共享画面，语音由频道麦克风控制。")
                    }
                    Section("正在直播") {
                        ForEach(snapshot.current?.clients.filter { $0.streaming == true && $0.id != snapshot.ownId } ?? []) { user in
                            Button(user.nickname) { video.watch(user.id) }
                        }
                    }
                }
                if !video.problem.isEmpty { Text(video.problem).foregroundStyle(.orange) }
            }.navigationTitle("视频")
        }
    }
}

struct SharingIndicator: View {
    @ObservedObject var video: Video
    var body: some View {
        if video.mode == .camera || video.mode == .screen {
            HStack {
                Image(systemName: "record.circle.fill").foregroundStyle(.red)
                Text(video.mode == .camera ? "摄像头共享" : "应用画面共享").font(.subheadline)
                Spacer()
                Button("停止", role: .destructive) { video.stop() }.buttonStyle(.glass)
            }.padding(.horizontal).padding(.vertical, 6).glassEffect().padding(.horizontal)
        }
    }
}
