import CcinnStarRocksKit
import Foundation
@testable import StarRocksKit
import Testing
@testable import CcinnStarRocks

/// A window's workspace on an in-memory server, which only the test holds: closing lets go of it as the window does.
@MainActor
private final class OpenWindow {
    let cluster: FakeCluster
    let directory: URL
    let profile = ConnectionProfile(name: "closing")
    private(set) var workspace: WorkspaceModel?
    private weak var leftOver: WorkspaceModel?

    init(reply: @escaping @Sendable (String) -> FakeMySQLServer.Reply = { _ in .packets(FakeCluster.rows("ok")) }) async throws {
        cluster = FakeCluster(reply: reply)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ccinnsr-close-\(UUID().uuidString)", isDirectory: true)
        let configuration = ConnectionConfiguration(endpoint: Endpoint(host: "fake", port: 9030), username: "root", connectTimeout: 10)
        let client = try await StarRocksClient.connect(configuration, poolSize: 2, transportFactory: cluster.transportFactory)
        let workspace = WorkspaceModel(profile: profile, client: client, historyDirectory: directory.appendingPathComponent("History"),
                                       knowledge: KnowledgeStore(directory: directory.appendingPathComponent("Knowledge")))
        self.workspace = workspace
        leftOver = workspace
    }

    var isReleased: Bool { leftOver == nil }

    func close() {
        workspace?.shutdown()
        workspace = nil
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }

    func sent(_ text: String) -> Int { cluster.statements.filter { $0.contains(text) }.count }

    /// Waits (bounded) until `condition` holds.
    @discardableResult
    func eventually(within seconds: Double = 30, _ condition: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return await condition()
    }

    func settle() async {
        for _ in 0..<40 {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// What the history file says now, read as the next window would.
    func history() async -> [String] {
        await QueryHistoryStore(directory: directory.appendingPathComponent("History"), profileID: profile.id).all().map(\.sql)
    }
}

/// Closing a window while a statement of its tabs runs: nothing reaches for a workspace that is gone.
@Suite("Closing a window", .serialized)
@MainActor
struct WindowCloseTests {
    private static let hangs: @Sendable (String) -> FakeMySQLServer.Reply = { sql in
        sql.contains("SLEEP") ? .hang : .packets(FakeCluster.rows("ok"))
    }

    private func sqlTab(_ window: OpenWindow, _ text: String) throws -> SQLTabModel {
        try #require(window.workspace).openSQL(text: text)
    }

    @Test func withNothingRunning() async throws {
        let window = try await OpenWindow()
        defer { window.remove() }
        _ = try sqlTab(window, "SELECT 1")
        await window.settle()
        window.close()
        #expect(await window.eventually { window.isReleased })
    }

    @Test func withAStatementRunning() async throws {
        let window = try await OpenWindow(reply: Self.hangs)
        defer { window.remove() }
        try sqlTab(window, "SELECT SLEEP(60)").runAll()
        #expect(await window.eventually { window.sent("SLEEP") == 1 })
        window.close()
        #expect(await window.eventually { window.isReleased })
        #expect(await window.eventually { await window.history().contains { $0.contains("SLEEP(60)") } }, "what ran is still recorded")
        #expect(await window.eventually { !window.cluster.kills.isEmpty }, "the server stops working on it")
    }

    @Test func withAStatementThatEndsOnTheServerMeanwhile() async throws {
        let window = try await OpenWindow(reply: { sql in
            sql.contains("SLEEP") ? .delayed(FakeCluster.rows("done"), seconds: 0.2) : .packets(FakeCluster.rows("ok"))
        })
        defer { window.remove() }
        try sqlTab(window, "SELECT SLEEP(1)").runAll()
        #expect(await window.eventually { window.sent("SLEEP") == 1 })
        window.close()
        #expect(await window.eventually { window.isReleased })
        #expect(await window.eventually { await window.history().contains { $0.contains("SLEEP") } })
    }

    // DDL that succeeds just as the window closes goes on to the sidebar and the completion schema.
    @Test func withDDLEndingInTheSameMoment() async throws {
        for _ in 0..<15 {
            let closing = Closing()
            let window = try await OpenWindow(reply: { sql in
                if sql.hasPrefix("CREATE TABLE") { closing.now() }
                return .packets([FakeMySQLServer.ok()])
            })
            defer { window.remove() }
            closing.window = window
            try sqlTab(window, "CREATE TABLE refunds (id INT)").runAll()
            #expect(await window.eventually { window.sent("CREATE TABLE") == 1 && window.workspace == nil })
            #expect(await window.eventually { window.isReleased })
        }
    }

    private final class Closing: @unchecked Sendable {
        weak var window: OpenWindow?
        func now() { Task { @MainActor in self.window?.close() } }
    }
}
