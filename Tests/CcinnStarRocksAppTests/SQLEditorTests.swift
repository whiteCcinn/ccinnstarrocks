import AppKit
@testable import CcinnStarRocksKit
import SwiftUI
import Testing
@testable import CcinnStarRocks

@Suite("SQL editor", .serialized)
@MainActor
struct SQLEditorTests {
    // Review #2: the format result is applied only to the text it was computed from, never during composition.
    @Test func formattingIsRefusedWhileComposingOrAfterTheTextChanged() throws {
        let original = "select a from t"
        let harness = EditorHarness(original)
        let controller = SQLEditorController()
        controller.textView = harness.textView
        let formatted = try #require(SQLFormatter.format(original))
        let whole = NSRange(location: 0, length: (original as NSString).length)
        harness.textView.setSelectedRange(NSRange(location: whole.length, length: 0))
        harness.textView.setMarkedText(" ni", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(controller.state?.isComposing == true)
        #expect(controller.state?.text == "select a from t ni", "the editor's own text, ahead of the binding")
        #expect(!controller.replace(whole, with: formatted, expecting: original, actionName: "Format SQL", selecting: NSRange(location: 0, length: 0)))
        #expect(harness.textView.hasMarkedText(), "composition is left alone")
        // Committed: the text is no longer what was formatted, so the stale range is refused (no `…FROM t t`).
        harness.textView.insertText(" 你好", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!controller.replace(whole, with: formatted, expecting: original, actionName: "Format SQL", selecting: NSRange(location: 0, length: 0)))
        #expect(harness.textView.string == "select a from t 你好")
        let current = harness.textView.string
        let reformatted = try #require(SQLFormatter.format(current))
        #expect(controller.replace(NSRange(location: 0, length: (current as NSString).length), with: reformatted, expecting: current,
                                   actionName: "Format SQL", selecting: NSRange(location: 0, length: 0)))
        #expect(harness.textView.string == reformatted)
    }

    // Letters that are the same to Swift's `==`, at other offsets: the range is for another text.
    @Test func formattingIsRefusedForATextThatOnlyLooksTheSame() {
        let harness = EditorHarness("select 'e\u{301}' from t")
        let controller = SQLEditorController()
        controller.textView = harness.textView
        let computedFrom = "select '\u{E9}' from t"
        #expect(computedFrom == harness.textView.string)
        #expect(!controller.replace(NSRange(location: 11, length: 4), with: "FROM", expecting: computedFrom, actionName: "Format SQL",
                                    selecting: NSRange(location: 0, length: 0)))
        #expect(harness.textView.string.utf16.elementsEqual("select 'e\u{301}' from t".utf16))
    }

    @Test func formattingIsOneUndoableEditThatEditTrackingSees() throws {
        let original = "select a, b from t"
        let harness = EditorHarness(original)
        let undo = try #require(harness.textView.undoManager)
        undo.groupsByEvent = false
        let formatted = try #require(SQLFormatter.format(original))
        let length = (original as NSString).length
        undo.beginUndoGrouping()
        #expect(harness.textView.replace(NSRange(location: 0, length: length), with: formatted, actionName: "Format SQL",
                                         selecting: NSRange(location: 3, length: 0)))
        undo.endUndoGrouping()
        #expect(harness.textView.string == formatted)
        #expect(harness.text == formatted, "the binding is updated like typing")
        #expect(!harness.reportedEdits.isEmpty, "edit tracking sees the replacement")
        #expect(harness.textView.selectedRange() == NSRange(location: 3, length: 0))
        #expect(undo.undoActionName == "Format SQL")
        undo.undo()
        #expect(harness.textView.string == original, "one ⌘Z restores the original")
        // Out-of-date ranges are refused instead of trapping.
        #expect(!harness.textView.replace(NSRange(location: 0, length: 10_000), with: "x", actionName: "Format SQL",
                                          selecting: NSRange(location: 0, length: 0)))
    }

    // Review #2: a re-render while an input method composes must not overwrite the marked text.
    @Test func compositionSurvivesARenderWithLaggingText() {
        let harness = EditorHarness("SELECT 1")
        harness.textView.setSelectedRange(NSRange(location: 8, length: 0))
        harness.textView.setMarkedText(" ni", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(harness.textView.hasMarkedText())
        // The 300 ms lint lands while composing: the model's text is behind the storage.
        harness.diagnostics = SQLLinter.diagnose("SELECT (")
        harness.render()
        #expect(harness.textView.hasMarkedText())
        #expect(harness.textView.string == "SELECT 1 ni")
        // Committing reports every edit, in order, and the binding catches up.
        harness.textView.insertText(" 你", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!harness.textView.hasMarkedText())
        #expect(harness.text == "SELECT 1 你")
        var index = SQLLineIndex("SELECT 1")
        for edit in harness.reportedEdits { index.apply(edit) }
        #expect(index.length == ("SELECT 1 你" as NSString).length)
    }

    // Review #2: storage edits that get no textDidChange are reported instead of being overwritten.
    @Test func unreportedStorageEditsCatchUp() async throws {
        let harness = EditorHarness("SELECT 1")
        harness.textView.textStorage?.replaceCharacters(in: NSRange(location: 0, length: 0), with: "-- c\n")
        #expect(harness.coordinator.hasPendingEdits)
        harness.render()
        #expect(harness.textView.string == "-- c\nSELECT 1")
        #expect(try await eventually { !harness.coordinator.hasPendingEdits })
        #expect(harness.text == "-- c\nSELECT 1")
        #expect(!harness.coordinator.hasPendingEdits)
    }

    // Review #3: Return after a failed statement keeps its marker; typing onto its last token does not.
    @Test func returnAfterTheStatementKeepsItsMarker() {
        let failure = SQLDiagnostic(range: 14..<18, scope: 0..<25, severity: .error, source: .server, message: "Unexpected input 'shop'")
        let harness = EditorHarness("SELECT 1 FORM shop.orders", diagnostics: [failure])
        harness.type("\n", at: 25)
        #expect(harness.coordinator.diagnostics == [failure])
        let glued = EditorHarness("SELECT 1 FORM shop.orders", diagnostics: [failure])
        glued.type("x", at: 25)
        #expect(glued.coordinator.diagnostics.isEmpty)
    }

    // Review #3: text typed right before a statement only moves it when it stays a separate token.
    @Test func typingBeforeAStatement() {
        let failure = SQLDiagnostic(range: 18..<22, scope: 9..<24, severity: .error, source: .server, message: "m")
        let newline = EditorHarness("SELECT 1;SELECT x FORM t", diagnostics: [failure])
        newline.type("\n", at: 9)
        #expect(newline.coordinator.diagnostics.map(\.range) == [19..<23])
        let glued = EditorHarness("SELECT 1;SELECT x FORM t", diagnostics: [failure])
        glued.type("x", at: 9)
        #expect(glued.coordinator.diagnostics.isEmpty)
    }

    // Review #6: a local marker stays put while the user types elsewhere in its statement.
    @Test func localMarkersDoNotBlinkWhileTyping() {
        let text = "SELECT count(1 FROM t"
        let harness = EditorHarness(text, diagnostics: SQLLinter.diagnose(text))
        harness.type(" ", at: 21)
        harness.type("W", at: 22)
        #expect(harness.coordinator.diagnostics.map(\.range) == [12..<13])
    }
}

