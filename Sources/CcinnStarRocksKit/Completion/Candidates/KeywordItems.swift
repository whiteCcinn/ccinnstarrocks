import Foundation

/// How completed keywords go in.
enum KeywordItems {
    /// Where a keyword stands, as far as what follows it depends on that.
    enum Place: Sendable {
        case statementStart
        /// A value may stand here (`DEFAULT`).
        case operand
        case other
    }

    /// Phrases that end with these lead straight to a name: its list shows at once.
    private static let continuingWords: Set<String> = words("""
    AND BY CATALOG COLUMN DESCRIBE EXPLAIN FROM HAVING INTO JOIN ON OR OVERWRITE QUALIFY SELECT SET TABLE UPDATE USE USING VIEW WHERE
    """)
    /// … unless they are these, after which nothing has to come.
    private static let closedPhrases: Set<String> = phrases("""
    CURRENT ROW|UNBOUNDED PRECEDING|UNBOUNDED FOLLOWING|PRECEDING|FOLLOWING|START TRANSACTION|COMMIT|ROLLBACK|BEGIN|WORK|FORCE|\
    AUTO_INCREMENT|FIRST|LAST|NULLS FIRST|NULLS LAST|IGNORE NULLS|BY NAME|DATABASES|SCHEMAS|CATALOGS|PROCESSLIST|FULL PROCESSLIST|\
    WARNINGS|ENGINES|PLUGINS|PRIVILEGES|GRANTS|ROLES|USERS|FRONTENDS|BACKENDS|COMPUTE NODES|BROKER|RESOURCES|RESOURCE GROUPS|\
    RESOURCE GROUPS ALL|REPOSITORIES|RUNNING QUERIES|OFF|DEFAULT CURRENT_TIMESTAMP|WITH GRANT OPTION|GRANT OPTION|\
    DISTRIBUTED BY RANDOM|REFRESH MANUAL|REFRESH ASYNC|WITH SYNC MODE|WITH ASYNC MODE|SYNC MODE|ASYNC MODE|MODE|ACTIVE|INACTIVE|\
    SECURITY INVOKER|SECURITY NONE|USING BITMAP|SYNC|CSV|PARQUET
    """)
    /// Phrases that end with these are complete: a comma, a parenthesis or nothing may follow.
    private static let closingWords: Set<String> = words("""
    ASC DESC CURRENT_DATE CURRENT_TIME CURRENT_TIMESTAMP CURRENT_USER END FALSE LOCALTIME LOCALTIMESTAMP MAXVALUE NULL TRUE
    """)

    static func item(_ phrase: String, relevance: Int, place: Place) -> CompletionItem {
        let last = phrase.split(separator: " ").last.map(String.init) ?? phrase
        // Leading a statement DESC is DESCRIBE; after a sort key it ends it.
        let describes: Bool = place == .statementStart && phrase == "DESC"
        let isClosing: Bool = closedPhrases.contains(phrase) || closingWords.contains(last) || (place == .operand && phrase == "DEFAULT")
        let isClosed: Bool = isClosing && !describes
        return CompletionItem(kind: .keyword, label: phrase, insertText: phrase, detail: nil, relevance: relevance,
                              continues: !isClosed && (describes || continuingWords.contains(last)), trailingSpace: !isClosed)
    }

    private static func words(_ text: String) -> Set<String> { Set(text.split(whereSeparator: \.isWhitespace).map(String.init)) }

    private static func phrases(_ text: String) -> Set<String> {
        Set(text.split(separator: "|").map { (phrase: Substring) -> String in phrase.trimmingCharacters(in: .whitespacesAndNewlines) })
    }
}

/// The built-in functions, prepared once.
enum FunctionItems {
    static let aggregates = segment { $0.category == .aggregate }
    static let windows = segment { $0.category == .window }
    /// CURRENT_DATE and the like are keywords, which need no parentheses.
    static let others = segment { (function: SQLFunction) -> Bool in
        guard !keywords.contains(function.name.uppercased()) else { return false }
        return function.category != .aggregate && function.category != .window && function.category != .tableFunction
    }
    private static let keywords: Set<String> = Set(CompletionKeywords.valueStarters)
    /// The others are sketches and internals: `dt` means DATE_TRUNC, not DS_THETA_COUNT_DISTINCT.
    private static let commonAggregates: Set<String> = Set("""
    ANY_VALUE APPROX_COUNT_DISTINCT ARRAY_AGG AVG COUNT COUNT_IF GROUP_CONCAT MAX MAX_BY MIN MIN_BY PERCENTILE_APPROX STDDEV SUM VARIANCE
    """.split(whereSeparator: \.isWhitespace).map(String.init))
    /// They stand where a table does.
    static let tables = segment { $0.category == .tableFunction }

    /// Upper-cased, like keywords; `CompletionLetterCase` decides how they go in.
    private static func segment(_ isIncluded: (SQLFunction) -> Bool) -> CompletionSegment {
        CompletionSegment(named: SQLFunctions.all.filter(isIncluded).map { (function: SQLFunction) -> CompletionItem in
            let name = function.name.uppercased()
            let isRare = function.category == .aggregate && !commonAggregates.contains(name)
            return call(of: CompletionItem(kind: .function, label: name, insertText: name, detail: function.signature,
                                           documentation: function.summary, relevance: isRare ? -30 : 0),
                        takesArguments: !function.takesNoArguments)
        })
    }

    /// The name with its parentheses, the caret between them if something goes there.
    static func call(of item: CompletionItem, takesArguments: Bool) -> CompletionItem {
        item.with(insertText: item.insertText + "()", caretOffset: takesArguments ? item.insertText.utf16.count + 1 : nil)
    }

    /// Without the parentheses: the name's own follow.
    static func name(of item: CompletionItem) -> CompletionItem {
        CompletionItem(kind: item.kind, label: item.label,
                       insertText: item.insertText.hasSuffix("()") ? String(item.insertText.dropLast(2)) : item.insertText,
                       detail: item.detail, documentation: item.documentation, relevance: item.relevance)
    }
}
