import Foundation

/// INSERT, UPDATE, DELETE, and the statements that load or unload data.
extension SyntaxReader {
    // MARK: INSERT

    /// `INSERT INTO|OVERWRITE t [PARTITION (p)] [WITH LABEL l] [(a, b) | BY NAME] [PROPERTIES (…)] VALUES … | query`.
    mutating func readInsert(_ block: Int) {
        blocks[block].verb = .insert
        next()
        offer(.keywords, CompletionKeywords.insertPrefixes)
        if !accept("INTO") { accept("OVERWRITE") }
        if word == "FILES" || word == "BLACKHOLE", word(after: 1) == "(" {
            next()
            skipParentheses()
        } else {
            readTable(block, role: .target)
        }
        readInsertOptions(block)
        switch word {
        case "VALUES":
            readInsertValues(block)
            offer(.nothing)
        default:
            guard word == "WITH" || startsQueryTerm else { return }
            // The query does not see the table written to.
            let query = openBlock(.select, nesting: .derivedTable, parent: block)
            readQuery(query)
            closeBlock(query)
        }
    }

    private mutating func readInsertOptions(_ block: Int) {
        let options = CompletionKeywords.insertOptions
        var remaining = options.phrases.texts
        while true {
            offer(.keywords, CompletionKeywords.insertSources + remaining)
            switch word {
            case "PARTITION", "TEMPORARY":
                if accept("TEMPORARY") { offer(.keywords, ["PARTITION"]) }
                next()
                offer(.nothing)
                skipParentheses()
                remaining = options.after("PARTITION")
            case "WITH" where word(after: 1) == "LABEL" || source.isLast(index):
                next()
                // `WITH` also starts the query.
                offer(.keywords, ["LABEL"])
                guard accept("LABEL") else { return }
                offer(.nothing)
                next()
                remaining = remaining.filter { $0 == "BY NAME" || $0 == "PROPERTIES" }
            case "BY":
                next()
                offer(.keywords, ["NAME"])
                accept("NAME")
                remaining = remaining.filter { $0 == "WITH LABEL" || $0 == "PROPERTIES" }
            case "PROPERTIES":
                readProperties(nil)
                remaining = []
            case "(" where !opensQuery(at: index):
                blocks[block].insertColumns = readNames(openers: ["SELECT", "WITH"]) { (names: [String]) -> CompletionPosition.Slot in
                    .column(.insertColumn, listed: names)
                }
                remaining = remaining.filter { $0 == "WITH LABEL" || $0 == "PROPERTIES" }
            default:
                return
            }
        }
    }

    /// `VALUES (…), (…)`: each value is compared, in effect, with the column listed at its place.
    private mutating func readInsertValues(_ block: Int) {
        next()
        let columns = blocks[block].insertColumns ?? []
        repeat {
            offer(.nothing)
            readParentheses { (reader: inout SyntaxReader) -> Void in
                var position = 0
                while true {
                    var context = ExpressionContext(clause: .values, block: block)
                    context.startsItem = false
                    if columns.indices.contains(position) {
                        context.comparedWith = [columns[position]]
                        context.isEquality = true
                    }
                    reader.readExpression(context)
                    if reader.accept(",") {
                        position += 1
                    } else if reader.atEnd || reader.word == ")" || reader.endsParentheses {
                        return
                    } else {
                        reader.skipAnything()
                    }
                }
            }
        } while accept(",")
    }

    // MARK: UPDATE

    /// `UPDATE t SET a = 1, … [FROM …] [WHERE …]`.
    mutating func readUpdate(_ block: Int) {
        blocks[block].verb = .update
        next()
        readTable(block, role: .target)
        offer(.keywords, ["SET"])
        // No alias is allowed; one that is written all the same must not hide the rest.
        if word != "SET", word != "WHERE", isName { next() }
        offer(.keywords, ["SET"])
        if accept("SET") { readAssignments(block) }
        readChangeClauses(block, followers: CompletionKeywords.afterAssignment)
    }

    /// `a = 1, b = c` after SET.
    private mutating func readAssignments(_ block: Int) {
        var names: [String] = []
        repeat {
            offer(.column(.setTarget, listed: names))
            var context = ExpressionContext(clause: .set, block: block)
            context.startsItem = false
            context.followers = CompletionKeywords.afterAssignment
            if isName {
                let path = readPath(of: .column)
                if path.isComplete {
                    if let last = path.parts.last { names.append(last) }
                    context.comparedWith = path.parts
                    context.isEquality = true
                }
            }
            offer(.nothing)
            guard accept("=") else { continue }
            readExpression(context)
        } while accept(",")
    }

