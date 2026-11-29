import Foundation
import MySQLWire
import os
@testable import StarRocksKit

/// A fake cluster: every connection is a `FakeMySQLServer`; `KILL QUERY <id>` interrupts that connection.
final class FakeCluster: Sendable {
    private struct State {
        var nextID: UInt32 = 100
        var servers: [UInt32: FakeMySQLServer] = [:]
        var handshakeDatabases: [String?] = []
        var kills: [String] = []
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let reply: @Sendable (String) -> FakeMySQLServer.Reply
    /// Seconds to wait before connection N (0-based, in creation order) is handed out.
    private let connectDelays: [Int: Double]

    init(connectDelays: [Int: Double] = [:], reply: @escaping @Sendable (String) -> FakeMySQLServer.Reply) {
        self.connectDelays = connectDelays
        self.reply = reply
    }

    /// Every statement received, grouped by connection in creation order (the fake server answers
    /// `SET` itself, so its own query log is the complete record).
    var statements: [String] {
        let servers = state.withLockUnchecked { $0.servers }
        return servers.keys.sorted().flatMap { servers[$0]?.queries ?? [] }
    }
    var handshakeDatabases: [String?] { state.withLockUnchecked { $0.handshakeDatabases } }
    var kills: [String] { state.withLockUnchecked { $0.kills } }
    /// Every statement received, one list per connection in creation order.
    var statementsByConnection: [[String]] {
        let servers = state.withLockUnchecked { $0.servers }
        return servers.keys.sorted().map { servers[$0]?.queries ?? [] }
    }

    var transportFactory: TransportFactory {
        { [self] _, _ in
            let id = state.withLockUnchecked { state -> UInt32 in
                state.nextID += 1
                return state.nextID
            }
            if let delay = connectDelays[Int(id) - 101] { try await Task.sleep(for: .milliseconds(Int(delay * 1000))) }
            let server = FakeMySQLServer(connectionID: id) { [self] sql in
                if sql.hasPrefix("KILL QUERY "), let target = UInt32(sql.dropFirst(11)) {
                    state.withLockUnchecked { (state: inout State) -> FakeMySQLServer? in
                        state.kills.append(sql)
                        return state.servers[target]
                    }?.interrupt()
                    return .packets([FakeMySQLServer.ok()])
                }
                return reply(sql)
            }
            state.withLockUnchecked { $0.servers[id] = server }
            return HandshakeRecorder(server: server, cluster: self)
        }
    }

    fileprivate func record(database: String?) {
        state.withLockUnchecked { $0.handshakeDatabases.append(database) }
    }

    static func rows(_ value: String) -> [[UInt8]] {
        FakeMySQLServer.resultSet([("v", .varString)], [[value]])
    }
}

/// Records the database requested in each handshake.
private final class HandshakeRecorder: ByteTransport, @unchecked Sendable {
    let server: FakeMySQLServer
    let cluster: FakeCluster
    private var sawHandshake = false

    init(server: FakeMySQLServer, cluster: FakeCluster) {
        self.server = server
        self.cluster = cluster
    }

    func send(_ bytes: [UInt8]) async throws {
        if !sawHandshake {
            sawHandshake = true
            var framer = PacketFramer()
            framer.append(bytes)
            if let packet = try framer.nextPacket() { cluster.record(database: Self.database(in: packet.payload)) }
        }
        try await server.send(bytes)
    }

    func receive() async throws -> [UInt8] { try await server.receive() }
    func close() { server.close() }

    static func database(in payload: [UInt8]) -> String? {
        var reader = PayloadReader(payload)
        guard let capabilities = try? Capabilities(rawValue: reader.readUInt32()), (try? reader.skip(4 + 1 + 23)) != nil else { return nil }
        _ = try? reader.readNullTerminatedString()
        _ = try? reader.readLengthEncodedBytes()
        guard capabilities.contains(.connectWithDB) else { return nil }
        return try? reader.readNullTerminatedString()
    }
}

/// Waits (up to 5 s) until `condition` holds. Used instead of a fixed sleep before cancelling: on a slow CI
/// runner a run may still be connecting after 100 ms, and Stop then prevents the statement instead.
func waitUntil(_ what: String, _ condition: @Sendable () async -> Bool) async throws {
    for _ in 0..<500 {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw StarRocksError(.timeout, "Timed out waiting until \(what)")
}
