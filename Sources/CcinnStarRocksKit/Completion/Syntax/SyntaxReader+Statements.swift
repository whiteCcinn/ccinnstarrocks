import Foundation

/// What a statement starts with, and the statements that are little more than keywords and names.
extension SyntaxReader {
    /// Reads one statement. What encloses others (`SUBMIT TASK … AS`, `PREPARE p FROM`) ends before them:
    /// `readStatements` reads each in turn, so statements never nest in the reader.
    mutating func readStatement(_ block: Int) {
        offer(.statementStart, CompletionKeywords.statementStarters)
        let explains: Bool = word == "EXPLAIN" || word == "DESCRIBE" || word == "DESC"
        if explains, !readExplain(block) { return }
        if word == "WITH" {
            readWith(block)
            offer(.keywords, CompletionKeywords.afterCommonTables)
        }
        switch word {
        case "SELECT", "VALUES", "(": readQuery(block)
        case "INSERT": readInsert(block)
        case "UPDATE": readUpdate(block)
        case "DELETE": readDelete(block)
        case "CREATE": readCreate(block)
        case "ALTER": readAlter(block)
        case "DROP": readDrop(block)
        case "TRUNCATE": readTruncate(block)
        case "LOAD": readLoad(block)
        case "EXPORT": readExport(block)
        default: readAdministration(block)
        }
    }

    /// Statements about the cluster, the session, its jobs and its tables.
    private mutating func readAdministration(_ block: Int) {
        switch word {
        case "SHOW": readShow(block)
        case "SET": readSet(block)
        case "USE": readUse()
        case "REFRESH": readRefresh(block)
        case "CANCEL": readCancel(block)
        case "ANALYZE": readAnalyze(block)
        case "ADMIN": readAdmin(block)
        case "RECOVER": readRecover(block)
        case "BACKUP", "RESTORE": readSnapshot(block)
        case "SUBMIT": readSubmit(block)
        case "PAUSE", "RESUME", "STOP": readJob()
        case "GRANT", "REVOKE": readGrant(block)
        case "TRACE": readTrace()
        case "PREPARE": readPrepare()
        case "KILL": readPhrases(CompletionKeywords.killTargets)
        case "BEGIN": readPhrases(CompletionKeywords.beginOptions)
        case "START": readPhrases(CompletionKeywords.startTargets)
        case "COMMIT", "ROLLBACK": readPhrases(CompletionKeywords.endOptions)
        case "EXECUTE": readPhrases(CompletionKeywords.executeTargets)
        case "DEALLOCATE": readPhrases(CompletionKeywords.deallocateTargets)
        case "ADD": readPhrases(CompletionKeywords.addTargets)
        case "CALL", "SYNC", "HELP", "SUSPEND", "INSTALL", "UNINSTALL": readPhrases(nil)
        default: break
        }
    }

    /// A verb, one of `phrases`, and whatever follows, of which nothing is known.
    private mutating func readPhrases(_ phrases: KeywordPhrases?) {
        next()
        if let phrases {
            offer(.keywords, phrases.texts)
            _ = acceptPhrase(phrases)
        }
        offer(.nothing)
        skipStatement()
        offer(.nothing)
    }

    mutating func skipStatement() {
        while !atEnd, word != ";", !startsStatement { next() }
    }

    /// Clauses in their order, each with a value or parentheses of which nothing is known, up to the statement's end.
    mutating func readOptions(_ options: KeywordStages) {
        var followers = options.phrases.texts
        offer(.keywords, followers)
        while !atEnd, word != ";", !startsStatement {
            let position = index
            if let option = acceptPhrase(options.phrases) {
                followers = options.after(option)
                offer(.nothing)
                if word == "(" {
                    skipParentheses()
                } else if source.isString(at: index) || source.kind(at: index) == .number {
                    next()
                }
            }
            if index == position { skipAnything() }
            offer(.keywords, followers)
        }
    }

