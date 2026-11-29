import CcinnStarRocksKit
import Foundation
import Observation
import StarRocksKit

struct Toast: Equatable, Identifiable {
    let id = UUID()
    let message: String
    let isError: Bool
}

/// One tab in the workspace.
struct WorkspaceTab: Identifiable, Equatable {
    enum Kind {
        case object(ObjectDetailModel)
        case sql(SQLTabModel)
        case operations(OperationsModel)
        case knowledge(KnowledgeTabModel)
    }

    let id = UUID()
    let kind: Kind

    static func == (lhs: WorkspaceTab, rhs: WorkspaceTab) -> Bool { lhs.id == rhs.id }

    @MainActor var title: String {
        switch kind {
        case let .object(model): model.object.name
        case let .sql(model): model.title
        case .operations: "Operations"
        case let .knowledge(model): model.title
        }
    }

    @MainActor var subtitle: String? {
        switch kind {
        case let .object(model): model.object.database
        case let .sql(model): model.database
        case .operations: nil
        case let .knowledge(model): model.key.database
        }
    }

    @MainActor var icon: String {
        switch kind {
        case let .object(model): Theme.icon(for: model.object.kind)
        case .sql: "chevron.left.forwardslash.chevron.right"
        case .operations: "waveform.path.ecg"
        case .knowledge: "books.vertical"
        }
    }
}

/// Everything a connected window shows: catalog tree, open tabs, and caches shared by tabs.
@MainActor
@Observable
final class WorkspaceModel {
    enum DatabaseState {
        case loading
        case loaded([DatabaseObject])
        case failed(String)
    }

    let profile: ConnectionProfile
    let client: StarRocksClient
    let history: QueryHistoryStore

    var catalogs: [CatalogInfo] = [CatalogInfo(name: SQLText.defaultCatalog, type: "Internal")] { didSet { completionSchemaDidChange() } }
    private(set) var selectedCatalog = SQLText.defaultCatalog { didSet { completionSchemaDidChange() } }
    var databases: [String] = [] { didSet { completionSchemaDidChange() } }
    var isLoadingDatabases = false
    var databasesError: String?
    var databaseStates: [String: DatabaseState] = [:] { didSet { completionSchemaDidChange() } }
    var expandedDatabases: Set<String> = []
    var sidebarFilter = ""
    var sidebarSelection: String?

    var tabs: [WorkspaceTab] = []
    var selectedTabID: UUID?
    var toast: Toast?

    /// Columns per table for completion and previews.
    private var columnCache: [TableKey: [ColumnInfo]] = [:] { didSet { completionSchemaDidChange() } }
    private var columnMisses: [TableKey: Date] = [:]
    /// When each cached column list and each of the sidebar's object lists loaded, and when an object list last failed to.
    @ObservationIgnored private var columnsLoadedAt: [TableKey: Date] = [:]
    @ObservationIgnored private var objectsLoadedAt: [String: Date] = [:]
    @ObservationIgnored private var objectLoadFailures: [String: Date] = [:]
    @ObservationIgnored private var lastStaleSchemaCheck = Date.distantPast
    /// The completion schema of the sidebar's catalog built from the above, until any of it changes.
    @ObservationIgnored private var completionSchema: SchemaSnapshot?
    /// Changes whenever the completion schema does.
    @ObservationIgnored private(set) var completionSchemaVersion: UInt64 = 0
    private var columnLoads: [String: Task<Void, Never>] = [:]
    private var objectLoads: [String: Task<Void, Never>] = [:]
    private var objectLoadGenerations: [String: UInt64] = [:]
    private var objectLoadGeneration: UInt64 = 0
    private var sqlTabCounter = 0
    private var toastTask: Task<Void, Never>?

    init(profile: ConnectionProfile, client: StarRocksClient) {
        self.profile = profile
        self.client = client
        let defaultCatalog = profile.defaultCatalog?.trimmingCharacters(in: .whitespaces) ?? ""
        selectedCatalog = defaultCatalog.isEmpty ? SQLText.defaultCatalog : defaultCatalog
        history = QueryHistoryStore(directory: AppServices.shared.historyDirectory, profileID: profile.id)
    }

    var serverInfo: ServerInfo { client.serverInfo }

