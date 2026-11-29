import Foundation
import StarRocksKit

/// Which tables of an internal database completion loads columns for in the background, and by which queries.
///
/// `information_schema.columns` answers one table at once, but any longer list of tables costs a scan of the whole
/// database (a `TABLE_NAME IN (…)` is not pushed down: 2 and 1,000 names took as long as all 2,000). So the tables the
/// editor names load one by one, and the rest in a single query for the whole database, unless that is too large.
public struct ColumnPreloadPlan: Sendable, Equatable {
    /// A database with more tables and views than this is never loaded as a whole.
    public static let tableLimit = 2_000
    /// Tables loaded one by one at most, before the whole database.
    public static let namedLimit = 8
    /// Tables of one step, each a query of its own; a step changes what completion knows once.
    public static let batchSize = 8

    public enum Step: Sendable, Equatable {
        /// One query per table, as the server spells them.
        case tables([String])
        /// One query.
        case wholeDatabase
    }

    public let steps: [Step]

    /// For the tables, views and materialized views of `index` that are not `known` yet. `wanted`: the tables the editor
    /// names, which load first.
    public init(index: SchemaIndex, named wanted: Set<TableKey>, known: (TableKey) -> Bool) {
        let relations = index.objects.filter { Self.isRelation($0.kind) }
        var named: [String] = []
        var others: [String] = []
        for object in relations {
            let key = TableKey(catalog: index.catalog, database: index.database, table: object.name)
            guard !known(key) else { continue }
            if wanted.contains(key) { named.append(object.name) } else { others.append(object.name) }
        }
        steps = Self.steps(named: named, others: others, relationCount: relations.count)
    }

    /// For the cached columns of `stale` tables that are to be read again.
    public init(index: SchemaIndex, reloading stale: Set<TableKey>) {
        let relations = index.objects.filter { Self.isRelation($0.kind) }
        let names = index.objects.map(\.name).filter { (name: String) -> Bool in
            stale.contains(TableKey(catalog: index.catalog, database: index.database, table: name))
        }
        let readsWhole = names.count > Self.namedLimit && relations.count <= Self.tableLimit
        steps = readsWhole ? [.wholeDatabase] : Self.tables(Array(names.prefix(Self.tableLimit)))
    }

    private static func steps(named: [String], others: [String], relationCount: Int) -> [Step] {
        // A few new tables are not worth reading the whole database again.
        if named.count + others.count <= namedLimit { return tables(named + others) }
        guard relationCount <= tableLimit else { return tables(Array(named.prefix(tableLimit))) }
        return tables(Array(named.prefix(namedLimit))) + [.wholeDatabase]
    }

    /// `names` in steps of `batchSize`.
    public static func tables(_ names: [String]) -> [Step] {
        stride(from: 0, to: names.count, by: batchSize).map { (start: Int) -> Step in
            .tables(Array(names[start..<min(start + batchSize, names.count)]))
        }
    }

    /// What has columns a query can name. External tables may ask a remote system, so only the editor's text loads them.
    public static func isRelation(_ kind: ObjectKind) -> Bool {
        switch kind {
        case .table, .view, .asyncMaterializedView: true
        case .syncMaterializedView, .externalTable, .systemView: false
        }
    }
}