    /// FROM or USING with its sources, and WHERE, of an UPDATE or DELETE.
    private mutating func readChangeClauses(_ block: Int, followers: [String]) {
        while !atEnd {
            switch word {
            case "FROM", "USING":
                next()
                readSources(block, SourceList(followers: CompletionKeywords.afterChangeSource))
            case "WHERE":
                readCondition(.where, block, followers: [])
            case "SET":
                next()
                readAssignments(block)
            default:
                if word == ";" || startsStatement { return }
                if startsJoin {
                    readJoins(block, SourceList(followers: CompletionKeywords.afterChangeSource))
                } else if word == ")" {
                    next()
                } else {
                    readUnknown(block, followers: followers)
                }
            }
        }
    }

    // MARK: DELETE

    /// `DELETE FROM t [PARTITION (p)] [USING …] [WHERE …]`.
    mutating func readDelete(_ block: Int) {
        blocks[block].verb = .delete
        next()
        offer(.keywords, CompletionKeywords.deleteTargets.texts)
        guard word == "FROM" else {
            _ = acceptPhrase(CompletionKeywords.deleteTargets)
            offer(.nothing)
            skipStatement()
            return
        }
        next()
        readTable(block, role: .target)
        offer(.keywords, CompletionKeywords.afterDeleteTarget)
        if word == "PARTITION" || word == "PARTITIONS" {
            next()
            offer(.nothing)
            if word == "(" { skipParentheses() } else if isName { next() }
            offer(.keywords, CompletionKeywords.afterDeleteTarget.filter { $0 != "PARTITION" })
        }
        readChangeClauses(block, followers: CompletionKeywords.afterDeleteTarget)
    }

    // MARK: Loading and unloading

    /// `LOAD LABEL db.label (DATA INFILE ('…') INTO TABLE t … (a, b) SET (…) WHERE …) WITH BROKER PROPERTIES (…)`.
    mutating func readLoad(_ block: Int) {
        next()
        offer(.keywords, ["LABEL"])
        accept("LABEL")
        offer(.database, isNewName: true)
        if isName { _ = readNewPath() }
        offer(.nothing)
        readParentheses { (reader: inout SyntaxReader) -> Void in
            repeat { reader.readLoadDescription(block) } while reader.accept(",")
        }
        readOptions(CompletionKeywords.loadOptions)
    }

    private mutating func readLoadDescription(_ block: Int) {
        var followers = ["DATA INFILE"]
        offer(.keywords, followers)
        while !atEnd, word != ",", word != ")", word != ";" {
            let position = index
            let clause = acceptPhrase(CompletionKeywords.loadClauses.phrases)
            if let clause { followers = clause == "DATA INFILE" ? ["INTO TABLE", "NEGATIVE"] : CompletionKeywords.loadClauses.after(clause) }
            switch clause {
            case "INTO TABLE":
                readTable(block, role: .target)
            case "PARTITION", "TEMPORARY PARTITION", "DATA INFILE", "COLUMNS FROM PATH AS", "SET":
                offer(.nothing)
                skipParentheses()
            case "WHERE":
                var context = ExpressionContext(clause: .where, block: block)
                context.followers = followers
                readExpression(context)
            case nil where word == "(":
                blocks[block].insertColumns = readNames { (names: [String]) -> CompletionPosition.Slot in .column(.insertColumn, listed: names) }
                followers = CompletionKeywords.loadClauses.after("FORMAT AS")
            case nil where index == position:
                skipAnything()
            default:
                offer(.nothing)
                if source.isString(at: index) || isName { next() }
            }
            offer(.keywords, followers)
        }
    }

    /// `EXPORT TABLE t [PARTITION (p)] [(a, b)] TO '…' [PROPERTIES (…)] [WITH BROKER]`.
    mutating func readExport(_ block: Int) {
        next()
        offer(.keywords, ["TABLE"])
        accept("TABLE")
        guard let table = readTable(block, role: .target) else { return }
        var followers = ["TO", "PARTITION"]
        offer(.keywords, followers)
        while !atEnd, word != ";" {
            let position = index
            let option = acceptPhrase(CompletionKeywords.exportOptions.phrases)
            if let option { followers = option == "PARTITION" ? ["TO"] : CompletionKeywords.exportOptions.after(option) }
            switch option {
            case "PROPERTIES", "PARTITION":
                offer(.nothing)
                skipParentheses()
            case nil where word == "(":
                _ = readNames { (names: [String]) -> CompletionPosition.Slot in .column(.ddl(table: table), listed: names) }
            case nil where index == position:
                skipAnything()
            default:
                offer(.nothing)
                next()
            }
            offer(.keywords, followers)
        }
    }
}
