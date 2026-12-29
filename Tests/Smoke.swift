import Foundation

@main enum Smoke {
    static func main() throws {
        recoveryAndChat()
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
