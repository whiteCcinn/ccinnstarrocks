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

    /// `connectDelays`: seconds before the n-th connection is made. 0 is the pool's, 1 the tab's session, later ones KILLs.
    init(connectDelays: [Int: Double] = [:], reply: @escaping @Sendable (String) -> FakeMySQLServer.Reply = { _ in .packets(FakeCluster.rows("ok")) })
        async throws {
        cluster = FakeCluster(connectDelays: connectDelays, reply: reply)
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

    /// Something else closes it.
    func letGo() { workspace = nil }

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

/// Closing a window while work of its tabs goes on: nothing reaches for a workspace that is gone, nothing keeps it for
/// good, and nothing new starts.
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

    @Test func withAKillOnItsWay() async throws {
        let window = try await OpenWindow(connectDelays: [2: 0.5, 3: 0.5], reply: Self.hangs)
        defer { window.remove() }
        do {
            let tab = try sqlTab(window, "SELECT SLEEP(60)")
            tab.runAll()
            #expect(await window.eventually { window.sent("SLEEP") == 1 })
            tab.stop()
            try await Task.sleep(for: .milliseconds(50))
        }
        window.close()
        #expect(await window.eventually { window.isReleased })
    }

    @Test func whenRunWasPressedRightBefore() async throws {
        let window = try await OpenWindow()
        defer { window.remove() }
        do { try sqlTab(window, "DELETE FROM orders").runAll() }
        window.close()
        #expect(await window.eventually { window.isReleased })
        await window.settle()
        #expect(window.sent("DELETE") == 0, "a closed tab starts nothing")
    }

    @Test func whenUseWasPressedRightBefore() async throws {
        let window = try await OpenWindow()
        defer { window.remove() }
        do { try sqlTab(window, "SELECT 1").use(database: "shop") }
        window.close()
        #expect(await window.eventually { window.isReleased })
        await window.settle()
        #expect(window.sent("USE `shop`") == 0)
    }

    @Test func withAUseRunning() async throws {
        let window = try await OpenWindow(reply: { sql in
            sql.hasPrefix("USE") ? .delayed([FakeMySQLServer.error(code: 1049, message: "Unknown database")], seconds: 0.3)
                : .packets(FakeCluster.rows("ok"))
        })
        defer { window.remove() }
        do {
            let tab = try sqlTab(window, "SELECT 1")
            await window.settle()
            tab.use(database: "shop")
            #expect(await window.eventually { window.sent("USE") >= 1 })
        }
        window.close()
        #expect(await window.eventually { window.isReleased })
    }

    @Test func aClosedTabStartsNothing() async throws {
        let window = try await OpenWindow()
        defer { window.remove() }
        do {
            let tab = try sqlTab(window, "SELECT 'late'")
            await window.settle()
            window.close()
            tab.runAll()
            tab.runCurrent()
            tab.explain(costs: false)
            tab.use(database: "shop")
            await window.settle()
            #expect(!tab.isRunning)
        }
        #expect(await window.eventually { window.isReleased })
        #expect(window.sent("late") == 0 && window.sent("`shop`") == 0)
    }

    // MARK: Exports

    private func sample(_ window: OpenWindow, rows: Int) async throws -> ResultSet {
        let one = try await #require(window.workspace).client.execute("SELECT 1")
        let columns = Array(repeating: try #require(one.columns.first), count: 12)
        let row = (0..<12).map { "value \($0)" as String? }
        return ResultSet(columns: columns, rows: Array(repeating: row, count: rows), isTruncated: false, warnings: 0)
    }

    private final class Ended { var value = false }

    @Test func withAnExportRunning() async throws {
        let window = try await OpenWindow()
        defer { window.remove() }
        let result = try await sample(window, rows: 20_000)
        try FileManager.default.createDirectory(at: window.directory, withIntermediateDirectories: true)
        let url = window.directory.appendingPathComponent("result.xlsx")
        let ended = Ended()
        do {
            let tab = try sqlTab(window, "SELECT 1")
            Task { @MainActor in
                await tab.write(result, sql: "SELECT 1", as: .excel, to: url)
                ended.value = true
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        window.close()
        #expect(!ended.value, "closing does not wait for it, and it outlives the window")
        #expect(await window.eventually(within: 60) { ended.value })
        #expect(FileManager.default.fileExists(atPath: url.path), "it finishes its file")
        #expect(await window.eventually { window.isReleased })
    }

    // MARK: Other tabs

    @Test(arguments: OperationsModel.Section.allCases)
    func withTheOperationsTabRefreshing(section: OperationsModel.Section) async throws {
        let window = try await OpenWindow(reply: { _ in .delayed(FakeCluster.rows("x"), seconds: 0.3) })
        defer { window.remove() }
        try #require(window.workspace).openOperations(section: section)
        try await Task.sleep(for: .milliseconds(100))
        window.close()
        #expect(await window.eventually { window.isReleased })
    }

    @Test func withAnOperationsActionRunning() async throws {
        let window = try await OpenWindow()
        defer { window.remove() }
        do {
            let workspace = try #require(window.workspace)
            workspace.openOperations(section: .sessions)
            let model = try #require(workspace.selectedOperations)
            await window.settle()
            model.pendingAction = OperationsModel.PendingAction(title: "", message: "", confirmLabel: "") { try await Task.sleep(for: .milliseconds(100)) }
            model.runPendingAction()
        }
        let statements = window.cluster.statements.count
        window.close()
        #expect(await window.eventually { window.isReleased })
        await window.settle()
        #expect(window.cluster.statements.count == statements, "a closed tab does not refresh")
    }

    private static func object(_ kind: ObjectKind) -> DatabaseObject { DatabaseObject(catalog: "default_catalog", database: "shop", name: "orders", kind: kind) }

    @Test(arguments: ObjectDetailModel.Section.allCases)
    func withAnObjectTabLoading(section: ObjectDetailModel.Section) async throws {
        let window = try await OpenWindow(reply: { _ in .delayed(FakeCluster.rows("x"), seconds: 0.3) })
        defer { window.remove() }
        try #require(window.workspace).openObject(Self.object(.asyncMaterializedView), section: section)
        try await Task.sleep(for: .milliseconds(100))
        window.close()
        #expect(await window.eventually { window.isReleased })
    }

    // Its toast, its status and the list of objects follow the statement.
    @Test func withAMaterializedViewActionRunning() async throws {
        let window = try await OpenWindow(reply: { sql in
            sql.contains("REFRESH") ? .delayed([FakeMySQLServer.ok()], seconds: 0.2) : .packets(FakeCluster.rows("x"))
        })
        defer { window.remove() }
        do {
            let workspace = try #require(window.workspace)
            workspace.openObject(Self.object(.asyncMaterializedView))
            guard case let .object(model)? = workspace.selectedTab?.kind else {
                Issue.record("no object tab")
                return
            }
            await window.settle()
            model.refreshMaterializedView(force: false)
            #expect(await window.eventually { window.sent("REFRESH") == 1 })
        }
        window.close()
        #expect(await window.eventually { window.isReleased })
        let statements = window.cluster.statements.count
        await window.settle()
        #expect(window.cluster.statements.count == statements, "a closed tab does not refresh")
    }

    // MARK: The window

    @Test func withItsListsLoading() async throws {
        let window = try await OpenWindow(reply: { _ in .delayed(FakeCluster.rows("shop"), seconds: 0.3) })
        defer { window.remove() }
        do {
            let workspace = try #require(window.workspace)
            workspace.start()
            workspace.loadObjects(database: "shop")
            try await Task.sleep(for: .milliseconds(100))
        }
        window.close()
        #expect(await window.eventually { window.isReleased })
    }

    @Test func onlyItsTabIsClosed() async throws {
        let window = try await OpenWindow(reply: Self.hangs)
        defer { window.remove() }
        let workspace = try #require(window.workspace)
        weak var closed: SQLTabModel?
        do {
            let tab = workspace.openSQL(text: "SELECT SLEEP(60)")
            closed = tab
            tab.runAll()
            #expect(await window.eventually { window.sent("SLEEP") == 1 })
            workspace.closeSelectedTab()
        }
        #expect(await window.eventually { closed == nil })
        #expect(workspace.tabs.isEmpty)
        window.close()
    }

    // The connection stays open, so whatever a closed tab still sent would arrive.
    @Test func aClosedTabSendsNothing() async throws {
        let window = try await OpenWindow()
        defer { window.remove() }
        let workspace = try #require(window.workspace)
        let tab = workspace.openSQL(text: "SELECT 'sent'")
        await window.settle()
        workspace.closeSelectedTab()
        tab.runAll()
        tab.use(database: "shop")
        workspace.openOperations(section: .configuration)
        let operations = try #require(workspace.selectedOperations)
        await window.settle()
        operations.pendingAction = OperationsModel.PendingAction(title: "", message: "", confirmLabel: "") {}
        operations.runPendingAction()
        workspace.closeSelectedTab()
        workspace.openObject(Self.object(.asyncMaterializedView))
        guard case let .object(object)? = workspace.selectedTab?.kind else {
            Issue.record("no object tab")
            return
        }
        await window.settle()
        workspace.closeSelectedTab()
        object.refreshMaterializedView(force: true)
        object.refreshStatus()
        object.reload()
        let statements = window.cluster.statements
        // Longer than the Operations tab waits before it refreshes after an action.
        for _ in 0..<4 { await window.settle() }
        #expect(window.cluster.statements == statements)
        #expect(window.sent("'sent'") == 0 && window.sent("USE `shop`") == 0 && window.sent("REFRESH MATERIALIZED") == 0)
        window.close()
    }

    @Test func aClosedWindowOpensNoTabs() async throws {
        let window = try await OpenWindow()
        defer { window.remove() }
        do {
            let workspace = try #require(window.workspace)
            window.close()
            let statements = window.cluster.statements.count
            workspace.openSQL(text: "SELECT 'late'", run: true)
            workspace.openOperations()
            workspace.openObject(Self.object(.table))
            workspace.openKnowledge(database: "shop")
            workspace.loadObjects(database: "shop")
            workspace.refreshAll()
            workspace.selectCatalog("lake")
            workspace.schemaDidChange(after: "CREATE DATABASE crm", catalog: "default_catalog", currentDatabase: nil)
            workspace.showToast("late")
            await window.settle()
            #expect(workspace.tabs.isEmpty)
            #expect(workspace.toast == nil)
            #expect(window.cluster.statements.count == statements)
        }
        #expect(await window.eventually { window.isReleased })
    }

    @Test func connectingAgainClosesWhatWasOpen() async throws {
        let window = try await OpenWindow(reply: Self.hangs)
        defer { window.remove() }
        try sqlTab(window, "SELECT SLEEP(60)").runAll()
        #expect(await window.eventually { window.sent("SLEEP") == 1 })
        let session = WindowSession()
        session.opener = { _, _, _, _ in throw StarRocksError(.network, "no server") }
        session.phase = .connected(try #require(window.workspace))
        let store = ProfileStore(repository: ProfileRepository(directory: window.directory, secrets: InMemorySecretStore()))
        session.connect(profile: ConnectionProfile(name: "next"), store: store, password: "x")
        window.letGo()
        #expect(await window.eventually { window.isReleased })
    }
}
