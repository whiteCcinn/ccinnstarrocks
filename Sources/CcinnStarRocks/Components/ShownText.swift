import AppKit

/// The string last seen to be what a text storage holds, while it still is. Comparing texts costs their length, so it is
/// done once for a string: the one the editor wrote to the binding comes back with every update.
@MainActor
struct ShownText {
    private var shown: NSString?
    /// How often whole texts were compared.
    private(set) var comparisons = 0

    /// The storage holds another text now.
    mutating func forget() { shown = nil }

    /// The storage holds `text`.
    ///
    /// Never inlined: the optimizer takes the bridging of `NSTextView.string` and back for nothing, and leaves the text
    /// view's own string, which is another object than the one the binding has.
    @inline(never)
    mutating func note(_ text: String) { shown = text as NSString }

    /// Whether `storage` holds exactly `text`.
    mutating func matches(_ text: String, in storage: NSTextStorage) -> Bool {
        let text = text as NSString
        if text === shown { return true }
        guard storage.length == text.length else { return false }
        comparisons += 1
        guard storage.mutableString.isEqual(to: text as String) else { return false }
        shown = text
        return true
    }
}