    var versionLabel: String {
        serverInfo.version.map { "StarRocks \($0.shortDescription)" } ?? serverInfo.versionString
    }

    // MARK: Lifecycle

    func start() {
        Task { await loadCatalogs() }
        Task { await reloadDatabases() }
    }

    func shutdown() {
        for tab in tabs { closeResources(of: tab) }
        tabs.removeAll()
        let client = client
        Task.detached { await client.close() }
    }

    // MARK: Catalog tree

    func loadCatalogs() async {
        if let catalogs = try? await client.catalogs(), !catalogs.isEmpty { self.catalogs = catalogs }
    }

    func selectCatalog(_ name: String) {
        guard name != selectedCatalog else { return }
        selectedCatalog = name
        for load in objectLoads.values { load.cancel() } // they answer for the catalog that was selected
        objectLoads.removeAll()
        objectLoadGenerations.removeAll()
        objectsLoadedAt.removeAll()
        objectLoadFailures.removeAll()
        databaseStates.removeAll()
        expandedDatabases.removeAll()
        databases = []
        Task { await reloadDatabases() }
    }

    func reloadDatabases() async {
        isLoadingDatabases = true
        defer { isLoadingDatabases = false }
        let catalog = selectedCatalog
        do {
            let names = try await client.databases(catalog: catalog)
            guard catalog == selectedCatalog else { return } // the user switched catalogs meanwhile
            databases = names
            databasesError = nil
            if expandedDatabases.isEmpty {
                let preferred = profile.defaultDatabase.flatMap { name in names.first { $0 == name } }
                    ?? names.first { !["_statistics_", "information_schema", "sys"].contains($0) }
                if let preferred { setExpanded(preferred, true) }
            }
            for database in expandedDatabases where databases.contains(database) {
                loadObjects(database: database, force: true)
            }
        } catch {
            guard catalog == selectedCatalog else { return }
            databasesError = describe(error)
        }
    }

    func refreshAll() {
        columnCache.removeAll()
        columnMisses.removeAll()
        columnsLoadedAt.removeAll()
        objectLoadFailures.removeAll()
        Task {
            await loadCatalogs()
            await reloadDatabases()
        }
    }

    func setExpanded(_ database: String, _ expanded: Bool) {
        if expanded {
            expandedDatabases.insert(database)
            if databaseStates[database] == nil { loadObjects(database: database) }
        } else {
            expandedDatabases.remove(database)
        }
    }

    func loadObjects(database: String, force: Bool = false) {
        if !force, let state = databaseStates[database], case .loaded = state { return }
        if objectLoads[database] != nil, !force { return }
        if databaseStates[database] == nil { databaseStates[database] = .loading }
        let catalog = selectedCatalog
        objectLoadGeneration &+= 1
        let generation = objectLoadGeneration
        objectLoads[database]?.cancel()
        objectLoads[database] = Task {
            // Only the newest load for this database may publish its result or clear the slot.
            defer { if objectLoadGenerations[database] == generation { objectLoads[database] = nil } }
            do {
                let objects = try await client.objects(catalog: catalog, database: database)
                guard catalog == selectedCatalog, objectLoadGenerations[database] == generation else { return }
                databaseStates[database] = .loaded(objects)
                objectsLoadedAt[database] = Date()
                objectLoadFailures[database] = nil
            } catch {
                guard catalog == selectedCatalog, objectLoadGenerations[database] == generation, !Task.isCancelled else { return }
                objectLoadFailures[database] = Date()
                // A reload that fails keeps the list already shown.
                if case .loaded? = databaseStates[database] { return }
                databaseStates[database] = .failed(describe(error))
            }
        }
        objectLoadGenerations[database] = generation
    }

    func awaitObjects(database: String) async -> [DatabaseObject]? {
        if case let .loaded(objects)? = databaseStates[database] { return objects }
        loadObjects(database: database)
        while let task = objectLoads[database] {
            await task.value
            if objectLoads[database] == task { break }
        }
        if case let .loaded(objects)? = databaseStates[database] { return objects }
        return nil
    }

    func objects(in database: String) -> [DatabaseObject]? {
        if case let .loaded(objects)? = databaseStates[database] { return objects }
        return nil
    }

    func object(database: String, name: String) -> DatabaseObject? {
        objects(in: database)?.first { $0.name == name }
    }

