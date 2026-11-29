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

    var isSQL: Bool { if case .sql = kind { true } else { false } }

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

    /// What completion knows of this connection's schema, and how often names are used.
    let completionSchema: CompletionSchemaStore
    let completionUsage: CompletionUsageTracker

    var catalogs: [CatalogInfo] = [CatalogInfo(name: SQLText.defaultCatalog, type: "Internal")] {
        didSet { completionSchema.setCatalogs(catalogs.map(\.name)) }
    }
    private(set) var selectedCatalog = SQLText.defaultCatalog
    var databases: [String] = []
    var isLoadingDatabases = false
    var databasesError: String?
    var databaseStates: [String: DatabaseState] = [:]
    var expandedDatabases: Set<String> = []
    var sidebarFilter = ""
    var sidebarSelection: String?

    var tabs: [WorkspaceTab] = []
    var selectedTabID: UUID? { didSet { if selectedTabID != oldValue { completionContextDidChange() } } }
    var toast: Toast?

    private var objectLoads: [String: Task<Void, Never>] = [:]
    private var objectLoadGenerations: [String: UInt64] = [:]
    private var objectLoadGeneration: UInt64 = 0
    /// Object lists that only completion asked for: databases of catalogs the sidebar does not show.
    @ObservationIgnored private var otherObjectLoads: [ServerDatabase: Task<Void, Never>] = [:]
    private var sqlTabCounter = 0
    private var toastTask: Task<Void, Never>?

    /// `historyDirectory` and `knowledge`: the app's own, unless a test passes others.
    init(profile: ConnectionProfile, client: StarRocksClient, historyDirectory: URL? = nil, knowledge: KnowledgeStore = KnowledgeStore()) {
        self.profile = profile
        self.client = client
        let defaultCatalog = profile.defaultCatalog?.trimmingCharacters(in: .whitespaces) ?? ""
        selectedCatalog = defaultCatalog.isEmpty ? SQLText.defaultCatalog : defaultCatalog
        let history = QueryHistoryStore(directory: historyDirectory ?? AppServices.shared.historyDirectory, profileID: profile.id)
        self.history = history
        completionSchema = CompletionSchemaStore(loader: CompletionSchemaLoader(client: client, profile: profile, knowledge: knowledge))
        completionUsage = CompletionUsageTracker(history: { await history.all() })
        completionSchema.loadDatabaseList = { [weak self] catalog in await self?.loadDatabaseList(catalog) }
        completionSchema.loadObjectList = { [weak self] database, reload in await self?.loadObjectList(database, reload: reload) }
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
        completionSchema.stop()
        completionUsage.stop()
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
            completionSchema.setDatabases(names, in: catalog)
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
        completionSchema.reset()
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
                let list = await Self.objectList(objects, of: ServerDatabase(catalog: catalog, name: database))
                guard catalog == selectedCatalog, objectLoadGenerations[database] == generation else { return }
                databaseStates[database] = .loaded(objects)
                completionSchema.objectsDidLoad(list)
            } catch {
                guard catalog == selectedCatalog, objectLoadGenerations[database] == generation, !Task.isCancelled else { return }
                completionSchema.objectsDidFail(ServerDatabase(catalog: catalog, name: database))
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

    // MARK: Completion

    /// Prepared off the main actor: a database can have tens of thousands of objects.
    private static func objectList(_ objects: [DatabaseObject], of database: ServerDatabase) async -> CompletionObjectList {
        await Task.detached(priority: .userInitiated) { CompletionObjectList(database: database, objects: objects) }.value
    }

    /// Loads a catalog's databases for completion.
    private func loadDatabaseList(_ catalog: String) async {
        do {
            completionSchema.setDatabases(try await client.databases(catalog: catalog), in: catalog)
        } catch {
            completionSchema.databasesDidFail(in: catalog)
        }
    }

    /// Loads a database's object list for completion, unless it has it (`reload`: even then). A running load counts. The
    /// sidebar shows what loads for its own catalog.
    private func loadObjectList(_ database: ServerDatabase, reload: Bool) async {
        guard database.catalog == selectedCatalog else { return await loadOtherObjectList(database, reload: reload) }
        if objectLoads[database.name] == nil, reload || !completionSchema.hasList(of: database) {
            loadObjects(database: database.name, force: true)
        }
        while database.catalog == selectedCatalog, let task = objectLoads[database.name] {
            await task.value
            if objectLoads[database.name] == task { break }
        }
    }

    private func loadOtherObjectList(_ database: ServerDatabase, reload: Bool) async {
        if let running = otherObjectLoads[database] { return await running.value }
        guard reload || !completionSchema.hasList(of: database) else { return }
        let task = Task {
            do {
                let objects = try await client.objects(catalog: database.catalog, database: database.name)
                completionSchema.objectsDidLoad(await Self.objectList(objects, of: database))
            } catch {
                completionSchema.objectsDidFail(database)
            }
            otherObjectLoads[database] = nil
        }
        otherObjectLoads[database] = task
        await task.value
    }

    /// The SQL tab in front, or its database, changed: that database's schema loads in the background.
    func completionContextDidChange() {
        if let model = selectedSQL {
            completionUsage.prepare()
            completionSchema.focus(on: model.database.map { ServerDatabase(catalog: model.catalog, name: $0) }, text: model.text)
        } else if !tabs.contains(where: \.isSQL) {
            completionSchema.focus(on: nil, text: "")
        }
    }

    /// After DDL run in a session of `catalog`: reloads the object lists of the databases `sql` names and what completion
    /// knows of its tables.
    func schemaDidChange(after sql: String, catalog: String, currentDatabase: String?) {
        let change = SchemaChange(sql: sql, currentCatalog: catalog, currentDatabase: currentDatabase)
        completionSchema.schemaDidChange(change)
        if change.changesCatalogList { Task { await loadCatalogs() } }
        if change.changesDatabaseList { reloadDatabaseLists(after: change, catalog: catalog) }
        for path in change.databases {
            if DatabasePath(catalog: selectedCatalog, database: path.database) == path {
                guard let name = listedName(path.database), databaseStates[name] != nil else { continue }
                loadObjects(database: name, force: true)
            } else {
                Task { await completionSchema.reloadList(of: path) }
            }
        }
    }

    /// The sidebar's spelling of a database: exactly that, or in another letter case.
    private func listedName(_ name: String) -> String? {
        databases.contains(name) ? name : databases.first { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// `CREATE DATABASE crm` in `catalog`, `CREATE DATABASE lake.crm` in another.
    private func reloadDatabaseLists(after change: SchemaChange, catalog: String) {
        let named = catalogs.map(\.name).filter { (name: String) -> Bool in
            change.databases.contains { $0.database == name.lowercased() || $0.catalog == name.lowercased() }
        }
        for changed in Set(named + [catalog]) {
            if changed == selectedCatalog {
                Task { await reloadDatabases() }
            } else if completionSchema.hasDatabases(of: changed) {
                Task { await loadDatabaseList(changed) }
            }
        }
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
        completionContextDidChange()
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