    /// `PROPERTIES ("key" = "value", …)`; keys are offered where they are known.
    mutating func readProperties(_ properties: CompletionPosition.Properties?) {
        guard accept("PROPERTIES") else { return }
        offer(.nothing)
        readPropertyParentheses(properties)
    }

    /// `("key" = "value", …)`. Keys and values are strings and names: a query ends an unclosed list.
    mutating func readPropertyParentheses(_ properties: CompletionPosition.Properties?) {
        readParentheses { (reader: inout SyntaxReader) -> Void in
            repeat {
                reader.offer(properties.map { .property($0) } ?? .nothing)
                while !reader.atEnd, reader.word != ",", reader.word != ")", reader.word != ";" {
                    if reader.word == "AS" || reader.startsQueryTerm { return }
                    reader.skipAnything()
                    reader.offer(.nothing)
                }
            } while reader.accept(",")
        }
    }

    // MARK: EXPLAIN

    /// EXPLAIN or DESCRIBE with its mode, or the table DESCRIBE describes; whether a statement to explain follows.
    private mutating func readExplain(_ block: Int) -> Bool {
        let describes = word != "EXPLAIN"
        next()
        offer(describes ? .explainTarget : .keywords, CompletionKeywords.explainable)
        if CompletionKeywords.explainModes.contains(word), !describes || !source.isLast(index) {
            next()
            offer(.keywords, CompletionKeywords.explained)
            return true
        }
        if word == "WITH" || startsStatement || startsQueryTerm { return true }
        guard describes else { return true }
        if let path = readTable(block, role: .target) {
            offer(.column(.ddl(table: path), listed: []), ["ALL"])
        }
        skipStatement()
        return false
    }

    /// `TRACE TIMES OPTIMIZER SELECT …`.
    private mutating func readTrace() {
        next()
        offer(.keywords, CompletionKeywords.traceTargets.texts)
        guard acceptPhrase(CompletionKeywords.traceTargets) != nil else { return }
        offer(.keywords, CompletionKeywords.traced)
        while !atEnd, word != ";", word != "WITH", !startsStatement { next() }
        offer(.keywords, CompletionKeywords.traced)
    }

    /// `PREPARE p FROM SELECT …`.
    private mutating func readPrepare() {
        next()
        offer(.nothing)
        if isName { next() }
        offer(.keywords, ["FROM"])
        if accept("FROM") { offer(.keywords, CompletionKeywords.explained) }
    }

    // MARK: Materialized views, jobs

    private mutating func readRefresh(_ block: Int) {
        next()
        offer(.keywords, CompletionKeywords.refreshTargets.texts)
        switch acceptPhrase(CompletionKeywords.refreshTargets) {
        case "MATERIALIZED VIEW":
            guard readTable(block, role: .materializedView) != nil else { return }
            readRefreshOptions()
        case "EXTERNAL TABLE":
            readTable(block, role: .target)
            offer(.keywords, ["PARTITION"])
            skipStatement()
            offer(.nothing)
        default:
            offer(.nothing)
            skipStatement()
            offer(.nothing)
        }
    }

    /// `[PARTITION START ('a') END ('b')] [FORCE] [WITH SYNC MODE] [WITH PRIORITY 1]`.
    private mutating func readRefreshOptions() {
        let options = CompletionKeywords.refreshOptions
        var followers = options.phrases.texts.filter { $0 != "END" }
        offer(.keywords, followers)
        while !atEnd, word != ";", !startsStatement {
            let position = index
            if let option = acceptPhrase(options.phrases) {
                followers = option == "PARTITION START" ? ["END"] : options.after(option)
                if option == "PARTITION START" || option == "END" || option == "WITH PRIORITY" { offer(.nothing) }
            }
            if index == position { skipAnything() }
            offer(.keywords, followers)
        }
    }

