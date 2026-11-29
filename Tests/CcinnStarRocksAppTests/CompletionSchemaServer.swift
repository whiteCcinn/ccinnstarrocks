import CcinnStarRocksKit
import Foundation
import StarRocksKit
@testable import CcinnStarRocks

func column(_ name: String, _ ordinal: Int = 1) -> ColumnInfo {
    ColumnInfo(name: name, ordinal: ordinal, dataType: "int", columnType: "int", isNullable: true, isKey: false)
}

/// A scripted server for the completion schema: what it answers, what it refuses, and when. Records every query.
actor CompletionSchemaServer {
    struct ColumnQuery: Equatable {
        /// `database`, or `catalog.database` of an external catalog.
        let database: String
        /// `nil`: the whole database.
        let tables: [String]?
    }

    /// Columns per table and database (`database`, or `catalog.database`), spelled as the server spells them.
    var tables: [String: [String: [ColumnInfo]]] = [:]
    var known = KnownRelationships(file: nil, relationships: [])
    private(set) var columnQueries: [ColumnQuery] = []
    private(set) var knowledgeReads = 0
    private(set) var columnQueriesInFlight = 0
    private(set) var mostColumnQueriesInFlight = 0
    private var columnError: (any Error)?
    private var refused: (@Sendable (ColumnQuery) -> Bool)?
    /// A cancelled query's answer arrives all the same: it was already on its way.
    private var answersCancelledQueries = false
    private var holds: (@Sendable (ColumnQuery) -> Bool)?
    private var held: [(id: Int, query: ColumnQuery, gate: CheckedContinuation<Void, Never>)] = []
    private var heldCount = 0
    /// Gates nobody opened in time: the test that waits behind one fails instead of hanging.
    private(set) var expiredGates = 0
    private static let gateLifetime = Duration.seconds(20)

    init(tables: [String: [String: [ColumnInfo]]] = [:]) {
        self.tables = tables
    }

    /// `count` tables `t0`, `t1`, … with one column `id`.
    static func numbered(_ count: Int) -> [String: [ColumnInfo]] {
        var tables: [String: [ColumnInfo]] = [:]
        for index in 0..<count { tables["t\(index)"] = [column("id")] }
        return tables
    }

    func set(_ table: String, _ columns: [ColumnInfo]?, in database: String) { tables[database, default: [:]][table] = columns }
    func setKnown(_ known: KnownRelationships) { self.known = known }
    func refuseColumns(_ error: (any Error)?) { columnError = error }
    /// Refuses the column queries that match, whatever else it answers.
    func refuseColumns(of matching: @escaping @Sendable (ColumnQuery) -> Bool) { refused = matching }
    /// Column queries that match wait for `release`.
    func hold(_ matching: @escaping @Sendable (ColumnQuery) -> Bool = { _ in true }) { holds = matching }
    func stopHolding() { holds = nil }
    func answerCancelledQueries() { answersCancelledQueries = true }

    var heldQueries: [ColumnQuery] { held.map(\.query) }

    /// Lets every held query go on (the server answers with what it has then).
    func release() {
        let waiting = held
        held = []
        for query in waiting { query.gate.resume() }
    }

    func releaseFirst() {
        guard !held.isEmpty else { return }
        held.removeFirst().gate.resume()
    }

    func columns(_ database: ServerDatabase, _ wanted: [String]?) async throws -> [String: [ColumnInfo]] {
        let query = ColumnQuery(database: database.description, tables: wanted)
        columnQueries.append(query)
        columnQueriesInFlight += 1
        mostColumnQueriesInFlight = max(mostColumnQueriesInFlight, columnQueriesInFlight)
        defer { columnQueriesInFlight -= 1 }
        // A real server reads the schema when the query runs, not when its answer arrives.
        let known = tables[database.description] ?? [:]
        var answer: [String: [ColumnInfo]] = [:]
        for table in wanted ?? Array(known.keys) { answer[table] = known[table] }
        let error: (any Error)? = refused?(query) == true ? StarRocksError(.server, "View definition is invalid", code: 1064) : columnError
        if holds?(query) == true { await waitAtGate(query) }
        if Task.isCancelled, !answersCancelledQueries { throw StarRocksError.cancelled() }
        if let error { throw error }
        return answer
    }

    private func waitAtGate(_ query: ColumnQuery) async {
        heldCount += 1
        let id = heldCount
        await withCheckedContinuation { gate in
            held.append((id, query, gate))
            Task { [weak self] in
                try? await Task.sleep(for: Self.gateLifetime)
                await self?.expireGate(id)
            }
        }
    }

    private func expireGate(_ id: Int) {
        guard let index = held.firstIndex(where: { $0.id == id }) else { return }
        expiredGates += 1
        held.remove(at: index).gate.resume()
    }

    func knownRelationships(_ previous: KnownRelationships?) -> KnownRelationships? {
        knowledgeReads += 1
        return previous == known ? nil : known
    }

    nonisolated func loader() -> CompletionSchemaLoader {
        CompletionSchemaLoader(columns: { try await self.columns($0, $1) }, knownRelationships: { await self.knownRelationships($1) })
    }
}

