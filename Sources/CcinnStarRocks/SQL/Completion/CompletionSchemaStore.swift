import CcinnStarRocksKit
import Foundation
import StarRocksKit

/// What completion knows about one connection's schema, and loading it: the databases of each catalog, one prepared
/// index per loaded database, the columns and how tables join. A request takes a snapshot (no copying), reports what it
/// missed (`load`), and is told by `version` whether anything changed since.
///
/// Columns arrive two ways. A request's missing tables load at once, in queries of their own. The internal database of
/// the SQL tab in front (`focus`) also loads in the background: one query at a time, after any request's, in steps that
/// each change `version` once; it stops on the first error and is tried again later.
///
/// Every query about an external catalog asks its remote metastore. So they run only when the editor names the catalog,
/// the database or the table, never in the background, and what they answered is kept until Refresh.
@MainActor
final class CompletionSchemaStore {
    /// How often preparing is repeated because what it was for changed meanwhile; the rest is prepared when first listed.
    private static let maxPreparations = 3
    /// How often a request checks for schema older than `SchemaCachePolicy.maxAge`.
    private static let staleCheckInterval: TimeInterval = 30
    /// UTF-16 units read for the names in a text: the editor's, whose tables load first, or a request's.
    private nonisolated static let maxMentionText = 500_000

    private struct LoadedList {
        let id: UInt64
        let objects: CompletionObjectList
        var loadedAt: Date
    }

    private struct RunningLoad {
        let id: UInt64
        let task: Task<Void, Never>
    }

    /// Prepares columns in an index (`SchemaIndex.prepareColumns`), off the main actor.
    typealias Preparation = @Sendable (_ columns: [TableKey: [ColumnInfo]], _ index: SchemaIndex) async -> Void

    /// Loads a catalog's databases, hands them to `setDatabases` or calls `databasesDidFail`, and returns.
    var loadDatabaseList: @MainActor (_ catalog: String) async -> Void = { _ in }
    /// Loads a database's object list (unless `hasList`; `reload`: even then), hands it to `objectsDidLoad` or
    /// `objectsDidFail`, and returns.
    var loadObjectList: @MainActor (_ database: ServerDatabase, _ reload: Bool) async -> Void = { _, _ in }
    /// Changes whenever a snapshot would.
    private(set) var version: UInt64 = 0

    private let loader: CompletionSchemaLoader
    private let now: @MainActor () -> Date
    private let prepare: Preparation
    private let relationships: CompletionRelationships
    private var isStopped = false
    private var counter: UInt64 = 0

    private var catalogs: [String] = [SQLText.defaultCatalog]
    /// The databases of each catalog whose list has loaded (both as the server spells them).
    private var databases: [String: [String]] = [:]
    private var databaseFailures: [String: Date] = [:]
    /// Listed databases by key; several where names differ only by letter case.
    private var databaseSpellings: [DatabasePath: [ServerDatabase]] = [:]
    private var lists: [ServerDatabase: LoadedList] = [:]
    private var listFailures: [ServerDatabase: Date] = [:]
    private var columns = SchemaColumnCache()
    /// Requests' loads in flight, by table.
    private var columnLoads: [TableKey: RunningLoad] = [:]
    private var lastStaleCheck = Date.distantPast
    /// Without a current catalog and database, until anything changes.
    private var cachedSnapshot: SchemaSnapshot?

    /// What `focus` asked for, and the listed internal database that is.
    private var focusRequest: ServerDatabase?
    private var focusText = ""
    private var focused: ServerDatabase?
    private let background = SerialBackgroundWork()
    private var backgroundFailures: [ServerDatabase: Date] = [:]
    /// The object list (`LoadedList.id`) each database's background load got through.
    private var preloadedLists: [ServerDatabase: UInt64] = [:]

    init(loader: CompletionSchemaLoader, now: @escaping @MainActor () -> Date = { Date() },
         prepare: @escaping Preparation = { $1.prepareColumns($0) }) {
        self.loader = loader
        self.now = now
        self.prepare = prepare
        relationships = CompletionRelationships(loader: loader, now: now)
        relationships.didChange = { [weak self] in self?.schemaChanged() }
    }