    private mutating func readCancel(_ block: Int) {
        next()
        offer(.keywords, CompletionKeywords.cancelTargets.texts)
        guard let target = acceptPhrase(CompletionKeywords.cancelTargets) else { return }
        if target == "REFRESH MATERIALIZED VIEW" {
            readTable(block, role: .materializedView)
        } else if target.hasSuffix("FROM") {
            readTable(block, role: target.contains("MATERIALIZED") ? .materializedView : .target)
        } else if CompletionKeywords.cancelsOfDatabase.contains(target) {
            offer(.keywords, ["FROM", "WHERE"])
            if accept("FROM") {
                offer(.database)
                if isName { _ = readPath(of: .database) }
                offer(.keywords, ["WHERE"])
            }
            if word == "WHERE" { readCondition(.where, block, followers: []) }
        }
        offer(.nothing)
        skipStatement()
        offer(.nothing)
    }

    /// `PAUSE ROUTINE LOAD FOR db.job`.
    private mutating func readJob() {
        next()
        offer(.keywords, CompletionKeywords.jobTargets.texts)
        guard acceptPhrase(CompletionKeywords.jobTargets) != nil else { return }
        offer(.database, isNewName: true)
        if isName { _ = readNewPath() }
        offer(.nothing)
        skipStatement()
        offer(.nothing)
    }

    /// `SUBMIT TASK [name] [SCHEDULE [START ('…')] EVERY (INTERVAL 1 DAY)] [PROPERTIES (…)] AS statement`.
    private mutating func readSubmit(_ block: Int) {
        next()
        offer(.keywords, ["TASK"])
        accept("TASK")
        let options = CompletionKeywords.taskOptions
        var followers = ["AS"] + options.phrases.texts.filter { $0 != "AS" && $0 != "EVERY" }
        while !atEnd, word != ";" {
            offer(.keywords, followers)
            let position = index
            let option = acceptPhrase(options.phrases)
            if let option { followers = option == "SCHEDULE START" ? ["EVERY"] : options.after(option).filter { $0 != "SCHEDULE EVERY" } }
            switch option {
            case "AS":
                offer(.keywords, CompletionKeywords.taskStatements)
                return
            case "EVERY", "SCHEDULE EVERY":
                readInterval(CompletionKeywords.taskUnits)
            case "SCHEDULE START":
                offer(.nothing)
                skipParentheses()
            case "PROPERTIES":
                offer(.nothing)
                readPropertyParentheses(nil)
            default:
                if index == position { next() }
            }
        }
        offer(.keywords, followers)
    }

    /// `(INTERVAL 1 DAY)` after EVERY.
    mutating func readInterval(_ units: [String] = CompletionKeywords.intervalUnits) {
        offer(.nothing)
        readParentheses { (reader: inout SyntaxReader) -> Void in
            reader.offer(.keywords, ["INTERVAL"])
            reader.accept("INTERVAL")
            reader.offer(.nothing)
            if reader.source.kind(at: reader.index) == .number { reader.next() }
            reader.offer(.intervalUnit, units)
            if CompletionKeywords.intervalUnitWords.contains(reader.word) { reader.next() }
            reader.offer(.nothing)
        }
    }

    // MARK: Tables

