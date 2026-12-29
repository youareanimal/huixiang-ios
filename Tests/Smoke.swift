import Foundation

@main enum Smoke {
    static func main() throws {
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
