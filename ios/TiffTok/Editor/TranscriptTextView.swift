import SwiftUI
import TiffTokCore
import UIKit

/// How one token looks, decided by the screen that hosts the editor.
struct TokenLook: Equatable {
    var mark: TokenMark = .kept
    /// Outside the clip (clip editor context words).
    var dimmed = false
    /// The subtitle text was changed by hand.
    var edited = false
    /// Hidden from the captions.
    var hidden = false
}

/// Things a screen can ask the text view to do.
@MainActor
final class TranscriptTextController {
    fileprivate weak var textView: UITextView?
    fileprivate var document: TranscriptDocument?

    func clearSelection() {
        guard let tv = textView else { return }
        tv.selectedRange = NSRange(location: tv.selectedRange.location, length: 0)
        tv.resignFirstResponder()
    }

    /// Scrolls so the token sits about a third of the way down.
    func scroll(to token: Int, animated: Bool = true) {
        guard let tv = textView, let doc = document, token >= 0, token < doc.tokens.count else { return }
        let t = doc.tokens[token]
        guard let start = tv.position(from: tv.beginningOfDocument, offset: t.location),
              let end = tv.position(from: start, offset: t.length),
              let range = tv.textRange(from: start, to: end) else { return }
        let rect = tv.firstRect(for: range)
        guard rect.origin.y.isFinite else { return }
        let target = max(0, min(rect.minY - tv.bounds.height / 3, tv.contentSize.height - tv.bounds.height))
        tv.setContentOffset(CGPoint(x: 0, y: target), animated: animated)
    }

    /// True when the token is on screen with some margin.
    func isVisible(_ token: Int) -> Bool {
        guard let tv = textView, let doc = document, token >= 0, token < doc.tokens.count else { return false }
        let t = doc.tokens[token]
        guard let start = tv.position(from: tv.beginningOfDocument, offset: t.location),
              let end = tv.position(from: start, offset: t.length),
              let range = tv.textRange(from: start, to: end) else { return false }
        let rect = tv.firstRect(for: range)
        let visible = tv.bounds.insetBy(dx: 0, dy: 60)
        return visible.contains(CGPoint(x: visible.midX, y: rect.midY))
    }

    /// Selects one token, as a long press would: the editor's action bar shows for it.
    func select(_ token: Int) {
        guard let tv = textView, let doc = document, token >= 0, token < doc.tokens.count else { return }
        let t = doc.tokens[token]
        if !tv.isFirstResponder { tv.becomeFirstResponder() }
        tv.selectedRange = NSRange(location: t.location, length: t.length)
    }

    func showFind() {
        guard let tv = textView else { return }
        tv.findInteraction?.presentFindNavigator(showingReplace: false)
    }
}

/// The transcript as one block of selectable text (UITextView): tap a word to jump there,
/// drag to select like any text on the phone. The text never changes after it's built;
/// cuts and the playhead only restyle ranges.
struct TranscriptTextView: UIViewRepresentable {
    let document: TranscriptDocument
    /// Bump when `look` would answer differently (a cut, a restore, an undo).
    let styleVersion: Int
    let look: (EditorToken) -> TokenLook
    let playhead: Int?
    @Binding var selection: ClosedRange<Int>?
    var controller: TranscriptTextController?
    var onTap: (Int) -> Void = { _ in }
    /// A tap on a word while there is a selection; nil leaves the text view to clear the selection.
    var onTapWhileSelected: ((Int, ClosedRange<Int>) -> Void)?
    var onUserScroll: () -> Void = {}
    var bottomInset: CGFloat = 0