    /// `ANALYZE [FULL|SAMPLE] TABLE t [(a, b)] [UPDATE HISTOGRAM ON a, b] …`; `ANALYZE PROFILE FROM '…'`.
    private mutating func readAnalyze(_ block: Int) {
        next()
        offer(.keywords, CompletionKeywords.analyzeTargets.texts)
        guard let target = acceptPhrase(CompletionKeywords.analyzeTargets), target.hasSuffix("TABLE") else {
            offer(.nothing)
            skipStatement()
            return
        }
        guard let table = readTable(block, role: .target) else { return }
        // Histograms have no FULL or SAMPLE.
        let histograms: [String] = target == "TABLE" ? CompletionKeywords.histogramOptions.texts : []
        var followers = histograms + CompletionKeywords.analyzeOptions.phrases.texts
        while true {
            offer(.keywords, followers)
            if word == "(" {
                _ = readNames { (names: [String]) -> CompletionPosition.Slot in .column(.ddl(table: table), listed: names) }
                followers = CompletionKeywords.analyzeOptions.after("ALL COLUMNS")
            } else if target == "TABLE", acceptPhrase(CompletionKeywords.histogramOptions) != nil {
                readHistogram(of: table)
                return
            } else if let option = acceptPhrase(CompletionKeywords.analyzeOptions.phrases) {
                followers = CompletionKeywords.analyzeOptions.after(option)
            } else {
                break
            }
        }
        skipStatement()
        offer(.nothing)
    }

    /// `a, b [WITH 10 BUCKETS]`.
    private mutating func readHistogram(of table: [String]) {
        var names: [String] = []
        repeat {
            offer(.column(.ddl(table: table), listed: names))
            if let name = acceptName() { names.append(name) }
        } while accept(",")
        offer(.keywords, CompletionKeywords.afterHistogram)
        guard accept("WITH") else {
            skipStatement()
            return
        }
        offer(.keywords, ["SYNC MODE", "ASYNC MODE"])
        if source.kind(at: index) == .number {
            next()
            offer(.keywords, ["BUCKETS"])
        } else if accept("SYNC") || accept("ASYNC") {
            offer(.keywords, ["MODE"])
        }
        next()
        offer(.keywords, ["PROPERTIES"])
        skipStatement()
        offer(.nothing)
    }

    private mutating func readAdmin(_ block: Int) {
        next()
        offer(.keywords, CompletionKeywords.adminCommands.texts)
        guard let command = acceptPhrase(CompletionKeywords.adminCommands) else { return }
        if command.hasSuffix("FROM") || command.hasSuffix("REPAIR TABLE") {
            readTable(block, role: .target)
            offer(.keywords, ["PARTITION"])
        } else if command == "SHOW FRONTEND CONFIG" {
            offer(.keywords, ["LIKE"])
        }
        offer(.nothing)
        skipStatement()
        offer(.nothing)
    }

    /// Dropped objects: their names are not known any more, but the table of a partition is.
    private mutating func readRecover(_ block: Int) {
        next()
        offer(.keywords, CompletionKeywords.recoverTargets.texts)
        guard acceptPhrase(CompletionKeywords.recoverTargets) == "PARTITION" else {
            offer(.database, isNewName: true)
            skipStatement()
            return
        }
        offer(.nothing)
        if isName { next() }
        offer(.keywords, ["FROM"])
        if accept("FROM") { readTable(block, role: .target) }
        offer(.nothing)
    }

    /// `BACKUP SNAPSHOT db.label TO repository ON (t PARTITION (p), …) PROPERTIES (…)`, `RESTORE SNAPSHOT … FROM …`.
    private mutating func readSnapshot(_ block: Int) {
        let introducing = word == "BACKUP" ? "TO" : "FROM"
        next()
        offer(.keywords, CompletionKeywords.snapshotTargets.texts)
        guard acceptPhrase(CompletionKeywords.snapshotTargets) != nil else { return }
        offer(.database, isNewName: true)
        if isName { _ = readNewPath() }
        offer(.keywords, [introducing])
        if accept(introducing) {
            offer(.nothing)
            if isName { next() }
        }
        offer(.keywords, ["ON", "PROPERTIES"])
        if accept("ON") {
            offer(.nothing)
            readParentheses { (reader: inout SyntaxReader) -> Void in
                repeat {
                    reader.accept("TABLE")
                    reader.readTable(block, role: .target)
                    reader.offer(.keywords, ["PARTITION", "AS"])
                    while !reader.atEnd, reader.word != ",", reader.word != ")", reader.word != ";" { reader.skipAnything() }
                } while reader.accept(",")
            }
            offer(.keywords, ["PROPERTIES"])
        }
        readProperties(nil)
        offer(.nothing)
        skipStatement()
    }

