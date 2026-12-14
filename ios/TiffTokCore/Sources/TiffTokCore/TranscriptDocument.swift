import Foundation

/// One piece of the editor's text: a spoken word, or a pause that the edit can cut.
public struct EditorToken: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case word, pause }

    /// Position in `TranscriptDocument.tokens`.
    public let id: Int
    public let kind: Kind
    /// What the editor shows: the word, or the pause length ("1.2s").
    public let text: String
    public let start: Double
    public let end: Double
    /// Index in the whole transcript (the key subtitle overrides use); nil for pauses.
    public let wordIndex: Int?
    public let speaker: String?
    /// The pause's cut id; nil for words.
    public let cutId: String?
    public let paragraph: Int
    /// Where the token sits in `TranscriptDocument.text`, in UTF-16 units (NSRange friendly).
    public let location: Int
    public let length: Int

    public var mid: Double { (start + end) / 2 }
}

/// A speaker turn: a header line with the speaker's name (when known), then its tokens.
public struct EditorParagraph: Equatable, Sendable {
    public let id: Int
    public let speaker: String?
    public let start: Double
    public let tokens: Range<Int>
    /// UTF-16 range of the header line (empty when there's no name to show).
    public let headerLocation: Int
    public let headerLength: Int
}

/// The transcript laid out as one block of text, with a map from every character back to a word.
///
/// Pure and immutable: cutting and restoring never change the text, only how tokens are styled,
/// so a text view can keep its layout and just restyle ranges.
public struct TranscriptDocument: Equatable, Sendable {
    public let tokens: [EditorToken]
    public let paragraphs: [EditorParagraph]
    public let text: String
    /// Word tokens only, by start time (for the playhead).
    private let wordTokenIds: [Int]
    private let wordStarts: [Double]

    /// - Parameters:
    ///   - words: the whole transcript.
    ///   - pauses: cuts of kind `pause`, shown as their own tokens between words.
    ///   - window: only words overlapping this source range (the clip editor shows a clip plus context).
    ///   - speakerName: the name to show for a diarization label, or nil to show no header.
    public init(words: [Word], pauses: [Cut] = [], window: ClosedRange<Double>? = nil,
                speakerName: (String?) -> String? = { _ in nil }) {
        var tokens: [EditorToken] = []
        var paragraphs: [EditorParagraph] = []
        var text = ""
        var utf16 = 0

        let sortedPauses = pauses.sorted { $0.start < $1.start }
        var pauseIdx = 0
        if let window {
            while pauseIdx < sortedPauses.count && sortedPauses[pauseIdx].end <= window.lowerBound { pauseIdx += 1 }
        }

        var paraFirstToken = 0
        var paraSpeaker: String?
        var paraStart = 0.0
        var paraWords = 0
        var prevEnd = -1.0
        var prevText = ""
        var open = false
        var headerLoc = 0
        var headerLen = 0

        func append(_ s: String) {
            text += s
            utf16 += s.utf16.count
        }

        func closeParagraph() {
            guard open else { return }
            paragraphs.append(EditorParagraph(
                id: paragraphs.count, speaker: paraSpeaker, start: paraStart,
                tokens: paraFirstToken..<tokens.count, headerLocation: headerLoc, headerLength: headerLen))
            open = false
        }

        func openParagraph(speaker: String?, start: Double) {
            if !paragraphs.isEmpty || open { append("\n\n") }
            paraFirstToken = tokens.count
            paraSpeaker = speaker
            paraStart = start
            paraWords = 0
            headerLoc = utf16
            headerLen = 0
            if let name = speakerName(speaker), !name.isEmpty {
                let line = name.uppercased()
                append(line)
                headerLen = line.utf16.count
                append("\n")
            }
            open = true
        }

        func addToken(kind: EditorToken.Kind, text t: String, start: Double, end: Double,
                      wordIndex: Int?, speaker: String?, cutId: String?) {
            if tokens.count > paraFirstToken { append(" ") }
            let loc = utf16
            append(t)
            tokens.append(EditorToken(
                id: tokens.count, kind: kind, text: t, start: start, end: end, wordIndex: wordIndex,
                speaker: speaker, cutId: cutId, paragraph: paragraphs.count,
                location: loc, length: t.utf16.count))
        }

        func addPauses(before t: Double, speaker: String?) {
            while pauseIdx < sortedPauses.count && sortedPauses[pauseIdx].start < t - 0.005 {
                let p = sortedPauses[pauseIdx]
                pauseIdx += 1
                if let window, p.start >= window.upperBound { continue }
                guard open else { continue }
                addToken(kind: .pause, text: Self.pauseLabel(p.end - p.start), start: p.start, end: p.end,
                         wordIndex: nil, speaker: speaker, cutId: p.id)
            }
        }

        for (i, w) in words.enumerated() {
            if let window, w.end < window.lowerBound || w.start > window.upperBound { continue }
            let t = w.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.isEmpty { continue }
            addPauses(before: w.start, speaker: paraSpeaker)
            if open {
                let turn = w.speaker != nil && paraSpeaker != nil && w.speaker != paraSpeaker
                let gap = w.start - prevEnd > 1.5
                let endsSentence = prevText.hasSuffix(".") || prevText.hasSuffix("?") || prevText.hasSuffix("!")
                let long = paraWords >= 70 && endsSentence
                if turn || gap || long { closeParagraph() }
            }
            if !open { openParagraph(speaker: w.speaker, start: w.start) }
            if paraSpeaker == nil { paraSpeaker = w.speaker }
            addToken(kind: .word, text: t, start: w.start, end: w.end, wordIndex: i, speaker: w.speaker, cutId: nil)
            paraWords += 1
            prevEnd = w.end
            prevText = t
        }
        addPauses(before: window?.upperBound ?? .infinity, speaker: paraSpeaker)
        closeParagraph()

        self.tokens = tokens
        self.paragraphs = paragraphs
        self.text = text
        let wordIds = tokens.filter { $0.kind == .word }.map(\.id)
        self.wordTokenIds = wordIds
        self.wordStarts = wordIds.map { tokens[$0].start }
    }

