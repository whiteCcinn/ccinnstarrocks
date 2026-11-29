import CcinnStarRocksKit
import Foundation
import StarRocksKit

/// How the tables of the loaded databases join: declared constraints (from the object lists) and the knowledge base's
/// relationships, merged off the main actor whenever either changes.
@MainActor
final class CompletionRelationships {
    private struct Known {
        var read: KnownRelationships?
        var checkedAt = Date.distantPast
        var isReading = false
    }

    /// The knowledge file is looked at this often at most while completion is in use.
    static let knowledgeCheckInterval: TimeInterval = 5

    /// Under both tables of each relationship.
    private(set) var index: [TableKey: [SchemaRelationship]] = [:]
    /// `index` changed.
    var didChange: @MainActor () -> Void = {}

    private let loader: CompletionSchemaLoader
    private let now: @MainActor () -> Date
    private var declared: [ServerDatabase: [SchemaRelationship]] = [:]
    private var known: [ServerDatabase: Known] = [:]
    private var mergeGeneration: UInt64 = 0
    private var isStopped = false

    init(loader: CompletionSchemaLoader, now: @escaping @MainActor () -> Date) {
        self.loader = loader
        self.now = now
    }

    // MARK: Declared constraints

    /// What a loaded object list declares.
    func setDeclared(_ relationships: [SchemaRelationship], of database: ServerDatabase) {
        guard !isStopped, declared[database] ?? [] != relationships else { return }
        declared[database] = relationships
        merge()
    }

    // MARK: Knowledge base

    /// Reads the database's knowledge when its file changed; looks at most every few seconds. Knowledge covers the
    /// internal catalog.
    func refreshKnown(_ database: ServerDatabase) {
        let state = known[database] ?? Known()
        guard !isStopped, database.isInternal, !state.isReading,
              now().timeIntervalSince(state.checkedAt) >= Self.knowledgeCheckInterval else { return }
        known[database] = Known(read: state.read, checkedAt: now(), isReading: true)
        let loader = loader
        Task(priority: .utility) { [weak self] in
            let read = await loader.knownRelationships(database, state.read)
            self?.didRead(read, of: database)
        }
    }

    private func didRead(_ read: KnownRelationships?, of database: ServerDatabase) {
        // Forgotten meanwhile: the database was dropped.
        guard !isStopped, known[database] != nil else { return }
        known[database]?.isReading = false
        guard let read else { return }
        let changed = (known[database]?.read?.relationships ?? []) != read.relationships
        known[database]?.read = read
        if changed { merge() }
    }

    // MARK: Forgetting

    /// The knowledge is looked at again when next needed; what is known stays until then.
    func expire() {
        for database in known.keys { known[database]?.checkedAt = .distantPast }
    }

    /// Forgets the databases `isGone` names.
    func forget(_ isGone: (ServerDatabase) -> Bool) {
        let gone = Set(declared.keys).union(known.keys).filter(isGone)
        guard !gone.isEmpty else { return }
        for database in gone {
            declared[database] = nil
            known[database] = nil
        }
        merge()
    }

    func stop() {
        isStopped = true
    }

    // MARK: Merging

    private func merge() {
        mergeGeneration &+= 1
        let generation = mergeGeneration
        let sets = Array(declared.values) + known.values.compactMap { $0.read?.relationships }
        let current = index
        Task { [weak self] in
            let merged = await Task.detached(priority: .utility) { () -> [TableKey: [SchemaRelationship]]? in
                let merged = SchemaRelationships.index(sets)
                return merged == current ? nil : merged
            }.value
            guard let self, !self.isStopped, generation == self.mergeGeneration, let merged else { return }
            self.index = merged
            self.didChange()
        }
    }
}