    /// The window is closing: nothing loads any more and nothing in flight is kept.
    func stop() {
        isStopped = true
        background.cancel()
        for load in columnLoads.values { load.task.cancel() }
        columnLoads.removeAll()
        relationships.stop()
    }

    // MARK: Reading

    func snapshot(currentCatalog: String, currentDatabase: String?) -> SchemaSnapshot {
        var snapshot = cachedSnapshot ?? makeSnapshot()
        snapshot.currentCatalog = currentCatalog
        snapshot.currentDatabase = currentDatabase
        if let currentDatabase {
            let current = ServerDatabase(catalog: currentCatalog, name: currentDatabase)
            // Where databases differ only by letter case, the one the tab is in wins.
            if (databaseSpellings[current.path]?.count ?? 0) > 1, let list = lists[current] { snapshot.indexes[current.path] = list.objects.index }
        }
        return snapshot
    }

    private func makeSnapshot() -> SchemaSnapshot {
        var indexes: [DatabasePath: SchemaIndex] = [:]
        for database in lists.keys.sorted() where indexes[database.path] == nil {
            indexes[database.path] = lists[database]?.objects.index
        }
        let snapshot = SchemaSnapshot(currentCatalog: SQLText.defaultCatalog, currentDatabase: nil, catalogs: catalogs, databasesByCatalog: databases,
                                      indexes: indexes, columnsByTable: columns.columns, relationshipsByTable: relationships.index)
        cachedSnapshot = snapshot
        return snapshot
    }

    private func schemaChanged() {
        cachedSnapshot = nil
        version &+= 1
    }

    // MARK: Catalogs, databases and object lists

    /// The server's catalogs. Those gone are forgotten.
    func setCatalogs(_ names: [String]) {
        guard !isStopped, names != catalogs else { return }
        catalogs = names
        let listed = Set(names)
        databases = databases.filter { listed.contains($0.key) }
        databaseFailures = databaseFailures.filter { listed.contains($0.key) }
        rebuildSpellings()
        cachedSnapshot = nil
        forget { !listed.contains($0.catalog) }
        _ = columns.keep(catalogs: Set(names.map { $0.lowercased() }))
        schemaChanged()
    }

    /// A catalog's databases. Those gone are forgotten.
    func setDatabases(_ names: [String], in catalog: String) {
        guard !isStopped else { return }
        databaseFailures[catalog] = nil
        let isNew = databases[catalog] != names
        databases[catalog] = names
        if isNew {
            rebuildSpellings()
            let listed = Set(names)
            cachedSnapshot = nil
            forget { $0.catalog == catalog && !listed.contains($0.name) }
            _ = columns.keep(databases: Set(names.map { DatabasePath(catalog: catalog, database: $0) }), in: catalog)
            schemaChanged()
        }
        refocus()
    }

    func databasesDidFail(in catalog: String) {
        guard !isStopped else { return }
        databaseFailures[catalog] = now()
    }

    /// A database's list for `objectsDidLoad`, made off the main actor, with the columns already cached prepared in its
    /// index: those that arrive meanwhile too.
    func prepareList(of database: ServerDatabase, objects: [DatabaseObject]) async -> CompletionObjectList {
        let list = await Task.detached(priority: .userInitiated) { CompletionObjectList(database: database, objects: objects) }.value
        var preparedVersion: UInt64?
        for _ in 0..<Self.maxPreparations where !isStopped && version != preparedVersion && hasColumns(of: database.path) {
            preparedVersion = version
            await prepare(columns.columns, in: [list.index])
        }
        return list
    }

    private func hasColumns(of path: DatabasePath) -> Bool { columns.columns.keys.contains { $0.databasePath == path } }

