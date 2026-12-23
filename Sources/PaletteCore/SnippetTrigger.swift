import Foundation

/// Validation for a snippet's auto-expansion `trigger` field. A trigger is a
/// single typed token such as `;sig` or `:date`; it is never a search keyword.
public enum SnippetTrigger {
    public static let maxLength = 32

    /// Trims surrounding whitespace and returns the usable trigger, or nil when
    /// it is empty, contains whitespace or control characters, or is too long.
    public static func normalize(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxLength else { return nil }
        let invalid = trimmed.unicodeScalars.contains { scalar in
            CharacterSet.whitespacesAndNewlines.contains(scalar)
                || CharacterSet.controlCharacters.contains(scalar)
        }
        return invalid ? nil : trimmed
    }
}

/// A trigger completed by a delimiter. `template` still contains placeholders;
/// `backspaces` is how many characters must be deleted before typing it.
public struct SnippetTriggerMatch: Equatable, Sendable {
    public var snippetID: String
    public var trigger: String
    public var template: String
    public var backspaces: Int

    public init(snippetID: String, trigger: String, template: String, backspaces: Int) {
        self.snippetID = snippetID
        self.trigger = trigger
        self.template = template
        self.backspaces = backspaces
    }
}

/// Key-level input for the matcher. The event tap maps real key events onto
/// these; tests drive them directly.
public enum SnippetKeyInput: Equatable, Sendable {
    /// Characters produced by the key press, with modifiers already applied.
    case characters(String)
    case backspace
    /// Cursor-moving or editing input that invalidates the tracked buffer.
    case reset
}

/// Pure, in-memory state machine that watches typed text for a snippet trigger
/// followed by a delimiter. It never reads the pasteboard, the clock or the
/// keyboard; the caller feeds it key input and performs the returned match.
public struct SnippetTriggerMatcher: Sendable {
    public static let defaultDelimiters = " \t\n"
    public static let defaultMaxBuffer = 64

    private struct Entry: Sendable {
        var trigger: String
        var snippetID: String
        var template: String
    }

    private let entries: [Entry]
    private let delimiters: Set<Character>
    private let maxBuffer: Int
    public private(set) var buffer: String = ""

