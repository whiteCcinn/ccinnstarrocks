import Foundation

/// CREATE, ALTER, DROP and the definitions inside them.
extension SyntaxReader {
    // MARK: CREATE

    mutating func readCreate(_ block: Int) {
        blocks[block].verb = .ddl
        next()
        offer(.keywords, CompletionKeywords.createObjects.texts)
        guard let object = acceptPhrase(CompletionKeywords.createObjects) else { return }
        switch CompletionKeywords.kind(of: object) {
        case "TABLE": readCreateTable(block)
        case "VIEW": readViewDefinition(block)
        case "MATERIALIZED VIEW": readMaterializedView(block)
        case "INDEX": readCreateIndex(block)
        case "DATABASE", "SCHEMA":
            readNewName(in: .catalog)
            readOptions(CompletionKeywords.functionOptions)
        case "CATALOG":
            readNewName(in: nil)
            readOptions(CompletionKeywords.objectOptions)
        case "ROUTINE LOAD": readRoutineLoad(block)
        case "PIPE": readPipe()
        case "FUNCTION": readFunction()
        case "RESOURCE GROUP":
            readNewName(in: nil)
            readOptions(CompletionKeywords.resourceGroupOptions)
        case "USER", "ROLE":
            readNewName(in: nil)
            readOptions(CompletionKeywords.accountOptions)
        default:
            readNewName(in: nil)
            readOptions(CompletionKeywords.objectOptions)
        }
    }

    /// Where a new name can be qualified.
    private enum Container { case catalog, database }

    /// A name that does not exist yet: only what qualifies it can be suggested.
    private mutating func readNewName(in container: Container?) {
        switch container {
        case .database: offer(.database, isNewName: true)
        case .catalog: offer(.catalog, isNewName: true)
        case nil: offer(.nothing)
        }
        if isName || source.isString(at: index) { _ = readNewPath() }
    }

    mutating func readNewPath() -> [String] {
        var path = [source.name(at: index)]
        next()
        while accept(".") {
            offer(.member(path: path, of: .database), isNewName: true)
            guard source.isMember(at: index) else { break }
            path.append(source.name(at: index))
            next()
        }
        return path
    }

    // MARK: CREATE TABLE

    private mutating func readCreateTable(_ block: Int) {
        offer(.database, isNewName: true)
        guard isName else { return }
        let table = readNewPath()
        offer(.keywords, ["LIKE"] + CompletionKeywords.firstOptions(of: .table).filter { $0 != "ROLLUP" })
        if accept("LIKE") {
            readTable(block, role: .target)
            offer(.nothing)
            return
        }
        var definesTypes = false
        if word == "(", !opensQuery(at: index) {
            readParentheses { (reader: inout SyntaxReader) -> Void in
                repeat { definesTypes = reader.readTableElement(block, table: table) || definesTypes } while reader.accept(",")
            }
        }
        // A table made from a query has neither types nor rollups.
        readTableOptions(block, table: table, of: .table, except: definesTypes ? "AS" : "ROLLUP")
    }

    /// A column or index of a CREATE TABLE, up to the comma or parenthesis after it; whether a type is given.
    private mutating func readTableElement(_ block: Int, table: [String]) -> Bool {
        offer(.keywords, ["INDEX"])
        var hasType = false
        if word == "INDEX" {
            next()
            readIndexDefinition(table)
        } else if let name = acceptName() {
            blocks[block].definedColumns.append(name)
            // `CREATE TABLE t (a, b) AS SELECT …`
            hasType = word != "," && word != ")"
            if hasType { readColumnDefinition(block, table: table, places: []) }
        }
        skipElement()
        return hasType
    }

    /// Up to the comma or the parenthesis that ends an element.
    private mutating func skipElement() {
        while !atEnd, word != ",", word != ")", word != ";" { skipAnything() }
    }

    /// `name (a, b) USING BITMAP COMMENT '…'`.
    private mutating func readIndexDefinition(_ table: [String]) {
        offer(.keywords)
        if isName { next() }
        offer(.nothing)
        readColumnList(table)
        readIndexOptions()
    }

    private mutating func readIndexOptions() {
        let options = CompletionKeywords.indexOptions
        var followers = options.phrases.texts
        offer(.keywords, followers)
        while !atEnd, word != ",", word != ")", word != ";" {
            let position = index
            if let option = acceptPhrase(options.phrases) {
                followers = options.after(option)
                if option == "COMMENT" { offer(.nothing) }
                if option == "COMMENT", source.isString(at: index) { next() }
            }
            if index == position { skipAnything() }
            offer(.keywords, followers)
        }
    }