    // MARK: Completion schema

    /// Schema for completion in a session's `catalog`, from the sidebar's metadata and the column cache; built once per
    /// schema change. Databases and objects are the sidebar catalog's; columns are every catalog's.
    func completionSnapshot(currentDatabase: String?, catalog: String) -> SchemaSnapshot {
        let base: SchemaSnapshot
        if let cached = completionSchema {
            base = cached
        } else {
            var indexes: [DatabasePath: SchemaIndex] = [:]
            for (database, state) in databaseStates {
                guard case let .loaded(objects) = state else { continue }
                let index = SchemaIndex(catalog: selectedCatalog, database: database, objects: objects.map(Self.entry))
                indexes[index.path] = index
            }
            base = SchemaSnapshot(currentCatalog: selectedCatalog, currentDatabase: nil, catalogs: catalogs.map(\.name),
                                  databasesByCatalog: databases.isEmpty ? [:] : [selectedCatalog: databases],
                                  indexes: indexes, columnsByTable: columnCache, relationshipsByTable: [:])
            completionSchema = base
        }
        var snapshot = base
        snapshot.currentCatalog = catalog
        snapshot.currentDatabase = currentDatabase
        return snapshot
    }

    private static func entry(_ object: DatabaseObject) -> SchemaSnapshot.ObjectEntry {
        SchemaSnapshot.ObjectEntry(name: object.name, kind: object.kind, comment: object.comment)
    }

    private func completionSchemaDidChange() {
        completionSchema = nil
        completionSchemaVersion &+= 1
    }

    /// The sidebar's name of a database of its catalog, as the server lists it.
    private func knownDatabase(_ path: DatabasePath) -> String? {
        guard DatabasePath(catalog: selectedCatalog, database: path.database) == path else { return nil }
        return databases.first { $0.caseInsensitiveCompare(path.database) == .orderedSame }
    }

    /// Loads what completion reported as missing: object lists, and columns of the referenced tables.
    /// Tables that do not exist, and databases whose list failed to load, are left alone for a minute so typing does
    /// not re-query them.
    func ensureSchema(columns keys: [TableKey], databases missingDatabases: [DatabasePath]) async {
        let now = Date()
        for database in Set(missingDatabases.compactMap(knownDatabase))
        where SchemaCachePolicy.mayRetry(failedAt: objectLoadFailures[database], now: now) {
            _ = await awaitObjects(database: database)
        }
        let wanted = Set(keys).filter { (key: TableKey) -> Bool in
            columnCache[key] == nil && SchemaCachePolicy.mayRetry(failedAt: columnMisses[key], now: now)
        }
        await loadColumns(wanted, recordingMisses: true)
    }

    /// Reloads, in the background, the object lists of `databases` and the cached columns that are older than
    /// `SchemaCachePolicy.maxAge`, so tables created elsewhere appear. Checks at most every 30 seconds. External
    /// catalogs are left alone: their metadata comes from a remote metastore.
    func refreshStaleSchema(databases inUse: [DatabasePath]) {
        let now = Date()
        guard now.timeIntervalSince(lastStaleSchemaCheck) > 30 else { return }
        lastStaleSchemaCheck = now
        for database in Set(inUse.filter(\.isInternal).compactMap(knownDatabase)) {
            guard case .loaded? = databaseStates[database], objectLoads[database] == nil,
                  let loadedAt = objectsLoadedAt[database], SchemaCachePolicy.isStale(loadedAt: loadedAt, now: now) else { continue }
            loadObjects(database: database, force: true)
        }
        let staleColumns = columnsLoadedAt.filter { (key: TableKey, loadedAt: Date) -> Bool in
            key.databasePath.isInternal && SchemaCachePolicy.isStale(loadedAt: loadedAt, now: now)
        }
        if !staleColumns.isEmpty { Task { await loadColumns(Set(staleColumns.keys), recordingMisses: false) } }
    }

