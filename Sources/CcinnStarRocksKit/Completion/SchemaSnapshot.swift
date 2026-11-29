import Foundation
import StarRocksKit

/// Case-insensitive `catalog.database` key.
public struct DatabasePath: Hashable, Sendable, CustomStringConvertible {
    public let catalog: String
    public let database: String

    public init(catalog: String = SQLText.defaultCatalog, database: String) {
        self.catalog = catalog.lowercased()
        self.database = database.lowercased()
    }

    /// In StarRocks' own storage. Every other catalog answers metadata queries through a remote metastore.
    public var isInternal: Bool { catalog == SQLText.defaultCatalog }

    public var description: String { isInternal ? database : "\(catalog).\(database)" }
}

/// A database as the server spells it: StarRocks compares catalog, database and table names exactly, so statements are
/// sent with this spelling, never with a lower-cased key.
public struct ServerDatabase: Hashable, Sendable, Comparable, CustomStringConvertible {
    public let catalog: String
    public let name: String

    public init(catalog: String = SQLText.defaultCatalog, name: String) {
        self.catalog = catalog
        self.name = name
    }

    public var path: DatabasePath { DatabasePath(catalog: catalog, database: name) }
    public var isInternal: Bool { catalog == SQLText.defaultCatalog }
    public var description: String { isInternal ? name : catalog + "." + name }

    /// StarRocks' own databases, which completion never loads by itself.
    public var isSystem: Bool { ["_statistics_", "information_schema", "sys"].contains(name.lowercased()) }

    public static func < (lhs: ServerDatabase, rhs: ServerDatabase) -> Bool { (lhs.catalog, lhs.name) < (rhs.catalog, rhs.name) }
}

/// Case-insensitive `catalog.database.table` key.
public struct TableKey: Hashable, Sendable, CustomStringConvertible {
    public let catalog: String
    public let database: String
    public let table: String

    public init(catalog: String = SQLText.defaultCatalog, database: String, table: String) {
        self.catalog = catalog.lowercased()
        self.database = database.lowercased()
        self.table = table.lowercased()
    }

    public var databasePath: DatabasePath { DatabasePath(catalog: catalog, database: database) }

    public var description: String { "\(databasePath).\(table)" }
}

/// What completion knows about the schema. Built by the app from lazily loaded metadata; immutable,
/// so completion runs off the main actor without locks. Names without a catalog resolve in the current one.
public struct SchemaSnapshot: Sendable {
    public struct ObjectEntry: Sendable, Hashable {
        public let name: String
        public let kind: ObjectKind
        /// The object's comment, shown with the selected suggestion.
        public let comment: String?

        public init(name: String, kind: ObjectKind, comment: String? = nil) {
            self.name = name
            self.kind = kind
            self.comment = comment
        }
    }

    public var currentCatalog: String
    public var currentDatabase: String?
    public var catalogs: [String]
    /// Per catalog (keys lower-cased); a catalog without any has not loaded.
    public var databasesByCatalog: [String: [String]]
    /// Per database; a database without one has not loaded.
    public var indexes: [DatabasePath: SchemaIndex]
    public var columnsByTable: [TableKey: [ColumnInfo]]
    /// How tables join, under both tables.
    public var relationshipsByTable: [TableKey: [SchemaRelationship]]

    /// `databases` and `objectsByDatabase` are the current catalog's.
    public init(currentCatalog: String = SQLText.defaultCatalog, currentDatabase: String? = nil, catalogs: [String] = [],
                databases: [String] = [], objectsByDatabase: [String: [ObjectEntry]] = [:],
                columnsByTable: [TableKey: [ColumnInfo]] = [:], relationshipsByTable: [TableKey: [SchemaRelationship]] = [:]) {
        let indexed = objectsByDatabase.map { (name: String, objects: [ObjectEntry]) -> (DatabasePath, SchemaIndex) in
            (DatabasePath(catalog: currentCatalog, database: name), SchemaIndex(catalog: currentCatalog, database: name, objects: objects))
        }
        self.init(currentCatalog: currentCatalog, currentDatabase: currentDatabase, catalogs: catalogs,
                  databasesByCatalog: databases.isEmpty ? [:] : [currentCatalog: databases],
                  indexes: Dictionary(indexed, uniquingKeysWith: { $1 }),
                  columnsByTable: columnsByTable, relationshipsByTable: relationshipsByTable)
    }

    /// From indexes built when each database loaded.
    public init(currentCatalog: String, currentDatabase: String?, catalogs: [String], databasesByCatalog: [String: [String]],
                indexes: [DatabasePath: SchemaIndex], columnsByTable: [TableKey: [ColumnInfo]],
                relationshipsByTable: [TableKey: [SchemaRelationship]]) {
        self.currentCatalog = currentCatalog
        self.currentDatabase = currentDatabase
        self.catalogs = catalogs
        self.databasesByCatalog = Dictionary(databasesByCatalog.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { $1 })
        self.indexes = indexes
        self.columnsByTable = columnsByTable
        self.relationshipsByTable = relationshipsByTable
    }

    // MARK: Names

    /// The current catalog's databases; empty until they have loaded.
    public var databases: [String] { databases(in: currentCatalog) ?? [] }

    /// A catalog's databases; `nil` until they have loaded.
    public func databases(in catalog: String) -> [String]? {
        databasesByCatalog[catalog.lowercased()]
    }

    public func isCatalog(_ name: String) -> Bool {
        catalogs.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    public func isDatabase(_ name: String, catalog: String? = nil) -> Bool {
        databases(in: catalog ?? currentCatalog)?.contains { $0.caseInsensitiveCompare(name) == .orderedSame } ?? false
    }

    /// The key of a database named in a statement.
    public func path(database: String, catalog: String? = nil) -> DatabasePath {
        DatabasePath(catalog: catalog ?? currentCatalog, database: database)
    }

    /// The key of a table named in a statement.
    public func key(database: String, table: String, catalog: String? = nil) -> TableKey {
        TableKey(catalog: catalog ?? currentCatalog, database: database, table: table)
    }

    // MARK: Schema

    public func index(of database: String, catalog: String? = nil) -> SchemaIndex? {
        indexes[path(database: database, catalog: catalog)]
    }

    /// The index of the current database, if it has loaded.
    var currentIndex: SchemaIndex? { currentDatabase.flatMap { index(of: $0) } }

    public func objects(in database: String, catalog: String? = nil) -> [ObjectEntry]? {
        index(of: database, catalog: catalog)?.objects
    }

    public func object(named name: String, in database: String, catalog: String? = nil) -> ObjectEntry? {
        index(of: database, catalog: catalog)?.object(named: name)
    }

    public func columns(database: String, table: String, catalog: String? = nil) -> [ColumnInfo]? {
        columnsByTable[key(database: database, table: table, catalog: catalog)]
    }
}