    /// `(a, b)`: columns of `table`.
    private mutating func readColumnList(_ table: [String]) {
        _ = readNames { (names: [String]) -> CompletionPosition.Slot in .column(.ddl(table: table), listed: names) }
    }

    /// The type and the attributes of a column whose name has been read. `places` may end it: FIRST, AFTER.
    private mutating func readColumnDefinition(_ block: Int, table: [String], places: [String]) {
        readDataType(CompletionKeywords.dataTypes)
        let attributes = CompletionKeywords.columnAttributes
        var followers = CompletionKeywords.commonAttributes
        followers += attributes.phrases.texts.filter { !followers.contains($0) } + places
        offer(.keywords, followers)
        while !atEnd, word != ",", word != ")", word != ";" {
            let position = index
            if word == "AFTER" || word == "FIRST", !places.isEmpty {
                if accept("AFTER") {
                    offer(.column(.ddl(table: table), listed: []))
                    if isName { _ = readPath(of: .column) }
                } else {
                    next()
                }
                followers = []
            } else if let attribute = acceptPhrase(attributes.phrases) {
                readValue(of: attribute, block)
                followers = attributes.after(attribute) + places
            }
            if index == position { skipAnything() }
            offer(.keywords, followers)
        }
    }

    private mutating func readValue(of attribute: String, _ block: Int) {
        switch attribute {
        case "DEFAULT":
            offer(.keywords, CompletionKeywords.columnDefaults)
            if word == "(" { readExpressionParentheses(block) } else { next() }
            skipParentheses()
        case "COMMENT":
            offer(.nothing)
            next()
        case "AS":
            offer(.nothing)
            readExpressionParentheses(block)
        default:
            break
        }
    }

    /// `(expression)`, of columns the statement defines.
    private mutating func readExpressionParentheses(_ block: Int) {
        readParentheses { (reader: inout SyntaxReader) -> Void in
            reader.readQueryOrList(ExpressionContext(clause: .other, block: block))
        }
    }

    // MARK: Options of tables and materialized views

    /// Keys, partitions, distribution, properties, and the query that may end the statement.
    private mutating func readTableOptions(_ block: Int, table: [String], of properties: CompletionPosition.Properties,
                                           except excluded: String? = nil) {
        let options = properties == .table ? CompletionKeywords.tableOptions : CompletionKeywords.materializedViewOptions
        var read: Set<String> = []
        var followers = CompletionKeywords.firstOptions(of: properties).filter { $0 != excluded }
        offer(.keywords, followers)
        while !atEnd, word != ";" {
            if word == "AS" || startsQueryTerm {
                if accept("AS") { offer(.keywords, CompletionKeywords.queryStarters) }
                if word == "WITH" || startsQueryTerm { readDefiningQuery(block, definesColumns: properties == .materializedView) }
                return
            }
            let position = index
            if let option = acceptPhrase(options) {
                read.insert(option)
                followers = CompletionKeywords.options(after: option, read: read, of: properties).filter { $0 != excluded }
                if option == "PROPERTIES" {
                    offer(.nothing)
                    readPropertyParentheses(properties)
                } else {
                    readTableOption(option, block, table: table, followers: followers)
                }
            }
            if index == position { skipAnything() }
            offer(.keywords, followers)
        }
    }

    private mutating func readTableOption(_ option: String, _ block: Int, table: [String], followers: [String]) {
        switch option {
        case "ENGINE =":
            offer(.keywords, CompletionKeywords.engines)
            if isName { next() }
        case "DUPLICATE KEY", "PRIMARY KEY", "AGGREGATE KEY", "UNIQUE KEY", "DISTRIBUTED BY HASH", "ORDER BY":
            offer(.nothing)
            readColumnList(table)
        case "COMMENT":
            offer(.nothing)
            if source.isString(at: index) { next() }
        case "BUCKETS":
            offer(.nothing)
            if source.kind(at: index) == .number { next() }
        case "PARTITION BY":
            readPartitioning(block, table: table, followers: followers)
        case "PARTITION BY RANGE", "PARTITION BY LIST":
            offer(.nothing)
            readColumnList(table)
            offer(.nothing)
            if word == "(" { readPartitionDefinitions(option.hasSuffix("LIST") ? CompletionKeywords.listValues : CompletionKeywords.rangeValues) }
        case "REFRESH ASYNC START":
            offer(.nothing)
            skipParentheses()
        case "REFRESH ASYNC EVERY", "EVERY":
            readInterval()
        case "ROLLUP":
            offer(.nothing)
            readParentheses { (reader: inout SyntaxReader) -> Void in
                repeat {
                    reader.offer(.nothing)
                    if reader.isName { reader.next() }
                    reader.readColumnList(table)
                    reader.skipElement()
                } while reader.accept(",")
            }
        default:
            break
        }
    }

