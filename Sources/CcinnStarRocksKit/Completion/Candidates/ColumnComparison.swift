import Foundation
import StarRocksKit

/// A column on the other side of a comparison: which columns fit it.
struct ColumnComparison {
    let source: Int
    let column: ScopeColumn
    /// Columns the schema relates to it.
    private let related: Set<ScopeColumn.Origin>
    private let family: ColumnTypeFamily?

    init(source: Int, column: ScopeColumn, schema: SchemaSnapshot) {
        self.source = source
        self.column = column
        family = column.info.map { ColumnTypeFamily($0.columnType) }
        var related = Set<ScopeColumn.Origin>()
        if let origin = column.origin {
            for relationship in schema.relationshipsByTable[origin.table] ?? [] {
                let pairs = zip(relationship.fromColumns, relationship.toColumns).map { ($0.lowercased(), $1.lowercased()) }
                for (from, to) in pairs {
                    if relationship.from == origin.table, from == origin.column {
                        related.insert(ScopeColumn.Origin(table: relationship.to, column: to))
                    }
                    if relationship.to == origin.table, to == origin.column {
                        related.insert(ScopeColumn.Origin(table: relationship.from, column: from))
                    }
                }
            }
        }
        self.related = related
    }

    /// How well `candidate` of source `index` fits; `nil` when nothing speaks for it.
    func relevance(of candidate: ScopeColumn, ofSource index: Int) -> Int? {
        let isItself = index == source && candidate.key == column.key
        if isItself { return nil }
        if let origin = candidate.origin, related.contains(origin) { return CompletionRelevance.relatedColumn }
        if index != source, candidate.key == column.key { return CompletionRelevance.sameNameColumn }
        guard let family, family != .unknown, let info = candidate.info, ColumnTypeFamily(info.columnType) == family else { return nil }
        return CompletionRelevance.sameTypeColumn
    }
}
