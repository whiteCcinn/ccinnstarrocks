import Foundation
import MySQLWire
import os
import Testing
@testable import StarRocksKit

@Suite("Session and cancellation regressions")
struct SessionRegressionTests {
    private func connect(_ cluster: FakeCluster, database: String? = nil, poolSize: Int = 1) async throws -> StarRocksClient {
        let configuration = ConnectionConfiguration(endpoint: Endpoint(host: "fake"), username: "root", database: database, connectTimeout: 2)
        return try await StarRocksClient.connect(configuration, poolSize: poolSize, transportFactory: cluster.transportFactory)
    }

    @Test func cancelledBeforeSendingDoesNotKillTheNextQuery() async throws {
        let cluster = FakeCluster { sql in sql.contains("slow") ? .delayed(FakeCluster.rows("slow"), seconds: 0.4) : .packets(FakeCluster.rows("ok")) }
        let client = try await connect(cluster)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await client.query("SELECT 'cancelled'")
        }
        _ = try? await cancelled.value
        // The pool's only connection is reused by an unrelated query; it must not be killed.
        let result = try await client.query("SELECT 'slow'")
        #expect(result.last?.scalar == "slow")
        #expect(!cluster.statements.contains { $0.hasPrefix("KILL") })
        await client.close()
    }

    /// Stop pressed while the editor is still connecting used to be ignored (no running statement yet), so
    /// the statement ran anyway.
    @Test func cancelWhileConnectingStopsTheRunBeforeItIsSent() async throws {
        // Connection 1 is the session's own connection: its connect takes 1 s.
        let cluster = FakeCluster(connectDelays: [1: 1.0]) { sql in sql.contains("long") ? .hang : .packets(FakeCluster.rows("ok")) }
        let client = try await connect(cluster)
        let session = client.openSession()
        let long = Task { try await session.run("SELECT 'long'") }
        try await waitUntil("the run is connecting") { await session.isBusy }
        #expect(await !session.isStatementRunning)
        await session.cancel(graceSeconds: 0.2)
        await #expect { _ = try await long.value } throws: { ($0 as? StarRocksError)?.kind == .cancelled }
        #expect(!cluster.statements.contains { $0.contains("long") }, "the cancelled statement never reached the server")
        #expect(!cluster.statements.contains { $0.hasPrefix("KILL") })
        // The request applied to that run only: the next statement runs normally.
        #expect(try await session.run("SELECT 'next'").last?.scalar == "ok")
        await session.close()
        await client.close()
    }

    /// The task is cancelled while its answer arrives: the cancellation closed the socket, so the connection must not go
    /// back to the pool for the next caller to fail on.
    @Test func aQueryAnsweredAsItIsCancelledDoesNotPoisonThePool() async throws {
        let running = OSAllocatedUnfairLock<Task<[ResultSet], any Error>?>(initialState: nil)
        let cluster = FakeCluster { sql in
            if sql.contains("cancelled meanwhile") { running.withLock { $0 }?.cancel() }
            return .packets(FakeCluster.rows("ok"))
        }
        let client = try await connect(cluster)
        for _ in 0..<3 {
            let query = Task {
                // Until the test has the task to cancel.
                while running.withLock({ $0 }) == nil { await Task.yield() }
                return try await client.query("SELECT 'cancelled meanwhile'")
            }
            running.withLock { $0 = query }
            _ = try? await query.value
            running.withLock { $0 = nil }
            let next = try await client.query("SELECT 'next'")
            #expect(next.last?.scalar == "ok")
        }
        await client.close()
    }

    @Test func lateCancelDoesNotCloseTheNextRun() async throws {
        let cluster = FakeCluster { sql in
            if sql.contains("first") { return .hang }
            if sql.contains("second") { return .delayed(FakeCluster.rows("second"), seconds: 0.8) }
            return .packets(FakeCluster.rows("ok"))
        }
        let client = try await connect(cluster)
        let session = client.openSession()
        let first = Task { try await session.run("SELECT 'first'") }
        try await waitUntil("the statement runs") { await session.isStatementRunning }
        let cancel = Task { await session.cancel(graceSeconds: 0.3) }
        await #expect { _ = try await first.value } throws: { ($0 as? StarRocksError)?.kind == .cancelled }
        // Re-run immediately on the same connection; the pending cancel's grace period expires meanwhile.
        let second = try await session.run("SELECT 'second'")
        #expect(second.last?.scalar == "second")
        await cancel.value
        #expect(try await session.run("SELECT 3").last?.scalar == "ok")
        await session.close()
        await client.close()
    }

    @Test func reconnectAfterSetCatalogKeepsTheSessionContext() async throws {
        let cluster = FakeCluster { _ in .packets([FakeMySQLServer.ok()]) }
        let client = try await connect(cluster, database: "sales")
        let session = client.openSession()
        _ = try await session.run("SET CATALOG hive")
        _ = try await session.run("SET query_timeout = 600")
        #expect(await session.database == nil)
        // Force a reconnect.
        if let id = await session.connectionID { _ = id }
        await session.close()
        _ = try await session.run("SELECT 1")
        let last = cluster.handshakeDatabases.last ?? "unset"
        #expect(last == nil, "the profile database must not be requested in another catalog")
        let replay = cluster.statements.suffix(3)
        #expect(replay.contains("SET CATALOG `hive`"))
        #expect(replay.contains("SET query_timeout = 600"))
        #expect(!cluster.statements.contains { $0.hasPrefix("USE") })
        await client.close()
    }

    @Test func rejectedConcurrentRunKeepsStopWorking() async throws {
        let cluster = FakeCluster { sql in sql.contains("long") ? .hang : .packets(FakeCluster.rows("ok")) }
        let client = try await connect(cluster)
        let session = client.openSession()
        let long = Task { try await session.run("SELECT 'long'") }
        try await waitUntil("the statement runs") { await session.isStatementRunning }
        await #expect { _ = try await session.run("SELECT 2") } throws: { ($0 as? StarRocksError)?.kind == .busy }
        #expect(await session.runningConnectionID != nil, "the rejected run must not clear the running statement")
        await session.cancel(graceSeconds: 1)
        await #expect { _ = try await long.value } throws: { ($0 as? StarRocksError)?.kind == .cancelled }
        await session.close()
        await client.close()
    }

    @Test func classifiesSessionStatements() {
        #expect(SessionContextChange.parse("SET query_timeout = 10") == .sessionVariable("SET query_timeout = 10"))
        #expect(SessionContextChange.parse("set role all") == .sessionVariable("set role all"))
        #expect(SessionContextChange.parse("SET GLOBAL query_timeout = 10") == nil)
        #expect(SessionContextChange.parse("SET PASSWORD = PASSWORD('x')") == nil)
        #expect(SessionContextChange.parse("set @@global.x = 1") == nil)
        // 1.3.2: global assignments are never replayed after a reconnect, however they are spelled.
        for global in ["SET @@global .query_timeout = 301", "SET @@global/*c*/.query_timeout = 301", "SET @@global\n.query_timeout = 301",
                       "SET query_mem_limit = 0, @@global .query_timeout = 301", "SET a = 1, GLOBAL b = 2", "SET @@`global`.x = 1",
                       "SET /* c */ GLOBAL x = 1"] {
            #expect(SessionContextChange.parse(global) == nil, "\(global.debugDescription)")
        }
    }
}

@Suite("Cancelled connects")
struct CancelledConnectTests {
    @Test func preCancelledNetworkConnectFailsFast() async throws {
        let started = ContinuousClock.now
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await Transports.network(Endpoint(host: "127.0.0.1", port: 9), TransportOptions(connectTimeout: 30))
        }
        await #expect { _ = try await task.value } throws: { ($0 as? StarRocksError)?.kind == .cancelled }
        // A cancelled connect must not wait for the 30 s connect timeout. The bound stays below it but leaves room for a
        // busy CI runner, where the task itself can wait many seconds for a thread.
        #expect(ContinuousClock.now - started < .seconds(25))
    }

    @Test func cancelledCheckoutReservesNoSlot() async throws {
        let cluster = FakeCluster { _ in .packets(FakeCluster.rows("ok")) }
        let configuration = ConnectionConfiguration(endpoint: Endpoint(host: "fake"), username: "root", connectTimeout: 2)
        let pool = ConnectionPool(maxSize: 1) { try await MySQLConnection.connect(configuration, transportFactory: cluster.transportFactory) }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await pool.checkout()
        }
        await #expect { _ = try await task.value } throws: { ($0 as? StarRocksError)?.kind == .cancelled }
        #expect(await pool.statistics.open == 0)
    }
}