// MARK: - Completion

@Suite("SQL completion popup", .serialized)
@MainActor
struct CompletionPopupTests {
    static let schema = SchemaSnapshot(
        currentDatabase: "demo", databases: ["demo"],
        objectsByDatabase: ["demo": ["crm_contact", "crm_pipeline", "mv_report_crm_hour", "dw_sales_crm_funnel_daily"]
            .map { SchemaSnapshot.ObjectEntry(name: $0, kind: .table) }])

    private func item(_ label: String) -> CompletionItem { CompletionItem(kind: .keyword, label: label, insertText: label, detail: nil) }

    private func list(of items: [CompletionItem], prefix: String) -> CompletionList {
        var list = CompletionList()
        list.update(items: items, prefix: prefix, selecting: .first)
        return list
    }

    private func pixels(of panel: NSPanel) throws -> Data {
        let view = try #require(panel.contentView)
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let bytes = try #require(bitmap.bitmapData)
        return Data(bytes: bytes, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
    }

    /// What a panel shows for `items`, drawn by a panel that never showed anything else.
    private func freshRendering(of items: [CompletionItem], frame: NSRect) throws -> Data {
        let panel = CompletionPanel()
        panel.show(list(of: items, prefix: ""))
        panel.setFrame(frame, display: true)
        panel.orderFront(nil)
        defer { panel.orderOut(nil) }
        panel.displayIfNeeded()
        return try pixels(of: panel)
    }

    // The popup kept drawing the first list it showed: `from` listed SELECT/SET, `crm_pipeline` the `crm` list.
    @Test func theListDrawsTheLatestResult() throws {
        _ = NSApplication.shared
        let first = ["SELECT", "SET"].map(item)
        let second = ["FROM", "from_unixtime"].map(item)
        let panel = CompletionPanel()
        panel.show(list(of: first, prefix: "se"))
        let frame = NSRect(origin: NSPoint(x: 240, y: 320), size: panel.fittingContentSize)
        panel.setFrame(frame, display: true)
        panel.orderFront(nil)
        panel.displayIfNeeded()
        panel.show(list(of: second, prefix: "from"))
        panel.displayIfNeeded()
        let shown = try pixels(of: panel)
        panel.orderOut(nil)

        let expected = try freshRendering(of: second, frame: frame)
        #expect(try freshRendering(of: first, frame: frame) != expected, "the two lists must look different for this test to mean anything")
        #expect(shown == expected)
    }

    // Spec "Tables after FROM": the list opens on the space, before any letter is typed.
    @Test func spaceAfterFromListsTheTables() async throws {
        let harness = EditorHarness("select * from", completionSchema: Self.schema)
        harness.typeAtEnd(" ")
        let labels = try #require(try await harness.shownCompletions())
        #expect(Array(labels.prefix(4)) == ["crm_contact", "crm_pipeline", "dw_sales_crm_funnel_daily", "mv_report_crm_hour"])
    }

    @Test func spaceElsewhereKeepsTheListClosed() async throws {
        for text in ["select *", "select * from crm_contact", "select * from crm_contact order by id desc"] {
            let harness = EditorHarness(text, completionSchema: Self.schema)
            harness.typeAtEnd(" ")
            #expect(try await harness.completionsOnceAnswered() == nil, "\(text)")
        }
    }

    // Return is pressed twice for a blank line; a list opened by the first would take the second.
    @Test func returnOrTabAfterFromKeepsTheListClosed() async throws {
        for typed in ["\n", "    "] {
            let harness = EditorHarness("select *\nfrom", completionSchema: Self.schema)
            harness.type(typed, at: (harness.textView.string as NSString).length)
            #expect(harness.completionRequests.count == 0, "nothing is asked, so nothing can open: \(typed.debugDescription)")
            #expect(harness.listedLabels == nil)
        }
    }

    // A list computed for `crm` must not stay up (and be accepted with Return) once a space ends the name.
    @Test func whitespaceClosesTheListAtOnce() async throws {
        let harness = EditorHarness("select * from ", completionSchema: Self.schema)
        harness.typeAtEnd("crm")
        #expect(try await harness.shownCompletions()?.first == "crm_contact")
        harness.typeAtEnd(" ")
        #expect(harness.coordinator.visibleCompletions == nil)
        #expect(try await harness.completionsOnceAnswered() == nil)
    }

    // Spec "Suggestions follow typing": the list follows each key at once, and Return takes the name typed.
    @Test func theListFollowsEveryKeyAndReturnTakesTheNameTyped() async throws {
        let harness = EditorHarness("select * from ", completionSchema: Self.schema)
        harness.typeAtEnd("crm")
        #expect(try await harness.shownCompletions()?.count == 4)
        harness.typeAtEnd("_p")
        #expect(harness.coordinator.visibleCompletions?.map(\.label) == ["crm_pipeline"], "no wait for another request")
        harness.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(harness.textView.string == "select * from crm_pipeline")
    }

    @Test func burstTypingShowsAListAfterEveryKey() async throws {
        let harness = EditorHarness("select * from ", completionSchema: Self.schema)
        harness.typeAtEnd("c")
        #expect(try await harness.shownCompletions() != nil)
        for character in "rm_pi" {
            harness.typeAtEnd(String(character))
            #expect(harness.coordinator.visibleCompletions != nil, "after \(character)")
        }
        #expect(harness.coordinator.visibleCompletions?.map(\.label) == ["crm_pipeline"])
    }

    // Spec "Backspace keeps the list".
    @Test func backspaceNarrowsTheListInsteadOfClosingIt() async throws {
        let harness = EditorHarness("select * from ", completionSchema: Self.schema)
        harness.typeAtEnd("crm_p")
        #expect(try await harness.shownCompletions() == ["crm_pipeline"])
        harness.textView.deleteBackward(nil)
        #expect(harness.coordinator.visibleCompletions?.map(\.label).prefix(2) == ["crm_contact", "crm_pipeline"])
        for _ in 0..<4 { harness.textView.deleteBackward(nil) }
        #expect(harness.coordinator.visibleCompletions?.map(\.label) == ["crm_contact", "crm_pipeline", "dw_sales_crm_funnel_daily",
                                                                         "mv_report_crm_hour", "demo"],
                "an empty name after FROM lists every table, and the databases")
        harness.textView.deleteBackward(nil)
        #expect(harness.coordinator.visibleCompletions == nil, "the space after FROM is gone")
    }

    // A server round trip outlasts several keys: its answer is narrowed to what was typed since, not thrown away.
    @Test func aLateAnswerIsNarrowedToTheTextTypedSinceTheRequest() async throws {
        let server = Gate(isOpen: false)
        let harness = EditorHarness("select * from ", completionSchema: Self.schema, server: server)
        harness.typeAtEnd("c")
        #expect(try await eventually { server.held == 1 })
        harness.typeAtEnd("rm_p")
        server.open()
        #expect(try await harness.shownCompletions() == ["crm_pipeline"])
        #expect(harness.completionRequests.count == 1, "the keys typed while it ran did not ask again")
    }

    // The provider answers with what it knows, then again once missing tables have loaded.
    @Test func aSecondAnswerReplacesTheFirst() async throws {
        let harness = EditorHarness("select * from ")
        let server = Gate(isOpen: false)
        harness.completionProvider = Self.twoAnswers(first: [], then: server)
        harness.render()
        harness.typeAtEnd("crm_p")
        #expect(try await eventually { server.held == 1 })
        #expect(harness.listedLabels == nil, "the first answer has no such table")
        server.open()
        #expect(try await harness.shownCompletions() == ["crm_pipeline"])
    }

    // Spec "Back-quoted name": the editor closes the back-quote; the name inside is completed back-quoted.
    @Test func aBackQuotedNameIsCompletedInsideItsQuotes() async throws {
        let harness = EditorHarness("select * from ", completionSchema: Self.schema)
        harness.typeAtEnd("`")
        #expect(harness.textView.string == "select * from ``")
        for character in "crm_p" { harness.type(String(character), at: harness.textView.selectedRange().location) }
        #expect(try await harness.shownCompletions() == ["crm_pipeline"])
        harness.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(harness.textView.string == "select * from `crm_pipeline`")
    }

    @Test func typingInsideANameReplacesTheWholeName() async throws {
        let harness = EditorHarness("select * from crm_con", completionSchema: Self.schema)
        harness.type("p", at: 18)
        #expect(try await harness.shownCompletions() == ["crm_pipeline"])
        harness.textView.doCommand(by: #selector(NSResponder.insertTab(_:)))
        #expect(harness.textView.string == "select * from crm_pipeline")
    }

    @Test func anEditBeforeTheNameClosesTheList() async throws {
        let harness = EditorHarness("select * from ", completionSchema: Self.schema)
        harness.typeAtEnd("crm")
        #expect(try await harness.shownCompletions() != nil)
        harness.type("x", at: 0)
        #expect(harness.coordinator.visibleCompletions == nil)
        #expect(try await harness.completionsOnceAnswered() == nil)
    }

    /// Answers first from a schema with only `first` tables, then, once `server` is open, from the whole schema.
    private static func twoAnswers(first: [String], then server: Gate) -> CompletionProvider {
        let partial = SchemaSnapshot(currentDatabase: "demo", databases: ["demo"],
                                     objectsByDatabase: ["demo": first.map { SchemaSnapshot.ObjectEntry(name: $0, kind: .table) }])
        return { request, deliver in
            Task {
                deliver(CompletionEngine.complete(request, schema: partial))
                await server.pass()
                deliver(CompletionEngine.complete(request, schema: Self.schema))
            }
        }
    }

    // Review #1: the first answer's top row was still selected after the second answer, so Return took a worse match.
    @Test func theBestMatchIsSelectedWhenTheSecondAnswerArrives() async throws {
        let harness = EditorHarness("select * from ")
        let server = Gate(isOpen: false)
        harness.completionProvider = Self.twoAnswers(first: ["crm_pipeline", "mv_report_crm_hour"], then: server)
        harness.render()
        harness.typeAtEnd("crm")
        #expect(try await harness.shownCompletions() == ["crm_pipeline", "mv_report_crm_hour"])
        server.open()
        try await harness.waitForCompletions(["crm_contact", "crm_pipeline", "mv_report_crm_hour", "dw_sales_crm_funnel_daily"])
        harness.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(harness.textView.string == "select * from crm_contact")
    }

    @Test func aSelectionTheUserMovedSurvivesTheSecondAnswer() async throws {
        let harness = EditorHarness("select * from ")
        let server = Gate(isOpen: false)
        harness.completionProvider = Self.twoAnswers(first: ["crm_pipeline", "mv_report_crm_hour"], then: server)
        harness.render()
        harness.typeAtEnd("crm")
        #expect(try await harness.shownCompletions() == ["crm_pipeline", "mv_report_crm_hour"])
        harness.textView.doCommand(by: #selector(NSResponder.moveDown(_:)))
        server.open()
        try await harness.waitForCompletions(["crm_contact", "crm_pipeline", "mv_report_crm_hour", "dw_sales_crm_funnel_daily"])
        harness.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(harness.textView.string == "select * from mv_report_crm_hour")
    }

    // Review #4: the back-quote the editor closes opens the table list right away.
    @Test func aBackQuoteAfterFromOpensTheList() async throws {
        let harness = EditorHarness("select * from ", completionSchema: Self.schema)
        harness.typeAtEnd("`")
        #expect(try await harness.shownCompletions()?.first == "crm_contact")
        harness.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(harness.textView.string == "select * from `crm_contact`")
    }

    // Review #5: Backspace before the first answer arrived dropped the request.
    @Test func backspaceWhileTheFirstAnswerIsOnItsWayKeepsIt() async throws {
        let server = Gate(isOpen: false)
        let harness = EditorHarness("select * from ", completionSchema: Self.schema, server: server)
        harness.typeAtEnd("crm_p")
        harness.textView.deleteBackward(nil)
        server.open()
        #expect(try await harness.shownCompletions()?.prefix(2) == ["crm_contact", "crm_pipeline"])
        #expect(harness.completionRequests.count == 1)
    }

    // Review #7: every request lexed the whole script; the engine now gets the statement at the cursor.
    @Test func onlyTheStatementAtTheCursorGoesToTheEngine() async throws {
        let script = String(repeating: "SELECT 1;\n", count: 500)
        let harness = EditorHarness(script + "select * from ", completionSchema: Self.schema, scrolls: true)
        harness.typeAtEnd("crm_p")
        #expect(try await harness.shownCompletions() == ["crm_pipeline"])
        #expect(harness.completionRequests.texts.allSatisfy { ($0 as NSString).length < 100 }, "\(harness.completionRequests.texts.map(\.count))")
        harness.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(harness.textView.string == script + "select * from crm_pipeline")
    }

    @Test func typingNarrowsTheListUntilOnlyTheExactNameIsLeft() async throws {
        let harness = EditorHarness("select * from ", completionSchema: Self.schema)
        harness.typeAtEnd("crm")
        #expect(try await harness.shownCompletions()?.count == 4)
        harness.typeAtEnd("_p")
        #expect(harness.listedLabels == ["crm_pipeline"], "narrowed within the key")
        harness.typeAtEnd("ipeline")
        #expect(harness.listedLabels == nil, "only the exact name is left")
        #expect(try await harness.completionsOnceAnswered() == nil)
    }
}