    func objectsDidLoad(_ objects: CompletionObjectList) {
        // A list still on its way when its database was dropped says nothing about one created in its place.
        guard !isStopped, databases[objects.database.catalog]?.contains(objects.database.name) ?? true else { return }
        counter &+= 1
        lists[objects.database] = LoadedList(id: counter, objects: objects, loadedAt: now())
        listFailures[objects.database] = nil
        cachedSnapshot = nil
        forgetColumnsNotListed(in: objects)
        relationships.setDeclared(objects.declared, of: objects.database)
        schemaChanged()
        if objects.database == focused, mayPreload(objects.database) { startBackground() }
    }

    /// Tables that are gone (dropped elsewhere, or with their database). Not where another database of that name in other
    /// letter case may have them.
    private func forgetColumnsNotListed(in objects: CompletionObjectList) {
        let path = objects.database.path
        guard databaseSpellings[path]?.count == 1 else { return }
        let gone = columns.columns.keys.filter { (key: TableKey) -> Bool in
            key.databasePath == path && objects.index.object(named: key.table) == nil
        }
        if !gone.isEmpty { columns.invalidate(gone) }
    }

    func objectsDidFail(_ database: ServerDatabase) {
        guard !isStopped else { return }
        listFailures[database] = now()
    }

    private func rebuildSpellings() {
        var spellings: [DatabasePath: [ServerDatabase]] = [:]
        for (catalog, names) in databases {
            for name in names {
                let database = ServerDatabase(catalog: catalog, name: name)
                spellings[database.path, default: []].append(database)
            }
        }
        databaseSpellings = spellings
    }

    private func forget(_ isGone: (ServerDatabase) -> Bool) {
        lists = lists.filter { !isGone($0.key) }
        listFailures = listFailures.filter { !isGone($0.key) }
        preloadedLists = preloadedLists.filter { !isGone($0.key) }
        backgroundFailures = backgroundFailures.filter { !isGone($0.key) }
        relationships.forget(isGone)
    }