    /// `PARTITION BY date_trunc('day', dt)`, `PARTITION BY (a, b)`, `PARTITION BY a, b`.
    private mutating func readPartitioning(_ block: Int, table: [String], followers: [String]) {
        offer(.column(.ddl(table: table), listed: []), CompletionKeywords.partitionings)
        var context = ExpressionContext(clause: .other, block: block)
        context.startsItem = false
        if word == "(" {
            readColumnList(table)
        } else {
            repeat {
                guard isName else { break }
                if word(after: 1) == "(" {
                    var state = ExpressionState(context)
                    readCall(source.name(at: index), &state, context)
                } else {
                    next()
                }
                offer(.keywords, followers)
            } while accept(",")
        }
        offer(.keywords, followers)
        if word == "(" { readPartitionDefinitions(CompletionKeywords.rangeValues) }
    }

    /// `(PARTITION p1 VALUES LESS THAN ("…"), START ("…") END ("…") EVERY (INTERVAL 1 DAY))`.
    private mutating func readPartitionDefinitions(_ values: KeywordPhrases) {
        readParentheses { (reader: inout SyntaxReader) -> Void in
            repeat {
                reader.offer(.keywords, CompletionKeywords.partitionDefinitions)
                if reader.accept("PARTITION") {
                    reader.offer(.keywords, ["IF NOT EXISTS"])
                    _ = reader.acceptPhrase(CompletionKeywords.ifNotExists)
                    if reader.isName { reader.next() }
                    reader.offer(.keywords, values.texts)
                    _ = reader.acceptPhrase(values)
                    reader.offer(.nothing)
                } else if reader.accept("START") {
                    reader.offer(.nothing)
                    reader.skipParentheses()
                    reader.offer(.keywords, ["END"])
                    reader.accept("END")
                    reader.offer(.nothing)
                    reader.skipParentheses()
                    reader.offer(.keywords, ["EVERY"])
                    if reader.accept("EVERY") { reader.readInterval() }
                }
                reader.skipElement()
                reader.offer(.nothing)
            } while reader.accept(",")
        }
    }

    /// The query of CREATE TABLE … AS or of a view, which sees nothing of the definition. A materialized view's own
    /// clauses name its output columns.
    private mutating func readDefiningQuery(_ block: Int, definesColumns: Bool = false) {
        let query = openBlock(.select, nesting: .derivedTable, parent: block)
        readQuery(query)
        closeBlock(query)
        guard definesColumns, blocks[block].definedColumns.isEmpty else { return }
        blocks[block].definedColumns = blocks[query].outputs.compactMap(\.name)
    }

    // MARK: Indexes, views

    private mutating func readCreateIndex(_ block: Int) {
        offer(.nothing)
        if word != "ON", isName { next() }
        offer(.keywords, ["ON"])
        guard accept("ON"), let table = readTable(block, role: .target) else { return }
        offer(.nothing)
        readColumnList(table)
        readIndexOptions()
    }

    private mutating func readViewDefinition(_ block: Int) {
        readNewName(in: .database)
        readViewBody(block, options: CompletionKeywords.viewOptions)
    }

    /// `[(a, b)] [COMMENT '…'] [SECURITY …] AS query`.
    private mutating func readViewBody(_ block: Int, options: KeywordStages) {
        // AS is the likeliest.
        var followers = ["AS"] + options.phrases.texts.filter { $0 != "AS" }
        offer(.keywords, followers)
        if word == "(" { _ = readNames { _ in .nothing } }
        while !atEnd, word != ";", word != "AS" {
            offer(.keywords, followers)
            let position = index
            if let option = acceptPhrase(options.phrases) {
                followers = options.after(option)
                if option == "COMMENT" { offer(.nothing) }
                if option == "COMMENT", source.isString(at: index) { next() }
            }
            if index == position { skipAnything() }
        }
        offer(.keywords, followers)
        guard accept("AS") else { return }
        offer(.keywords, CompletionKeywords.queryStarters)
        guard word == "WITH" || startsQueryTerm else { return }
        readDefiningQuery(block)
    }