    // MARK: Privileges

    /// `GRANT SELECT, INSERT ON TABLE db.t TO USER u WITH GRANT OPTION`.
    private mutating func readGrant(_ block: Int) {
        let isGrant = word == "GRANT"
        let receiving = isGrant ? "TO" : "FROM"
        next()
        offer(.keywords, CompletionKeywords.privileges.texts)
        while !atEnd, word != "ON", word != receiving, word != ";" {
            if accept(",") {
                offer(.keywords, CompletionKeywords.privileges.texts)
            } else {
                // Roles are granted without an object.
                let isPrivilege = acceptPhrase(CompletionKeywords.privileges) != nil
                if !isPrivilege, !atEnd { skipAnything() }
                offer(.keywords, isPrivilege ? ["ON"] : [receiving])
            }
        }
        if accept("ON") {
            readGrantObject(block)
            offer(.keywords, [receiving])
        }
        next()
        offer(.keywords, ["USER", "ROLE"])
        if word == "USER" || word == "ROLE" { next() }
        offer(.nothing)
        next()
        while !atEnd, word != ";", word != "WITH" { next() }
        offer(.keywords, isGrant ? ["WITH GRANT OPTION"] : [])
        if accept("WITH") { offer(.keywords, ["GRANT OPTION"]) }
        skipStatement()
        offer(.nothing)
    }

    private mutating func readGrantObject(_ block: Int) {
        offer(.table(.target), CompletionKeywords.privilegeObjects.texts)
        guard let object = acceptPhrase(CompletionKeywords.privilegeObjects) else {
            readTableList(block, role: .target)
            return
        }
        switch object {
        case "TABLE", "VIEW", "MATERIALIZED VIEW":
            readTableList(block, role: object == "TABLE" ? .target : object == "VIEW" ? .view : .materializedView)
        case "DATABASE": readDatabases()
        case "CATALOG": readCatalogs()
        case let all where all.hasSuffix("IN DATABASE"): readDatabases()
        default:
            offer(.nothing)
            while !atEnd, word != "TO", word != "FROM", word != ";" { next() }
        }
    }

    private mutating func readDatabases() {
        repeat {
            offer(.database)
            if isName { _ = readPath(of: .database) }
        } while accept(",")
    }

    private mutating func readCatalogs() {
        repeat {
            offer(.catalog)
            if isName { next() }
        } while accept(",")
    }

    // MARK: SHOW

    private mutating func readShow(_ block: Int) {
        next()
        offer(.keywords, CompletionKeywords.showTargets.texts)
        guard let target = acceptPhrase(CompletionKeywords.showTargets) else { return }
        let words = target.split(separator: " ").map(String.init)
        if words.first == "CREATE" {
            readShowCreate(target, block)
        } else if CompletionKeywords.showsOfTable.contains(target) {
            readTable(block, role: .target)
            let takesPattern = !CompletionKeywords.showsWithoutPattern.contains(target)
            readShowFilters(block, listsObjects: target.hasSuffix("COLUMNS FROM"), takesPattern: takesPattern)
        } else if target == "DATABASES" || target == "SCHEMAS" {
            readShowCatalog(block)
        } else if CompletionKeywords.showsOfDatabase.contains(target) {
            readShowFilters(block, listsObjects: true, takesPattern: !CompletionKeywords.showsWithoutPattern.contains(target))
        } else if CompletionKeywords.showsWithFilter.contains(target) {
            readShowFilters(block, listsObjects: false, takesPattern: !CompletionKeywords.showsWithoutPattern.contains(target))
        }
        offer(.nothing)
        skipStatement()
        offer(.nothing)
    }