/// Stands between the completion schema and `SchemaIndex.prepareColumns`: records what is prepared and where, and can
/// make it wait.
actor PreparationGate {
    struct Call: Equatable {
        let database: String
        let tables: [String]
    }

    private(set) var calls: [Call] = []
    private(set) var ranOnTheMainThread = false
    private(set) var expired = 0
    private var holds: (@Sendable (Call) -> Bool)?
    private var waiting: [(id: Int, gate: CheckedContinuation<Void, Never>)] = []

    var held: Int { waiting.count }

    func hold(_ matching: @escaping @Sendable (Call) -> Bool = { _ in true }) { holds = matching }

    func release() {
        holds = nil
        let open = waiting
        waiting = []
        for entry in open { entry.gate.resume() }
    }

    nonisolated var preparation: CompletionSchemaStore.Preparation {
        { columns, index in
            let isMain = pthread_main_np() != 0
            await self.arrive(Call(database: index.path.description, tables: columns.keys.filter { $0.databasePath == index.path }.map(\.table).sorted()),
                              isMain: isMain)
            index.prepareColumns(columns)
        }
    }

    private func arrive(_ call: Call, isMain: Bool) async {
        calls.append(call)
        if isMain { ranOnTheMainThread = true }
        guard holds?(call) == true else { return }
        let id = calls.count
        await withCheckedContinuation { gate in
            waiting.append((id, gate))
            // A gate nobody opens opens itself: the test fails instead of hanging.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(20))
                await self?.expire(id)
            }
        }
    }

    private func expire(_ id: Int) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        expired += 1
        waiting.remove(at: index).gate.resume()
    }
}

/// A completion schema on a scripted server, with a clock the test moves and object lists it hands over itself.
@MainActor
final class CompletionSchemaHarness {
    let server: CompletionSchemaServer
    let store: CompletionSchemaStore
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    /// What `loadObjectList` finds, per database (`database`, or `catalog.database`); one without an entry fails to load.
    var objectLists: [String: [DatabaseObject]] = [:]
    /// What `loadDatabaseList` finds, per catalog; one without an entry fails to load.
    var databaseLists: [String: [String]] = [:]
    private(set) var listLoads: [String] = []
    private(set) var catalogLoads: [String] = []

    init(_ server: CompletionSchemaServer, prepare: CompletionSchemaStore.Preparation? = nil) {
        self.server = server
        let box = HarnessBox()
        let now: @MainActor () -> Date = { box.harness?.now ?? Date() }
        if let prepare {
            store = CompletionSchemaStore(loader: server.loader(), now: now, prepare: prepare)
        } else {
            store = CompletionSchemaStore(loader: server.loader(), now: now)
        }
        box.harness = self
        store.loadObjectList = { [weak self] database, _ in await self?.loadList(database) }
        store.loadDatabaseList = { [weak self] catalog in await self?.loadDatabases(catalog) }
    }

    private final class HarnessBox {
        weak var harness: CompletionSchemaHarness?
    }

    /// The internal catalog's databases.
    func setDatabases(_ names: [String]) { store.setDatabases(names, in: SQLText.defaultCatalog) }

    static func tables(_ names: [String], in database: ServerDatabase, kind: ObjectKind = .table) -> [DatabaseObject] {
        names.map { DatabaseObject(catalog: database.catalog, database: database.name, name: $0, kind: kind) }
    }

    func list(_ names: [String], in database: String) {
        objectLists[database] = Self.tables(names, in: ServerDatabase(name: database))
    }

    func list(_ names: [String], in database: String, catalog: String) {
        let database = ServerDatabase(catalog: catalog, name: database)
        objectLists[database.description] = Self.tables(names, in: database, kind: .externalTable)
    }

    /// As WorkspaceModel does after it read a database's objects.
    func publish(_ database: String) { publish(ServerDatabase(name: database)) }

    func publish(_ database: ServerDatabase) {
        store.objectsDidLoad(CompletionObjectList(database: database, objects: objectLists[database.description] ?? []))
    }

    private func loadList(_ database: ServerDatabase) async {
        listLoads.append(database.description)
        await Task.yield()
        guard let objects = objectLists[database.description] else { return store.objectsDidFail(database) }
        store.objectsDidLoad(await store.prepareList(of: database, objects: objects))
    }

    private func loadDatabases(_ catalog: String) async {
        catalogLoads.append(catalog)
        await Task.yield()
        if let names = databaseLists[catalog] { store.setDatabases(names, in: catalog) } else { store.databasesDidFail(in: catalog) }
    }

    func focus(_ database: String?, text: String = "") {
        store.focus(on: database.map { ServerDatabase(name: $0) }, text: text)
    }

    func requested(_ database: String) { store.requested(in: database) }

    func snapshot(_ database: String?) -> SchemaSnapshot {
        store.snapshot(currentCatalog: SQLText.defaultCatalog, currentDatabase: database)
    }

    func columns(_ database: String, _ table: String) -> [String]? {
        snapshot(database).columns(database: database, table: table)?.map(\.name)
    }

    /// Waits (bounded) until `condition` holds.
    @discardableResult
    func eventually(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<4_000 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    /// Gives everything that could still happen the time to happen.
    func settle() async {
        for _ in 0..<20 {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}