    private mutating func readMaterializedView(_ block: Int) {
        offer(.database, isNewName: true)
        guard isName else { return }
        let name = readNewPath()
        if word == "(", !opensQuery(at: index) {
            blocks[block].definedColumns = readNames { _ in .nothing }
        }
        readTableOptions(block, table: name, of: .materializedView)
    }

    // MARK: Jobs and functions

    /// `CREATE ROUTINE LOAD [db.]job ON t COLUMNS (a, b = c), WHERE …, … PROPERTIES (…) FROM KAFKA (…)`.
    private mutating func readRoutineLoad(_ block: Int) {
        readNewName(in: .database)
        offer(.keywords, ["ON"])
        guard accept("ON"), let table = readTable(block, role: .target) else { return }
        readRoutineLoadProperties(block, table: table)
        readOptions(CompletionKeywords.routineLoadOptions)
    }

    /// `COLUMNS (a, b = c), WHERE …`, separated by commas.
    private mutating func readRoutineLoadProperties(_ block: Int, table: [String]) {
        let properties = CompletionKeywords.routineLoadProperties
        let options = CompletionKeywords.routineLoadOptions.phrases
        offer(.keywords, properties.texts + options.texts)
        repeat {
            offer(.keywords, properties.texts)
            switch acceptPhrase(properties) {
            case "COLUMNS":
                offer(.nothing)
                readColumnList(table)
            case "WHERE":
                var context = ExpressionContext(clause: .where, block: block)
                context.followers = options.texts
                readExpression(context)
            case nil:
                break
            default:
                offer(.nothing)
                if source.isString(at: index) { next() }
                skipParentheses()
            }
            offer(.keywords, options.texts)
        } while accept(",")
    }

    /// `CREATE PIPE p PROPERTIES (…) AS INSERT …`.
    private mutating func readPipe() {
        readNewName(in: .database)
        var followers = ["AS", "PROPERTIES"]
        while !atEnd, word != ";", word != "AS" {
            offer(.keywords, followers)
            if word == "PROPERTIES" { followers = ["AS"] }
            if word == "PROPERTIES" { readProperties(nil) } else { skipAnything() }
        }
        offer(.keywords, followers)
        if accept("AS") { offer(.keywords, ["INSERT INTO"]) }
    }

    private mutating func readFunction() {
        readNewName(in: .database)
        offer(.nothing)
        readParentheses { (reader: inout SyntaxReader) -> Void in
            repeat { reader.readDataType(CompletionKeywords.dataTypes) } while reader.accept(",")
        }
        offer(.keywords, ["RETURNS"])
        if accept("RETURNS") { readDataType(CompletionKeywords.dataTypes) }
        readOptions(CompletionKeywords.functionOptions)
    }

    // MARK: ALTER

    mutating func readAlter(_ block: Int) {
        blocks[block].verb = .ddl
        next()
        offer(.keywords, CompletionKeywords.alterObjects.texts)
        guard let object = acceptPhrase(CompletionKeywords.alterObjects) else { return }
        switch object {
        case "TABLE":
            guard let table = readTable(block, role: .target) else { return }
            readAlterTable(block, table: table)
        case "VIEW":
            guard readTable(block, role: .view) != nil else { return }
            readViewBody(block, options: CompletionKeywords.alterViewActions)
        case "MATERIALIZED VIEW":
            guard readTable(block, role: .materializedView) != nil else { return }
            readAlterMaterializedView(block)
        case "DATABASE", "SCHEMA":
            offer(.database)
            if isName { _ = readPath(of: .database) }
            readOptions(CompletionKeywords.alterDatabaseActions)
        case "CATALOG":
            offer(.catalog)
            if isName { next() }
            offer(.keywords, ["SET"])
            skipStatement()
        case "ROUTINE LOAD FOR", "LOAD FOR":
            offer(.database, isNewName: true)
            if isName { _ = readNewPath() }
            readOptions(CompletionKeywords.routineLoadOptions)
        case "SYSTEM":
            offer(.keywords, CompletionKeywords.systemActions.texts)
            _ = acceptPhrase(CompletionKeywords.systemActions)
            offer(.nothing)
            skipStatement()
        default:
            offer(.nothing)
            if isName { _ = readNewPath() }
            offer(.keywords, ["SET"])
            skipStatement()
        }
        offer(.nothing)
    }

    private mutating func readAlterMaterializedView(_ block: Int) {
        offer(.keywords, CompletionKeywords.alterMaterializedViewActions.texts)
        guard let action = acceptPhrase(CompletionKeywords.alterMaterializedViewActions) else { return }
        switch action {
        case "SWAP WITH": readTable(block, role: .materializedView)
        case "REFRESH ASYNC": offer(.keywords, ["START", "EVERY"])
        case "SET":
            offer(.nothing)
            readPropertyParentheses(.materializedView)
        default: offer(.nothing)
        }
        skipStatement()
    }