    /// The listed catalog `name` means, in any letter case.
    private func listedCatalog(_ name: String) -> String? {
        catalogs.first { $0 == name } ?? catalogs.first { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// The listed database that is: exactly that, or in another letter case.
    private func listed(_ database: ServerDatabase) -> ServerDatabase? {
        guard let spellings = databaseSpellings[database.path] else { return nil }
        return spellings.contains(database) ? database : spellings.first
    }

    private func mayLoadDatabases(of catalog: String) -> Bool {
        databases[catalog] == nil && SchemaCachePolicy.mayRetry(failedAt: databaseFailures[catalog], now: now())
    }

    private func mayLoadList(_ database: ServerDatabase) -> Bool {
        lists[database] == nil && SchemaCachePolicy.mayRetry(failedAt: listFailures[database], now: now())
    }

    func hasList(of database: ServerDatabase) -> Bool { lists[database] != nil }

    func hasDatabases(of catalog: String) -> Bool { databases[catalog] != nil }

    /// Whether a loaded object list has that table or view.
    func isListed(_ key: TableKey) -> Bool {
        (databaseSpellings[key.databasePath] ?? []).contains { (database: ServerDatabase) -> Bool in
            lists[database]?.objects.index.object(named: key.table) != nil
        }
    }

    // MARK: Loading for a request

    /// Starts loading what a request missed, at once and whether or not anyone waits; the task ends when it is loaded.
    /// Tables and lists that were missing or refused within the last minute are left alone.
    ///
    /// A key is lower-cased and the server wants its own spelling, which only the lists know: a table waits for the list
    /// of its database, and a database for the list of its catalog.
    @discardableResult
    func load(columns keys: [TableKey], databases missing: [DatabasePath], catalogs missingCatalogs: [String] = []) -> Task<Void, Never> {
        guard !isStopped else { return Task {} }
        let ready = keys.filter { (key: TableKey) -> Bool in
            let spellings = databaseSpellings[key.databasePath] ?? []
            return !spellings.isEmpty && !spellings.contains(where: mayLoadList)
        }
        let waiting = Set(keys).subtracting(ready)
        let wanted = Set(missing).union(waiting.map(\.databasePath))
        let wantedCatalogs = Set(missingCatalogs.compactMap(listedCatalog) + wanted.compactMap { listedCatalog($0.catalog) }).filter(mayLoadDatabases)
        let loads = startColumnLoads(ready)
        return Task { [weak self] in
            for catalog in wantedCatalogs.sorted() where self?.isStopped == false { await self?.loadDatabaseList(catalog) }
            for database in self?.missingLists(of: wanted) ?? [] { await self?.loadObjectList(database, false) }
            let late = self?.startColumnLoads(Array(waiting)) ?? []
            for load in loads + late { await load.value }
        }
    }

    private func missingLists(of paths: Set<DatabasePath>) -> [ServerDatabase] {
        guard !isStopped else { return [] }
        return paths.flatMap { databaseSpellings[$0] ?? [] }.filter(mayLoadList).sorted()
    }

    private func startColumnLoads(_ keys: [TableKey]) -> [Task<Void, Never>] {
        guard !isStopped else { return [] }
        let moment = now()
        var tasks: [UInt64: Task<Void, Never>] = [:]
        var fresh: [TableKey] = []
        // A remote metastore is asked only about tables it lists, not about every half-typed name.
        for key in Set(keys) where key.databasePath.isInternal || isListed(key) {
            if let running = columnLoads[key] {
                tasks[running.id] = running.task
            } else if columns.needsLoad(key, now: moment) {
                fresh.append(key)
            }
        }
        for group in Dictionary(grouping: fresh, by: \.databasePath).values {
            counter &+= 1
            let id = counter
            let task = Task { [weak self] in
                guard let self else { return }
                await self.loadColumns(group, load: id)
            }
            for key in group { columnLoads[key] = RunningLoad(id: id, task: task) }
            tasks[id] = task
        }
        return Array(tasks.values)
    }

    private func loadColumns(_ keys: [TableKey], load id: UInt64) async {
        defer {
            for key in keys where columnLoads[key]?.id == id { columnLoads[key] = nil }
        }
        let epoch = columns.epoch
        do {
            var found: [TableKey: [ColumnInfo]] = [:]
            for (database, tables) in serverNames(of: keys) {
                // The window can close between the load being made and its beginning: a closed connection is not asked.
                guard !isStopped, !Task.isCancelled else { return }
                let answer = try await loader.columns(database, tables)
                found.merge(byKey(answer, in: database)) { (first: [ColumnInfo], _: [ColumnInfo]) -> [ColumnInfo] in first }
            }
            await prepareAndPublish(found, asked: keys, startedAt: epoch)
        } catch {
            guard !isStopped, !error.isCancellation else { return }
            columns.recordFailure(keys, startedAt: epoch, now: now())
        }
    }

    /// The databases and tables `keys` may mean, as the server spells them.
    private func serverNames(of keys: [TableKey]) -> [(database: ServerDatabase, tables: [String])] {
        var names: [ServerDatabase: Set<String>] = [:]
        for key in keys {
            for database in databaseSpellings[key.databasePath] ?? [ServerDatabase(catalog: key.catalog, name: key.database)] {
                names[database, default: []].formUnion(lists[database]?.objects.tableNames(matching: key.table) ?? [key.table])
            }
        }
        return names.keys.sorted().map { ($0, (names[$0] ?? []).sorted()) }
    }

    private func byKey(_ answer: [String: [ColumnInfo]], in database: ServerDatabase) -> [TableKey: [ColumnInfo]] {
        let index = lists[database]?.objects.index
        return SchemaColumnCache.byKey(answer, database: database) { index?.object(named: $0)?.name }
    }

    /// Prepares loaded columns in the indexes that list them, then publishes them. A list that loads meanwhile brings an
    /// index that has not seen them.
    private func prepareAndPublish(_ found: [TableKey: [ColumnInfo]], asked: [TableKey], startedAt epoch: UInt64) async {
        var prepared: [SchemaIndex] = []
        for _ in 0..<Self.maxPreparations where !isStopped {
            let pending = indexes(listing: found).filter { (index: SchemaIndex) -> Bool in !prepared.contains { $0 === index } }
            guard !pending.isEmpty else { break }
            await prepare(found, in: pending)
            prepared += pending
        }
        publish(found, asked: asked, startedAt: epoch)
    }

    private func indexes(listing found: [TableKey: [ColumnInfo]]) -> [SchemaIndex] {
        let paths = Set(found.keys.map(\.databasePath))
        return paths.flatMap { databaseSpellings[$0] ?? [] }.compactMap { lists[$0]?.objects.index }
    }

    private func prepare(_ columns: [TableKey: [ColumnInfo]], in indexes: [SchemaIndex]) async {
        let prepare = prepare
        // A background batch's with the background load's priority.
        await Task.detached(priority: Task.currentPriority) {
            for index in indexes { await prepare(columns, index) }
        }.value
    }

    private func publish(_ found: [TableKey: [ColumnInfo]], asked: [TableKey], startedAt epoch: UInt64) {
        guard !isStopped else { return }
        // The cached snapshot is one holder of the dictionary of columns. Others may remain, and the write below then
        // copies the dictionary (not the lists in it): an index keeps the one of the last request that named no table, and
        // a request or a preparation in flight its own.
        cachedSnapshot = nil
        if columns.store(found, asked: asked, startedAt: epoch, now: now()) { schemaChanged() }
    }

    // MARK: Freshness

    /// A request was made in `currentDatabase` of `catalog`, for `text`: looks after schema that got old. Cheap. External
    /// catalogs are left to Refresh.
    func requested(in currentDatabase: String?, catalog: String = SQLText.defaultCatalog, text: String = "") {
        guard !isStopped else { return }
        if let focused { relationships.refreshKnown(focused) }
        let moment = now()
        let checksAge = moment.timeIntervalSince(lastStaleCheck) > Self.staleCheckInterval
        if checksAge {
            lastStaleCheck = moment
            reloadOldLists(in: currentDatabase, catalog: catalog, using: text)
        }
        resumeBackground(checksAge: checksAge)
    }

    /// Old lists of the databases the request's text uses, the current one included.
    private func reloadOldLists(in currentDatabase: String?, catalog: String, using text: String) {
        let moment = now()
        let old = lists.filter { (database: ServerDatabase, list: LoadedList) -> Bool in
            database.isInternal && SchemaCachePolicy.isStale(loadedAt: list.loadedAt, now: moment)
                && SchemaCachePolicy.mayRetry(failedAt: listFailures[database], now: moment)
        }
        guard !old.isEmpty else { return }
        Task { [weak self] in
            let inUse = await Task.detached(priority: .utility) {
                SQLMentionedNames(sql: text, currentCatalog: catalog, currentDatabase: currentDatabase, maxLength: Self.maxMentionText).databases
            }.value
            for database in old.keys.sorted() where inUse.contains(database.path) { await self?.loadObjectList(database, true) }
        }
    }

    /// After DDL: the columns of the tables it names are dropped (loads in flight included). The caller reloads the object
    /// lists of its databases, which bring their declared constraints.
    func schemaDidChange(_ change: SchemaChange) {
        guard !isStopped else { return }
        cachedSnapshot = nil
        for key in change.tables { columnLoads[key] = nil }
        if let dropped = change.droppedDatabase { forget(dropped) }
        if columns.invalidate(change.tables) { schemaChanged() }
        for path in change.databases {
            for database in databaseSpellings[path] ?? [] { backgroundFailures[database] = nil }
        }
    }

    /// A database that was dropped: it may be created again, with other tables.
    private func forget(_ dropped: ServerDatabase) {
        guard let spellings = databaseSpellings[dropped.path], spellings.contains(dropped) else { return }
        forget { $0 == dropped }
        if spellings.count == 1 { columns.invalidate(columns.columns.keys.filter { $0.databasePath == dropped.path }) }
        schemaChanged()
    }

    /// After DDL: loads the object lists of a database again, if they had been.
    func reloadList(of path: DatabasePath) async {
        for database in databaseSpellings[path] ?? [] where hasList(of: database) { await loadObjectList(database, true) }
    }

    /// Everything is loaded again when next needed (Refresh).
    func reset() {
        guard !isStopped else { return }
        cachedSnapshot = nil
        columns.removeAll()
        columnLoads.removeAll()
        databaseFailures.removeAll()
        listFailures.removeAll()
        backgroundFailures.removeAll()
        preloadedLists.removeAll()
        lastStaleCheck = .distantPast
        for database in lists.keys {
            // Nothing reloads an external list by age: it is asked for when named again.
            if database.isInternal { lists[database]?.loadedAt = .distantPast } else { lists[database] = nil }
        }
        databases = databases.filter { $0.key == SQLText.defaultCatalog }
        rebuildSpellings()
        relationships.expire()
        schemaChanged()
        refocus()
    }

    // MARK: Background loading

    /// The database of the SQL tab in front (`nil`: there is no SQL tab) and the text of its editor, whose tables load
    /// first.
    func focus(on database: ServerDatabase?, text: String) {
        guard !isStopped else { return }
        focusRequest = database
        focusText = text
        refocus()
    }

    private func refocus() {
        var database: ServerDatabase?
        if let wanted = focusRequest, wanted.isInternal, !wanted.isSystem { database = listed(wanted) }
        if database != focused {
            focused = database
            // Its current query finishes and its answer is kept: killing a query costs the server more.
            background.end()
        }
        guard let database else { return }
        if mayLoadList(database) {
            Task { [weak self] in await self?.loadObjectList(database, false) }
        } else {
            resumeBackground(checksAge: true)
        }
    }

    /// Starts what is due: the focused database's load, and columns that got old wherever they are, with or without one.
    private func resumeBackground(checksAge: Bool) {
        guard !background.isRunning else { return }
        let hasOldColumns: Bool = checksAge && !columns.stale(now: now()).isEmpty
        if hasOldColumns || isPreloadDue { startBackground() }
    }

    /// The focused database has a list its load has not got through, and no load of it failed within the last minute.
    private var isPreloadDue: Bool {
        guard let focused, let list = lists[focused], mayPreload(focused) else { return false }
        return preloadedLists[focused] != list.id
    }

    private func mayPreload(_ database: ServerDatabase) -> Bool {
        SchemaCachePolicy.mayRetry(failedAt: backgroundFailures[database], now: now())
    }

    private func startBackground() {
        background.start { [weak self] piece in
            guard let self, !self.isStopped else { return }
            if self.isPreloadDue, let focused = self.focused { await self.preload(focused, piece: piece) }
            await self.reloadOldColumns(piece: piece)
        }
    }

    /// Tables the editor names, then the rest of the database.
    private func preload(_ database: ServerDatabase, piece: UInt64) async {
        guard let list = lists[database] else { return }
        relationships.refreshKnown(database)
        do {
            try await load(await preloadSteps(of: list), of: database, piece: piece)
            if background.isCurrent(piece) { preloadedLists[database] = list.id }
        } catch {
            if !isStopped, !error.isCancellation { backgroundFailures[database] = now() }
        }
    }

    /// Columns older than `SchemaCachePolicy.maxAge`, database by database. What could not be read again stays cached, and
    /// is not asked for again within a minute.
    private func reloadOldColumns(piece: UInt64) async {
        for stale in staleByDatabase() {
            let epoch = columns.epoch
            do {
                try await load(await reloadSteps(of: stale.keys, in: stale.database), of: stale.database, piece: piece)
                guard background.isCurrent(piece) else { return }
                recordOldColumns(stale.keys, startedAt: epoch)
            } catch {
                guard !isStopped, !error.isCancellation else { return }
                recordOldColumns(stale.keys, startedAt: epoch)
                if !error.isServerRefusal { return }
            }
        }
    }

    /// Those of `keys` that are still old could not be read.
    private func recordOldColumns(_ keys: Set<TableKey>, startedAt epoch: UInt64) {
        guard !isStopped else { return }
        columns.recordFailure(columns.stale(now: now()).intersection(keys), startedAt: epoch, now: now())
    }

    private func preloadSteps(of list: LoadedList) async -> [ColumnPreloadPlan.Step] {
        let (objects, text, cache, moment) = (list.objects, focusText, columns, now())
        return await Task.detached(priority: .utility) { () -> [ColumnPreloadPlan.Step] in
            let mentioned = SQLMentionedNames(sql: text, currentCatalog: objects.database.catalog, currentDatabase: objects.database.name,
                                              maxLength: Self.maxMentionText)
            return ColumnPreloadPlan(index: objects.index, named: mentioned.tables) { !cache.needsLoad($0, now: moment) }.steps
        }.value
    }

    /// How to read columns that got old again.
    private func reloadSteps(of keys: Set<TableKey>, in database: ServerDatabase) async -> [ColumnPreloadPlan.Step] {
        guard let objects = lists[database]?.objects else { return ColumnPreloadPlan.tables(keys.map(\.table).sorted()) }
        return await Task.detached(priority: .utility) { ColumnPreloadPlan(index: objects.index, reloading: keys).steps }.value
    }

    private func staleByDatabase() -> [(database: ServerDatabase, keys: Set<TableKey>)] {
        let stale = Dictionary(grouping: columns.stale(now: now()), by: \.databasePath)
        var result: [(database: ServerDatabase, keys: Set<TableKey>)] = []
        for (path, keys) in stale {
            for database in databaseSpellings[path] ?? [ServerDatabase(catalog: path.catalog, name: path.database)] {
                result.append((database, Set(keys)))
            }
        }
        return result.sorted { $0.database < $1.database }
    }

    /// A step the server refuses (one table it cannot describe) is skipped; two in a row, or nothing but refusals, mean
    /// that it refuses the question.
    private func load(_ steps: [ColumnPreloadPlan.Step], of database: ServerDatabase, piece: UInt64) async throws {
        var refusals = 0
        var refusal: (any Error)?
        var answers = 0
        for step in steps {
            guard await mayContinue(piece) else { return }
            do {
                switch step {
                case let .tables(names): try await loadTables(names, of: database)
                case .wholeDatabase: try await loadWhole(database)
                }
                answers += 1
                refusals = 0
            } catch where error.isServerRefusal {
                refusals += 1
                refusal = error
                if refusals == 2 { throw error }
            }
        }
        if answers == 0, let refusal { throw refusal }
    }

    /// Before each background query: requests' queries go first. `false` once this piece of work is over.
    private func mayContinue(_ piece: UInt64) async -> Bool {
        while background.isCurrent(piece), let load = columnLoads.values.first { await load.task.value }
        return background.isCurrent(piece) && !isStopped
    }

    private func loadTables(_ tables: [String], of database: ServerDatabase) async throws {
        let objects = lists[database]?.objects
        let spellings = Set(tables.flatMap { objects?.tableNames(matching: $0) ?? [$0] }).sorted()
        let keys = Array(Set(tables.map { TableKey(catalog: database.catalog, database: database.name, table: $0) }))
        let epoch = columns.epoch
        let answer = try await loader.columns(database, spellings)
        await prepareAndPublish(byKey(answer, in: database), asked: keys, startedAt: epoch)
    }

    private func loadWhole(_ database: ServerDatabase) async throws {
        guard let objects = lists[database]?.objects else { return }
        let epoch = columns.epoch
        let answer = try await loader.columns(database, nil)
        let found = byKey(answer, in: database)
        // The list's tables, and whatever came with them (external tables declared in this database).
        let listed = objects.index.objects.filter { ColumnPreloadPlan.isRelation($0.kind) }.map { (entry: SchemaSnapshot.ObjectEntry) -> TableKey in
            TableKey(catalog: database.catalog, database: database.name, table: entry.name)
        }
        await prepareAndPublish(found, asked: Array(Set(listed).union(found.keys)), startedAt: epoch)
    }
}