    static let bodyFont: UIFont = {
        let base = UIFont.systemFont(ofSize: 18, weight: .regular)
        return UIFontMetrics(forTextStyle: .body).scaledFont(for: base)
    }()
    static let headerFont: UIFont = {
        let base = UIFont.systemFont(ofSize: 12, weight: .heavy)
        return UIFontMetrics(forTextStyle: .caption1).scaledFont(for: base)
    }()
    static let pauseFont: UIFont = {
        let base = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        return UIFontMetrics(forTextStyle: .caption1).scaledFont(for: base)
    }()

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView(usingTextLayoutManager: true)
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = true
        tv.backgroundColor = .clear
        tv.textContainerInset = UIEdgeInsets(top: 16, left: 14, bottom: 24, right: 14)
        tv.alwaysBounceVertical = true
        tv.isFindInteractionEnabled = true
        tv.tintColor = UIColor(Theme.highlight)
        tv.indicatorStyle = .white
        tv.delegate = context.coordinator
        tv.accessibilityIdentifier = "transcriptText"
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.delegate = context.coordinator
        tv.addGestureRecognizer(tap)
        controller?.textView = tv
        controller?.document = document
        context.coordinator.load(tv)
        return tv
    }

    func updateUIView(_ tv: UITextView, context: Context) {
        let c = context.coordinator
        c.parent = self
        controller?.textView = tv
        controller?.document = document
        tv.contentInset.bottom = bottomInset
        tv.verticalScrollIndicatorInsets.bottom = bottomInset
        if c.loadedText != document.text {
            c.load(tv)
            return
        }
        if c.loadedStyle != styleVersion {
            c.restyleAll(tv)
        } else if c.lit != playhead {
            c.movePlayhead(tv)
        }
        // A selection cleared from SwiftUI (after an action) clears it in the text too.
        if selection == nil, tv.selectedRange.length > 0, !c.updatingSelection {
            tv.selectedRange = NSRange(location: tv.selectedRange.location, length: 0)
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        var parent: TranscriptTextView
        var loadedText = ""
        var loadedStyle = -1
        var lit: Int?
        var updatingSelection = false

        init(_ parent: TranscriptTextView) { self.parent = parent }

        // MARK: Styling

        private var baseParagraph: NSParagraphStyle {
            let p = NSMutableParagraphStyle()
            p.lineSpacing = 6
            p.paragraphSpacing = 4
            return p
        }

        func load(_ tv: UITextView) {
            let doc = parent.document
            let s = NSMutableAttributedString(string: doc.text, attributes: [
                .font: TranscriptTextView.bodyFont,
                .foregroundColor: UIColor.white,
                .paragraphStyle: baseParagraph,
            ])
            let headerStyle = NSMutableParagraphStyle()
            headerStyle.paragraphSpacingBefore = 6
            headerStyle.paragraphSpacing = 2
            for p in doc.paragraphs where p.headerLength > 0 {
                s.addAttributes([
                    .font: TranscriptTextView.headerFont,
                    .foregroundColor: UIColor(Theme.highlight),
                    .kern: 1.2,
                    .paragraphStyle: headerStyle,
                ], range: NSRange(location: p.headerLocation, length: p.headerLength))
            }
            for t in doc.tokens { apply(t, to: s, lit: false) }
            if let p = parent.playhead, p < doc.tokens.count { apply(doc.tokens[p], to: s, lit: true) }
            tv.attributedText = s
            loadedText = doc.text
            loadedStyle = parent.styleVersion
            lit = parent.playhead
        }

        func restyleAll(_ tv: UITextView) {
            let storage = tv.textStorage
            let doc = parent.document
            let selected = tv.selectedRange
            storage.beginEditing()
            for t in doc.tokens { apply(t, to: storage, lit: false) }
            if let p = parent.playhead, p < doc.tokens.count { apply(doc.tokens[p], to: storage, lit: true) }
            storage.endEditing()
            if selected.length > 0 { tv.selectedRange = selected }
            loadedStyle = parent.styleVersion
            lit = parent.playhead
        }

        func movePlayhead(_ tv: UITextView) {
            let storage = tv.textStorage
            let doc = parent.document
            storage.beginEditing()
            if let old = lit, old < doc.tokens.count { apply(doc.tokens[old], to: storage, lit: false) }
            if let p = parent.playhead, p < doc.tokens.count { apply(doc.tokens[p], to: storage, lit: true) }
            storage.endEditing()
            lit = parent.playhead
        }

        private func apply(_ t: EditorToken, to s: NSMutableAttributedString, lit: Bool) {
            let range = NSRange(location: t.location, length: t.length)
            let look = parent.look(t)
            var attrs: [NSAttributedString.Key: Any] = [:]
            let isPause = t.kind == .pause
            attrs[.font] = isPause ? TranscriptTextView.pauseFont : TranscriptTextView.bodyFont
            var color: UIColor = isPause ? UIColor(Theme.highlight).withAlphaComponent(0.9) : .white
            var background: UIColor = .clear
            switch look.mark {
            case .kept: break
            case .cut:
                color = UIColor.white.withAlphaComponent(0.32)
                background = UIColor.systemRed.withAlphaComponent(0.13)
            case .restored:
                background = UIColor.systemGreen.withAlphaComponent(0.16)
            }
            if look.dimmed { color = UIColor.white.withAlphaComponent(0.34) }
            if look.edited { background = UIColor(Theme.highlight).withAlphaComponent(0.32) }
            if lit {
                background = UIColor(Theme.purple)
                color = .white
            }
            attrs[.foregroundColor] = color
            attrs[.backgroundColor] = background
            s.removeAttribute(.strikethroughStyle, range: range)
            if look.mark == .cut || look.hidden {
                attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                attrs[.strikethroughColor] = look.hidden ? UIColor.white.withAlphaComponent(0.6) : UIColor.systemRed.withAlphaComponent(0.85)
            }
            s.addAttributes(attrs, range: range)
        }

        // MARK: Input

        @objc func tapped(_ g: UITapGestureRecognizer) {
            guard let tv = g.view as? UITextView else { return }
            let point = g.location(in: tv)
            guard let pos = tv.closestPosition(to: point) else { return }
            let offset = tv.offset(from: tv.beginningOfDocument, to: pos)
            // closestPosition lands between characters; try the character before too.
            guard let i = parent.document.token(atCharacter: offset) ?? parent.document.token(atCharacter: max(0, offset - 1)) else { return }
            // With a selection, the text view's own tap handling clears it. This tap also fires when a
            // long press that just selected a word ends, so a tap inside the selection never touches it.
            let r = tv.selectedRange
            if r.length > 0 {
                guard let selected = parent.document.tokens(inCharacters: r.location, length: r.length),
                      !selected.contains(i) else { return }
                parent.onTapWhileSelected?(i, selected)
                return
            }
            parent.onTap(i)
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }

        func textViewDidChangeSelection(_ tv: UITextView) {
            let r = tv.selectedRange
            let mapped: ClosedRange<Int>? = r.length > 0 ? parent.document.tokens(inCharacters: r.location, length: r.length) : nil
            guard mapped != parent.selection else { return }
            updatingSelection = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.parent.selection = mapped
                self.updatingSelection = false
            }
        }

        /// The editor's own bar carries the actions; keep the system menu out of the way of the text.
        func textView(_ tv: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            UIMenu(children: [])
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            parent.onUserScroll()
        }
    }
}