    private mutating func readAlterTable(_ block: Int, table: [String]) {
        var actions = CompletionKeywords.alterTableActions
        repeat {
            offer(.keywords, actions.texts)
            let position = index
            if let action = acceptPhrase(actions) { readAlterAction(action, block, table: table) }
            actions = CompletionKeywords.furtherAlterTableActions
            if index == position { next() }
            skipElement()
        } while accept(",")
    }

    private mutating func readAlterAction(_ action: String, _ block: Int, table: [String]) {
        switch action {
        case "ADD COLUMN":
            offer(.nothing)
            if word == "(" {
                readParentheses { (reader: inout SyntaxReader) -> Void in
                    repeat { _ = reader.readTableElement(block, table: table) } while reader.accept(",")
                }
            } else if isName {
                next()
                readColumnDefinition(block, table: table, places: CompletionKeywords.columnPlaces)
            }
        case "DROP COLUMN":
            offer(.column(.ddl(table: table), listed: []))
            if isName { _ = readPath(of: .column) }
        case "MODIFY COLUMN":
            offer(.column(.ddl(table: table), listed: []))
            guard isName else { return }
            _ = readPath(of: .column)
            readColumnDefinition(block, table: table, places: CompletionKeywords.columnPlaces)
        case "RENAME COLUMN":
            offer(.column(.ddl(table: table), listed: []))
            guard isName else { return }
            next()
            offer(.keywords, ["TO"])
            accept("TO")
            offer(.nothing)
        case "ADD INDEX":
            readIndexDefinition(table)
        case "ADD PARTITION", "ADD TEMPORARY PARTITION":
            offer(.keywords, ["IF NOT EXISTS"])
            _ = acceptPhrase(CompletionKeywords.ifNotExists)
            if isName { next() }
            offer(.keywords, CompletionKeywords.partitionValues.texts)
            _ = acceptPhrase(CompletionKeywords.partitionValues)
            offer(.nothing)
        case "ORDER BY", "DISTRIBUTED BY HASH":
            offer(.nothing)
            readColumnList(table)
            if action.hasPrefix("DISTRIBUTED") { offer(.keywords, ["BUCKETS"]) }
        case "SWAP WITH":
            readTable(block, role: .target)
        case "SET":
            offer(.nothing)
            readPropertyParentheses(.table)
        case "ADD ROLLUP":
            offer(.nothing)
            if isName { next() }
            offer(.nothing)
            readColumnList(table)
        default:
            offer(.nothing)
        }
        offer(.nothing)
    }

    // MARK: DROP, TRUNCATE

    mutating func readDrop(_ block: Int) {
        blocks[block].verb = .ddl
        next()
        offer(.keywords, CompletionKeywords.dropObjects.texts)
        guard let object = acceptPhrase(CompletionKeywords.dropObjects) else { return }
        switch CompletionKeywords.kind(of: object) {
        case "TABLE": readDropped(block, role: .target)
        case "VIEW": readDropped(block, role: .view)
        case "MATERIALIZED VIEW": readDropped(block, role: .materializedView)
        case "DATABASE", "SCHEMA":
            offer(.database)
            if isName { _ = readPath(of: .database) }
            offer(.keywords, ["FORCE"])
        case "CATALOG":
            offer(.catalog)
        case "INDEX":
            offer(.nothing)
            if word != "ON", isName { next() }
            offer(.keywords, ["ON"])
            if accept("ON") { readTable(block, role: .target) }
        case "STATS", "MULTIPLE COLUMNS STATS":
            readTable(block, role: .target)
        default:
            offer(.nothing)
        }
        offer(.nothing)
        skipStatement()
    }

    private mutating func readDropped(_ block: Int, role: CompletionPosition.TableRole) {
        readTable(block, role: role)
        if role == .target { offer(.keywords, ["FORCE"]) }
    }

    mutating func readTruncate(_ block: Int) {
        blocks[block].verb = .ddl
        next()
        offer(.keywords, ["TABLE"])
        accept("TABLE")
        guard readTable(block, role: .target) != nil else { return }
        offer(.keywords, ["PARTITION"])
        skipStatement()
        offer(.nothing)
    }

    /// `a, b, c` of existing tables or views.
    mutating func readTableList(_ block: Int, role: CompletionPosition.TableRole) {
        repeat { readTable(block, role: role) } while accept(",")
    }
}
