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
    /// Lists of catalogs and databases being loaded, each by a number of its own.
    @ObservationIgnored private var listLoads: [UInt64: Task<Void, Never>] = [:]
    @ObservationIgnored private var listLoadCounter: UInt64 = 0
    /// The window closed: what its tabs still do ends, and nothing new starts.
    @ObservationIgnored private(set) var isShutDown = false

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
        inBackground { await $0.loadCatalogs() }
        inBackground { await $0.reloadDatabases() }
    }

    /// The window closes. Tabs and their work refer to the workspace: letting go of them here is what releases it, once
    /// the last of their statements and exports has ended.
    func shutdown() {
        guard !isShutDown else { return }
        isShutDown = true
        for tab in tabs { closeResources(of: tab) }
        tabs.removeAll()
        for load in objectLoads.values { load.cancel() }
        for load in otherObjectLoads.values { load.cancel() }
        for load in listLoads.values { load.cancel() }
        toastTask?.cancel()
        completionSchema.stop()
        completionUsage.stop()
        let client = client
        Task.detached { await client.close() }
    }

    /// Loads lists until done, or the window closes.
    private func inBackground(_ load: @escaping @MainActor (WorkspaceModel) async -> Void) {
        guard !isShutDown else { return }
        listLoadCounter &+= 1
        let id = listLoadCounter
        listLoads[id] = Task {
            await load(self)
            listLoads[id] = nil
        }
    }

    // MARK: Catalog tree

    func loadCatalogs() async {
        guard !isShutDown else { return }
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
        inBackground { await $0.reloadDatabases() }
    }

    func reloadDatabases() async {
        guard !isShutDown else { return }
        isLoadingDatabases = true
        defer { isLoadingDatabases = false }
        let catalog = selectedCatalog
        do {
            let names = try await client.databases(catalog: catalog)
            // The user switched catalogs meanwhile, or closed the window.
            guard catalog == selectedCatalog, !isShutDown else { return }
            forgetObjects(except: Set(names))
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

    /// The lists of databases that are gone, those on their way included.
    private func forgetObjects(except names: Set<String>) {
        for database in Set(databaseStates.keys).union(objectLoads.keys) where !names.contains(database) {
            objectLoadGenerations[database] = nil
            objectLoads[database]?.cancel()
            objectLoads[database] = nil
            databaseStates[database] = nil
        }
    }

    func refreshAll() {
        completionSchema.reset()
        inBackground {
            await $0.loadCatalogs()
            await $0.reloadDatabases()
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
        guard !isShutDown else { return }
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
                let list = await completionSchema.prepareList(of: ServerDatabase(catalog: catalog, name: database), objects: objects)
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

    /// Loads a catalog's databases for completion.
    private func loadDatabaseList(_ catalog: String) async {
        guard !isShutDown else { return }
        do {
            completionSchema.setDatabases(try await client.databases(catalog: catalog), in: catalog)
        } catch {
            completionSchema.databasesDidFail(in: catalog)
        }
    }

    /// Loads a database's object list for completion, unless it has it (`reload`: even then). A running load counts. The
    /// sidebar shows what loads for its own catalog.
    private func loadObjectList(_ database: ServerDatabase, reload: Bool) async {
        guard !isShutDown else { return }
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
                completionSchema.objectsDidLoad(await completionSchema.prepareList(of: database, objects: objects))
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
        guard !isShutDown else { return }
        let change = SchemaChange(sql: sql, currentCatalog: catalog, currentDatabase: currentDatabase)
        completionSchema.schemaDidChange(change)
        if change.changesCatalogList { inBackground { await $0.loadCatalogs() } }
        if change.changesDatabaseList { reloadDatabaseLists(after: change, catalog: catalog) }
        for path in change.databases {
            if DatabasePath(catalog: selectedCatalog, database: path.database) == path {
                guard let name = listedName(path.database), databaseStates[name] != nil else { continue }
                loadObjects(database: name, force: true)
            } else {
                inBackground { await $0.completionSchema.reloadList(of: path) }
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
                inBackground { await $0.reloadDatabases() }
            } else if completionSchema.hasDatabases(of: changed) {
                inBackground { await $0.loadDatabaseList(changed) }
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
        add(WorkspaceTab(kind: .object(model)))
    }

    @discardableResult
    func openSQL(text: String = "", database: String? = nil, catalog: String? = nil, run: Bool = false) -> SQLTabModel {
        sqlTabCounter += 1
        let context = catalog.map { ($0, database) } ?? sidebarContextHint(database: database)
        let model = SQLTabModel(title: "Query \(sqlTabCounter)", text: text, database: context.1, catalog: context.0, workspace: self)
        add(WorkspaceTab(kind: .sql(model)))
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
        add(WorkspaceTab(kind: .knowledge(KnowledgeTabModel(workspace: self, database: database))))
    }

    func openOperations(section: OperationsModel.Section = .running) {
        if let model = selectOperationsTab() {
            model.section = section
            return
        }
        add(WorkspaceTab(kind: .operations(OperationsModel(workspace: self, section: section))))
    }

    /// Loads of one database and/or type (`STREAM_LOAD`, …); other filters are reset.
    func openLoads(database: String? = nil, type: String? = nil) {
        if let model = selectOperationsTab() {
            model.show(.loads, database: database, loadType: type, setsLoadScope: true)
            return
        }
        let model = OperationsModel(workspace: self, section: .loads, database: database, loadFilter: LoadFilter(type: type))
        add(WorkspaceTab(kind: .operations(model)))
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

    /// Shows a new tab; after the window closed it is closed at once, as nothing would let go of it later.
    private func add(_ tab: WorkspaceTab) {
        guard !isShutDown else { return closeResources(of: tab) }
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
        case let .object(model): model.close()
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

    /// Goes nowhere once the window closed.
    func showToast(_ message: String, isError: Bool = false) {
        guard !isShutDown else { return }
        toast = Toast(message: message, isError: isError)
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(isError ? 5 : 2.5))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }
}
