import CcinnStarRocksKit
import Foundation
import StarRocksKit

/// Answers the completion requests of one SQL tab from the connection's schema.
@MainActor
struct SQLCompletionSource {
    /// Requests up to this many UTF-16 units are answered before `complete` returns, in the key event that made them;
    /// longer ones off the main actor.
    static let synchronousLimit = 20_000

    /// Answers to one request at most: what one misses can show what the next misses, and the tab's session can change.
    private static let maxAnswers = 4

    /// What names without a catalog or database are resolved in.
    struct Session: Equatable {
        let catalog: String
        let database: String?
    }

    let schema: CompletionSchemaStore

    /// One answer, what it was made from, and the loading of what it missed.
    private struct Answer {
        let result: CompletionResult
        let session: Session
        let version: UInt64
        let loading: Task<Void, Never>?
    }

    /// Delivers what the loaded schema allows, starts loading what it misses, and delivers again if that changed anything,
    /// or the tab's catalog or database (`current`) did, before the returned task was cancelled. Loading goes on when it
    /// is: the next request wants it too.
    func complete(_ request: CompletionRequest, in current: @escaping @MainActor () -> Session, options: CompletionOptions,
                  deliver: @escaping @MainActor (CompletionResult) -> Void) -> Task<Void, Never>? {
        guard request.text.utf16.count > Self.synchronousLimit else {
            let first = answer(request, in: current(), options: options)
            deliver(first.result)
            guard first.loading != nil else { return nil }
            return Task { await follow(first, to: request, in: current, options: options, deliver: deliver) }
        }
        return Task {
            let first = await answerLater(request, in: current(), options: options)
            guard !Task.isCancelled else { return }
            if first.session == current() { deliver(first.result) }
            await follow(first, to: request, in: current, options: options, deliver: deliver)
        }
    }

    /// Answers again while the tab's session is another one, or what the last answer missed has loaded.
    private func follow(_ first: Answer, to request: CompletionRequest, in current: @MainActor () -> Session, options: CompletionOptions,
                        deliver: @MainActor (CompletionResult) -> Void) async {
        var last = first
        for _ in 1..<Self.maxAnswers {
            await last.loading?.value
            let session = current()
            guard !Task.isCancelled, session != last.session || (last.loading != nil && schema.version != last.version) else { return }
            last = request.text.utf16.count > Self.synchronousLimit
                ? await answerLater(request, in: session, options: options)
                : answer(request, in: session, options: options)
            guard !Task.isCancelled else { return }
            if last.session == current() { deliver(last.result) }
        }
    }

    private func answer(_ request: CompletionRequest, in session: Session, options: CompletionOptions) -> Answer {
        let version = schema.version
        let result = CompletionEngine.complete(request, schema: snapshot(in: session), options: options)
        return Answer(result: result, session: session, version: version, loading: loadMissing(of: result, request, in: session))
    }

    /// Off the main actor.
    private func answerLater(_ request: CompletionRequest, in session: Session, options: CompletionOptions) async -> Answer {
        let version = schema.version
        let result = await Self.complete(request, schema: snapshot(in: session), options: options)
        // A cancelled request's tables are still about to be needed.
        return Answer(result: result, session: session, version: version, loading: loadMissing(of: result, request, in: session))
    }

    private func snapshot(in session: Session) -> SchemaSnapshot {
        schema.snapshot(currentCatalog: session.catalog, currentDatabase: session.database)
    }

    /// An item was accepted: the columns of a table are wanted next.
    func accepted(_ item: CompletionItem, in session: Session) {
        switch item.kind {
        case .table, .view, .materializedView, .externalTable: break
        case .snippet, .column, .alias, .database, .catalog, .function, .value, .dataType, .keyword: return
        }
        let mentioned = SQLMentionedNames(sql: item.insertText, currentCatalog: session.catalog, currentDatabase: session.database, maxLength: 1_000)
        schema.load(columns: mentioned.tables.filter { schema.isListed($0) }, databases: [])
    }

    private func loadMissing(of result: CompletionResult, _ request: CompletionRequest, in session: Session) -> Task<Void, Never>? {
        schema.requested(in: session.database, catalog: session.catalog, text: request.text)
        guard result.needsMoreSchema else { return nil }
        return schema.load(columns: result.missingColumns, databases: result.missingDatabases, catalogs: result.missingCatalogs)
    }

    /// Runs the (pure) engine off the main actor.
    private nonisolated static func complete(_ request: CompletionRequest, schema: SchemaSnapshot, options: CompletionOptions) async -> CompletionResult {
        await Task.detached(priority: .userInitiated) {
            CompletionEngine.complete(request, schema: schema, options: options)
        }.value
    }
}