    /// After DDL run in a session of `catalog`: reloads the object lists of the databases `sql` names and drops the
    /// cached columns of its tables.
    func schemaDidChange(after sql: String, catalog: String, currentDatabase: String?) {
        let change = SchemaChange(sql: sql, currentCatalog: catalog, currentDatabase: currentDatabase)
        if change.changesCatalogList { Task { await loadCatalogs() } }
        if change.changesDatabaseList { Task { await reloadDatabases() } }
        for database in Set(change.databases.compactMap(knownDatabase)) where databaseStates[database] != nil {
            loadObjects(database: database, force: true)
        }
        for key in change.tables {
            columnCache[key] = nil
            columnsLoadedAt[key] = nil
            columnMisses[key] = nil
        }
    }

    /// Loads the columns of `keys`: one query per internal database, one `DESC` per table of an external catalog. A table
    /// missing from the answer is remembered as missing (`recordingMisses`) or dropped from the cache (a reload: it was
    /// dropped on the server).
    private func loadColumns(_ keys: Set<TableKey>, recordingMisses: Bool) async {
        for (path, group) in Dictionary(grouping: keys, by: \.databasePath) {
            let loadKey = path.description + "\u{1F}" + group.map(\.table).sorted().joined(separator: ",")
            if let running = columnLoads[loadKey] {
                await running.value
                continue
            }
            let task = Task {
                guard let columns = await queryColumns(of: group, in: path) else { return }
                let loadedAt = Date()
                for key in group {
                    if let list = columns[key] {
                        columnCache[key] = list
                        columnsLoadedAt[key] = loadedAt
                    } else if recordingMisses {
                        columnMisses[key] = loadedAt
                    } else {
                        columnCache[key] = nil
                        columnsLoadedAt[key] = nil
                    }
                }
            }
            columnLoads[loadKey] = task
            await task.value
            columnLoads[loadKey] = nil
        }
    }

    /// The columns the server has for `keys` (all of one database), or `nil` when it could not be asked. StarRocks
    /// compares names exactly, so they are sent as the object list spells them.
    private func queryColumns(of keys: [TableKey], in path: DatabasePath) async -> [TableKey: [ColumnInfo]]? {
        let snapshot = completionSnapshot(currentDatabase: nil, catalog: path.catalog)
        let database = snapshot.databases(in: path.catalog)?.first { $0.caseInsensitiveCompare(path.database) == .orderedSame } ?? path.database
        func name(of key: TableKey) -> String { snapshot.object(named: key.table, in: path.database)?.name ?? key.table }
        var result: [TableKey: [ColumnInfo]] = [:]
        if path.isInternal {
            guard let columns = try? await client.columnsByTable(database: database, tables: keys.map(name)) else { return nil }
            for (table, list) in columns { result[TableKey(database: database, table: table)] = list }
        } else {
            for key in keys {
                guard let list = try? await client.describedColumns(catalog: path.catalog, database: database, table: name(of: key)),
                      !list.isEmpty else { continue }
                result[key] = list
            }
        }
        return result
    }

    // MARK: Tabs

    var selectedTab: WorkspaceTab? { tabs.first { $0.id == selectedTabID } }

    var selectedSQL: SQLTabModel? {
        if case let .sql(model)? = selectedTab?.kind { return model }
        return nil
    }

    var selectedOperations: OperationsModel? {
        if case let .operations(model)? = selectedTab?.kind { return model }
        return nil
    }

    func openObject(_ object: DatabaseObject, section: ObjectDetailModel.Section? = nil) {
        if let existing = tabs.first(where: { if case let .object(model) = $0.kind { model.object.id == object.id } else { false } }) {
            selectedTabID = existing.id
            if let section, case let .object(model) = existing.kind { model.select(section) }
            return
        }
        let model = ObjectDetailModel(object: object, workspace: self)
        if let section { model.select(section) }
        let tab = WorkspaceTab(kind: .object(model))
        tabs.append(tab)
        selectedTabID = tab.id
    }

    @discardableResult
    func openSQL(text: String = "", database: String? = nil, catalog: String? = nil, run: Bool = false) -> SQLTabModel {
        sqlTabCounter += 1
        let context = catalog.map { ($0, database) } ?? sidebarContextHint(database: database)
        let model = SQLTabModel(title: "Query \(sqlTabCounter)", text: text, database: context.1, catalog: context.0, workspace: self)
        let tab = WorkspaceTab(kind: .sql(model))
        tabs.append(tab)
        selectedTabID = tab.id
        if run { model.runAll() }
        return model
    }