    private mutating func readShowCreate(_ target: String, _ block: Int) {
        switch target {
        case "CREATE TABLE": readTable(block, role: .target)
        case "CREATE VIEW": readTable(block, role: .view)
        case "CREATE MATERIALIZED VIEW": readTable(block, role: .materializedView)
        case "CREATE DATABASE", "CREATE SCHEMA":
            offer(.database)
            if isName { _ = readPath(of: .database) }
        case "CREATE CATALOG": offer(.catalog)
        default: break
        }
    }

    /// `SHOW DATABASES [FROM catalog] [LIKE …]`.
    private mutating func readShowCatalog(_ block: Int) {
        offer(.keywords, ["FROM", "LIKE", "WHERE"])
        if accept("FROM") || accept("IN") {
            offer(.catalog)
            if isName { next() }
        }
        readShowFilters(block, listsObjects: false)
    }

    /// `[FOR job] [FROM db] [LIKE 'x' | WHERE …] [ORDER BY …] [LIMIT n]`.
    private mutating func readShowFilters(_ block: Int, listsObjects: Bool, takesPattern: Bool = true) {
        let filters = CompletionKeywords.showFilters.filter { takesPattern || $0 != "LIKE" }
        offer(.keywords, (listsObjects ? ["FROM"] : []) + filters)
        if accept("FOR") {
            offer(.nothing)
            if isName { _ = readNewPath() }
            offer(.keywords, ["FROM"] + filters)
        }
        if listsObjects, accept("FROM") || accept("IN") {
            offer(.database)
            if isName { _ = readPath(of: .database) }
            offer(.keywords, filters)
        }
        if accept("LIKE") {
            offer(.nothing)
            next()
        } else if word == "WHERE" {
            readCondition(.where, block, followers: ["ORDER BY", "LIMIT"])
        }
        if word == "ORDER" { readOrderBy(block, followers: ["LIMIT"]) }
        if word == "LIMIT" { readLimit(followers: ["OFFSET"]) }
        offer(.nothing)
        skipStatement()
    }

    // MARK: SET, USE

    /// `USE [catalog.]database`.
    private mutating func readUse() {
        next()
        offer(.database)
        if isName { _ = readPath(of: .database) }
        offer(.nothing)
    }

    private mutating func readSet(_ block: Int) {
        next()
        offer(.keywords, CompletionKeywords.setScopes.texts)
        switch acceptPhrase(CompletionKeywords.setScopes) {
        case "CATALOG":
            offer(.catalog)
            if isName { next() }
            offer(.nothing)
        case "PASSWORD":
            offer(.keywords, ["FOR"])
            skipStatement()
            offer(.nothing)
        case let role? where role.hasSuffix("ROLE"):
            offer(.keywords, role == "ROLE" ? CompletionKeywords.roleChoices : CompletionKeywords.defaultRoleChoices)
            skipStatement()
            offer(.nothing)
        case "NAMES", "PROPERTY", "PROPERTY FOR", "WAREHOUSE":
            offer(.nothing)
            skipStatement()
            offer(.nothing)
        case let scope:
            readVariables(block, hasScope: scope != nil)
            skipStatement()
            offer(.nothing)
        }
    }

    /// `a = 1, @@session.b = 2`.
    private mutating func readVariables(_ block: Int, hasScope: Bool) {
        var hasScope = hasScope
        var context = ExpressionContext(clause: .other, block: block)
        context.startsItem = false
        context.openers = CompletionKeywords.settingValues
        repeat {
            if !hasScope {
                offer(.keywords, CompletionKeywords.variableScopes.texts)
                _ = acceptPhrase(CompletionKeywords.variableScopes)
            }
            hasScope = false
            offer(.nothing)
            if isName { _ = readPath(of: .column) } else if source.kind(at: index) == .variable { next() }
            offer(.nothing)
            guard accept("=") || accept(":=") else { return }
            readExpression(context)
            if CompletionKeywords.settingWords.contains(word) { next() }
        } while accept(",")
    }
}
