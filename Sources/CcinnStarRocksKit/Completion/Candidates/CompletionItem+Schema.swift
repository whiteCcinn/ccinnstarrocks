import Foundation
import StarRocksKit

extension CompletionItem {
    /// A table, view or materialized view, by its plain name.
    init(object: SchemaSnapshot.ObjectEntry) {
        let kind: Kind = switch object.kind {
        case .table: .table
        case .view, .systemView: .view
        case .asyncMaterializedView, .syncMaterializedView: .materializedView
        case .externalTable: .externalTable
        }
        self.init(kind: kind, label: object.name, insertText: CompletionEngine.quoteIfNeeded(object.name), detail: object.kind.displayName,
                  documentation: object.comment.flatMap { $0.isEmpty ? nil : $0 })
    }

    /// A column by its plain name; `source` is the table or alias that has it.
    init(column name: String, info: ColumnInfo?, source: String?, insertText: String? = nil, relevance: Int = 0) {
        let detail = [info?.columnType, source].compactMap { $0 }.joined(separator: " · ")
        self.init(kind: .column, label: name, insertText: insertText ?? CompletionEngine.quoteIfNeeded(name),
                  detail: detail.isEmpty ? nil : detail, documentation: info.flatMap(Self.documentation), relevance: relevance)
    }

    /// What a column is: part of the key or how it is aggregated, whether it may be NULL, and its comment.
    private static func documentation(of column: ColumnInfo) -> String? {
        var parts: [String] = []
        if column.isKey { parts.append("Key") }
        if let aggregation = column.aggregation, !aggregation.isEmpty { parts.append(aggregation) }
        if !column.isNullable { parts.append("NOT NULL") }
        if let comment = column.comment, !comment.isEmpty { parts.append(comment) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The same suggestion with another text, as a position needs it.
    func with(label: String? = nil, insertText: String? = nil, detail: String? = nil, caretOffset: Int? = nil,
              continues: Bool? = nil, trailingSpace: Bool? = nil) -> CompletionItem {
        var item = CompletionItem(kind: kind, label: label ?? self.label, insertText: insertText ?? self.insertText,
                                  detail: detail ?? self.detail, documentation: documentation, relevance: relevance,
                                  caretOffset: caretOffset ?? self.caretOffset, continues: continues ?? self.continues,
                                  trailingSpace: trailingSpace ?? self.trailingSpace)
        item.matchedRanges = matchedRanges
        return item
    }
}