    /// The knowledge tab of a database (one per database).
    func openKnowledge(database: String) {
        if let existing = tabs.first(where: { (tab: WorkspaceTab) -> Bool in
            if case let .knowledge(model) = tab.kind { return model.key.database == database }
            return false
        }) {
            selectedTabID = existing.id
            return
        }
        let tab = WorkspaceTab(kind: .knowledge(KnowledgeTabModel(workspace: self, database: database)))
        tabs.append(tab)
        selectedTabID = tab.id
    }

    func openOperations(section: OperationsModel.Section = .running) {
        if let model = selectOperationsTab() {
            model.section = section
            return
        }
        addOperationsTab(OperationsModel(workspace: self, section: section))
    }

    /// Loads of one database and/or type (`STREAM_LOAD`, …); other filters are reset.
    func openLoads(database: String? = nil, type: String? = nil) {
        if let model = selectOperationsTab() {
            model.show(.loads, database: database, loadType: type, setsLoadScope: true)
            return
        }
        addOperationsTab(OperationsModel(workspace: self, section: .loads, database: database, loadFilter: LoadFilter(type: type)))
    }

    /// Selects the existing Operations tab (one per window) and returns its model.
    private func selectOperationsTab() -> OperationsModel? {
        for tab in tabs {
            if case let .operations(model) = tab.kind {
                selectedTabID = tab.id
                return model
            }
        }
        return nil
    }

    private func addOperationsTab(_ model: OperationsModel) {
        let tab = WorkspaceTab(kind: .operations(model))
        tabs.append(tab)
        selectedTabID = tab.id
    }

    func close(_ tab: WorkspaceTab) {
        guard let index = tabs.firstIndex(of: tab) else { return }
        closeResources(of: tab)
        tabs.remove(at: index)
        if selectedTabID == tab.id {
            selectedTabID = tabs.indices.contains(index) ? tabs[index].id : tabs.last?.id
        }
    }

    func closeSelectedTab() {
        if let selectedTab { close(selectedTab) }
    }

    func selectTab(offset: Int) {
        guard !tabs.isEmpty else { return }
        let current = tabs.firstIndex { $0.id == selectedTabID } ?? 0
        selectedTabID = tabs[(current + offset + tabs.count) % tabs.count].id
    }

    func moveTab(_ id: UUID, to target: UUID) {
        guard let from = tabs.firstIndex(where: { $0.id == id }), let to = tabs.firstIndex(where: { $0.id == target }), from != to else { return }
        let tab = tabs.remove(at: from)
        tabs.insert(tab, at: to)
    }

    private func closeResources(of tab: WorkspaceTab) {
        switch tab.kind {
        case let .sql(model): model.close()
        case let .operations(model): model.close()
        case let .knowledge(model): model.stopWatching()
        case .object: break
        }
    }

    /// Catalog and database for new SQL tabs: the open object's, the current tab's, or the sidebar's.
    private func sidebarContextHint(database: String?) -> (String, String?) {
        if let database { return (selectedCatalog, database) }
        if case let .object(model)? = selectedTab?.kind { return (model.object.catalog, model.object.database) }
        if case let .sql(model)? = selectedTab?.kind { return (model.catalog, model.database) }
        let configured = profile.defaultDatabase?.trimmingCharacters(in: .whitespacesAndNewlines)
        // Before the database list has loaded, the tab's session uses the profile's default database: completion must too.
        if databases.isEmpty, let configured, !configured.isEmpty, isProfileCatalog(selectedCatalog) { return (selectedCatalog, configured) }
        let preferred = configured.flatMap { name in databases.contains(name) ? name : nil }
        return (selectedCatalog, preferred ?? expandedDatabases.sorted().first)
    }

    /// The catalog the profile's default database belongs to.
    private func isProfileCatalog(_ name: String) -> Bool {
        let configured = profile.defaultCatalog?.trimmingCharacters(in: .whitespaces) ?? ""
        return name == (configured.isEmpty ? SQLText.defaultCatalog : configured)
    }

    // MARK: Feedback

    func showToast(_ message: String, isError: Bool = false) {
        toast = Toast(message: message, isError: isError)
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(isError ? 5 : 2.5))
            guard !Task.isCancelled else { return }
            toast = nil
        }
    }
}
