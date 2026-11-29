import CcinnStarRocksKit
import Foundation
import StarRocksKit

/// Where the completion schema comes from: the server and the knowledge base, or a test.
struct CompletionSchemaLoader: Sendable {
    /// The columns of `tables` (`nil`: of every table, for internal databases only), by table, both as the server spells
    /// them. A table missing from the answer does not exist.
    var columns: @Sendable (_ database: ServerDatabase, _ tables: [String]?) async throws -> [String: [ColumnInfo]]
    /// What the knowledge base says about joins in a database; `nil` when that is still `previous`.
    var knownRelationships: @Sendable (_ database: ServerDatabase, _ previous: KnownRelationships?) async -> KnownRelationships?

    init(columns: @escaping @Sendable (ServerDatabase, [String]?) async throws -> [String: [ColumnInfo]],
         knownRelationships: @escaping @Sendable (ServerDatabase, KnownRelationships?) async -> KnownRelationships?) {
        self.columns = columns
        self.knownRelationships = knownRelationships
    }

    /// Reads through `client`'s pool and the knowledge base of `profile`'s cluster.
    init(client: StarRocksClient, profile: ConnectionProfile, knowledge: KnowledgeStore = KnowledgeStore()) {
        let cluster = ClusterKey(profile: profile)
        self.init(columns: { database, tables in
            if database.isInternal { return try await client.columnsByTable(database: database.name, tables: tables) }
            return try await Self.describe(tables ?? [], of: database, client: client)
        }, knownRelationships: { database, previous in
            guard database.isInternal else { return previous == nil ? KnownRelationships(file: nil, relationships: []) : nil }
            let key = DatabaseKey(cluster: cluster, catalog: database.catalog, database: database.name)
            return await Task.detached(priority: .utility) { knowledge.knownRelationships(of: key, unless: previous) }.value
        })
    }

    /// One `DESC` per table of an external catalog. A table the server refuses (gone, no privilege) has no columns here.
    private static func describe(_ tables: [String], of database: ServerDatabase, client: StarRocksClient) async throws -> [String: [ColumnInfo]] {
        var columns: [String: [ColumnInfo]] = [:]
        for table in tables {
            do {
                let list = try await client.describedColumns(catalog: database.catalog, database: database.name, table: table)
                if !list.isEmpty { columns[table] = list }
            } catch where error.isServerRefusal {
                continue
            }
        }
        return columns
    }
}

/// One database's objects, prepared for completion once per load. Building it costs the number of objects: not for the
/// main actor.
struct CompletionObjectList: Sendable {
    let database: ServerDatabase
    let index: SchemaIndex
    /// The joins its tables declare (`foreign_key_constraints`).
    let declared: [SchemaRelationship]
    /// By lower-cased name, where several objects' names differ only by letter case.
    private let spellings: [String: [String]]

    init(database: ServerDatabase, objects: [DatabaseObject]) {
        self.database = database
        index = SchemaIndex(catalog: database.catalog, database: database.name, objects: objects.map { (object: DatabaseObject) -> SchemaSnapshot.ObjectEntry in
            SchemaSnapshot.ObjectEntry(name: object.name, kind: object.kind, comment: object.comment)
        })
        declared = SchemaRelationships.declared(objects)
        spellings = Dictionary(grouping: objects.map(\.name)) { $0.lowercased() }.filter { $0.value.count > 1 }
    }

    /// The tables `name` (any letter case) may mean, as the server spells them; `name` itself when none is listed.
    func tableNames(matching name: String) -> [String] {
        if let several = spellings[name.lowercased()] { return several }
        return [index.object(named: name)?.name ?? name]
    }
}

extension Error {
    /// The server answered, and said no (a missing privilege, an unknown table). The connection is fine.
    var isServerRefusal: Bool {
        guard let error = self as? StarRocksError else { return false }
        return error.kind == .server || error.kind == .authentication
    }

    /// The work was abandoned, which says nothing about the server.
    var isCancellation: Bool {
        self is CancellationError || (self as? StarRocksError)?.kind == .cancelled
    }
}