    public init(
        snippets: [SnippetRecord],
        delimiters: String = SnippetTriggerMatcher.defaultDelimiters,
        maxBuffer: Int = SnippetTriggerMatcher.defaultMaxBuffer
    ) {
        let normalizedDelimiters = delimiters.isEmpty ? Self.defaultDelimiters : delimiters
        let delimiterSet = Set(normalizedDelimiters.map { $0 == "\r" ? "\n" : $0 })
        self.delimiters = delimiterSet
        self.maxBuffer = max(1, maxBuffer)
        var seen = Set<String>()
        var built: [Entry] = []
        for snippet in snippets {
            guard let trigger = SnippetTrigger.normalize(snippet.trigger),
                  seen.insert(trigger).inserted,
                  !trigger.contains(where: { delimiterSet.contains($0) })
            else { continue }
            built.append(Entry(trigger: trigger, snippetID: snippet.id, template: snippet.text))
        }
        // Longest trigger first so ";sig" wins over "sig" when both are
        // suffixes; ties keep file order.
        self.entries = built.enumerated().sorted { lhs, rhs in
            if lhs.element.trigger.count != rhs.element.trigger.count {
                return lhs.element.trigger.count > rhs.element.trigger.count
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    public var triggerCount: Int {
        entries.count
    }

    public mutating func reset() {
        buffer = ""
    }

    public mutating func handle(_ input: SnippetKeyInput) -> SnippetTriggerMatch? {
        switch input {
        case .reset:
            buffer = ""
            return nil
        case .backspace:
            if !buffer.isEmpty { buffer.removeLast() }
            return nil
        case .characters(let raw):
            var match: SnippetTriggerMatch?
            for character in raw {
                let normalized: Character = character == "\r" ? "\n" : character
                if let found = append(normalized) { match = found }
            }
            return match
        }
    }

    private mutating func append(_ character: Character) -> SnippetTriggerMatch? {
        buffer.append(character)
        if buffer.count > maxBuffer {
            buffer.removeFirst(buffer.count - maxBuffer)
        }
        guard delimiters.contains(character) else { return nil }
        let prefix = String(buffer.dropLast())
        for entry in entries {
            guard prefix.hasSuffix(entry.trigger) else { continue }
            // Word boundary: the trigger must start the tracked text or follow
            // a non-word character. Word characters are letters, numbers and _.
            let start = prefix.index(prefix.endIndex, offsetBy: -entry.trigger.count)
            if start != prefix.startIndex {
                let previous = prefix[prefix.index(before: start)]
                if Self.isWordCharacter(previous) { continue }
            }
            buffer = ""
            return SnippetTriggerMatch(
                snippetID: entry.snippetID,
                trigger: entry.trigger,
                template: entry.template,
                backspaces: entry.trigger.count
            )
        }
        return nil
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_"
    }
}

/// Decisions the event tap makes before feeding the matcher. Kept pure so
/// secure input, Palette's own window, self-posted events and key mapping are
/// testable without real key events.
public enum SnippetAutoExpansionPolicy {
    public static let deleteKeyCode: Int64 = 51
    /// Escape, forward delete, Home/End, Page Up/Down and arrows: these move
    /// the caret or edit text in a way the typed-text buffer cannot follow.
    public static let resetKeyCodes: Set<Int64> = [53, 117, 115, 119, 116, 121, 123, 124, 125, 126]

    /// A key event may be tracked only when no secure field has focus, Palette
    /// itself is not frontmost, the event is not one we posted, and no
    /// injection is in flight.
    public static func shouldTrack(
        isSecureInput: Bool,
        paletteIsFrontmost: Bool,
        isSyntheticSelfEvent: Bool,
        isInjecting: Bool
    ) -> Bool {
        !isSecureInput && !paletteIsFrontmost && !isSyntheticSelfEvent && !isInjecting
    }

    /// Expansion must be aborted if focus moved to a secure field or Palette.
    public static func shouldInject(isSecureInput: Bool, paletteIsFrontmost: Bool) -> Bool {
        !isSecureInput && !paletteIsFrontmost
    }

    /// Maps a key-down to matcher input. Command/control/option chords and
    /// caret-moving keys reset the buffer; Delete removes one character;
    /// carriage return counts as a newline delimiter.
    public static func keyInput(
        keyCode: Int64,
        hasShortcutModifier: Bool,
        characters: String
    ) -> SnippetKeyInput {
        if hasShortcutModifier || resetKeyCodes.contains(keyCode) { return .reset }
        if keyCode == deleteKeyCode { return .backspace }
        let normalized = characters.replacingOccurrences(of: "\r", with: "\n")
        return normalized.isEmpty ? .reset : .characters(normalized)
    }
}

/// Turns a trigger match into the exact key events an injector needs: how many
/// backspaces delete the trigger, the expanded text, and how many left arrows
/// put the caret back at `{{cursor}}`.
public enum SnippetInjection {
    /// `CGEventKeyboardSetUnicodeString` is reliable with short strings; 20
    /// UTF-16 units per event is the common safe ceiling.
    public static let maxEventUTF16Length = 20

    public struct Plan: Equatable, Sendable {
        public var backspaces: Int
        public var text: String
        public var leftArrows: Int
        public var cursorUTF16Offset: Int?

        public init(backspaces: Int, text: String, leftArrows: Int, cursorUTF16Offset: Int?) {
            self.backspaces = backspaces
            self.text = text
            self.leftArrows = leftArrows
            self.cursorUTF16Offset = cursorUTF16Offset
        }
    }

    public static func plan(
        for match: SnippetTriggerMatch,
        clipboard: String = "",
        now: Date = Date(),
        home: String = NSHomeDirectory(),
        user: String = NSUserName()
    ) -> Plan {
        let expanded = SnippetExpansion.expandWithCursor(
            match.template,
            now: now,
            clipboard: clipboard,
            home: home,
            user: user
        )
        var leftArrows = 0
        if let offset = expanded.cursorUTF16Offset {
            let utf16 = expanded.text.utf16
            let index = utf16.index(utf16.startIndex, offsetBy: offset)
            leftArrows = expanded.text[index...].count
        }
        return Plan(
            backspaces: match.backspaces,
            text: expanded.text,
            leftArrows: leftArrows,
            cursorUTF16Offset: expanded.cursorUTF16Offset
        )
    }

    /// Splits text into chunks of at most `maxUTF16Length` UTF-16 units without
    /// cutting a grapheme cluster in half.
    public static func chunks(
        of text: String,
        maxUTF16Length: Int = SnippetInjection.maxEventUTF16Length
    ) -> [String] {
        let limit = max(1, maxUTF16Length)
        var chunks: [String] = []
        var current = ""
        var units = 0
        for character in text {
            let count = character.utf16.count
            if units + count > limit, !current.isEmpty {
                chunks.append(current)
                current = ""
                units = 0
            }
            current.append(character)
            units += count
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }
}