    public static func pauseLabel(_ seconds: Double) -> String {
        String(format: "%.1fs", max(0, seconds))
    }

    public var isEmpty: Bool { tokens.isEmpty }

    // MARK: Time

    /// The word being spoken at source time `t`: the last word that started at or before it.
    public func tokenAt(time t: Double) -> Int? {
        var lo = 0, hi = wordStarts.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if wordStarts[mid] <= t { lo = mid + 1 } else { hi = mid }
        }
        let i = lo - 1
        return i >= 0 ? wordTokenIds[i] : wordTokenIds.first
    }

    /// Source time span of a run of tokens.
    public func timeRange(_ r: ClosedRange<Int>) -> (start: Double, end: Double)? {
        guard r.lowerBound >= 0, r.upperBound < tokens.count else { return nil }
        let slice = tokens[r]
        guard let s = slice.map(\.start).min(), let e = slice.map(\.end).max() else { return nil }
        return (s, e)
    }

    /// The words in a run, without pauses.
    public func words(in r: ClosedRange<Int>) -> [EditorToken] {
        guard r.lowerBound >= 0, r.upperBound < tokens.count else { return [] }
        return tokens[r].filter { $0.kind == .word }
    }

    /// The selected text as plain words.
    public func plainText(_ r: ClosedRange<Int>) -> String {
        words(in: r).map(\.text).joined(separator: " ")
    }

    // MARK: Characters

    /// The token under a character offset. Offsets on the space after a token count for that token;
    /// headers and paragraph breaks have none.
    public func token(atCharacter offset: Int) -> Int? {
        guard !tokens.isEmpty else { return nil }
        var lo = 0, hi = tokens.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if tokens[mid].location <= offset { lo = mid + 1 } else { hi = mid }
        }
        let i = lo - 1
        guard i >= 0 else { return nil }
        let t = tokens[i]
        if offset < t.location + t.length { return i }
        // The single space between two tokens of one paragraph belongs to the earlier one.
        if offset == t.location + t.length, i + 1 < tokens.count, tokens[i + 1].paragraph == t.paragraph { return i }
        return nil
    }

    /// The tokens a character range touches (a text selection), or nil when it touches none.
    public func tokens(inCharacters location: Int, length: Int) -> ClosedRange<Int>? {
        guard !tokens.isEmpty, length > 0 else { return nil }
        let end = location + length
        var first: Int?
        var last: Int?
        // First token whose end is after `location`.
        var lo = 0, hi = tokens.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if tokens[mid].location + tokens[mid].length <= location { lo = mid + 1 } else { hi = mid }
        }
        if lo < tokens.count, tokens[lo].location < end { first = lo }
        // Last token that starts before `end`.
        lo = 0; hi = tokens.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if tokens[mid].location < end { lo = mid + 1 } else { hi = mid }
        }
        if lo - 1 >= 0, tokens[lo - 1].location + tokens[lo - 1].length > location { last = lo - 1 }
        guard let f = first, let l = last, f <= l else { return nil }
        return f...l
    }

    /// The character range covering a run of tokens.
    public func characterRange(_ r: ClosedRange<Int>) -> (location: Int, length: Int) {
        let a = tokens[r.lowerBound]
        let b = tokens[r.upperBound]
        return (a.location, b.location + b.length - a.location)
    }

    // MARK: Search

    /// Every run of words matching `query`, ignoring case, accents and punctuation. Pauses are skipped.
    public func search(_ query: String) -> [ClosedRange<Int>] {
        let needle = query.split(whereSeparator: { $0.isWhitespace }).map { Self.fold(String($0)) }.filter { !$0.isEmpty }
        guard !needle.isEmpty else { return [] }
        let hay = wordTokenIds.map { Self.fold(tokens[$0].text) }
        var out: [ClosedRange<Int>] = []
        guard hay.count >= needle.count else { return [] }
        for i in 0...(hay.count - needle.count) {
            var ok = true
            for j in 0..<needle.count {
                let h = hay[i + j]
                // The last query word may be a prefix ("plan" finds "planning").
                if j == needle.count - 1 ? !h.hasPrefix(needle[j]) : h != needle[j] { ok = false; break }
            }
            if ok { out.append(wordTokenIds[i]...wordTokenIds[i + needle.count - 1]) }
        }
        return out
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }
}
