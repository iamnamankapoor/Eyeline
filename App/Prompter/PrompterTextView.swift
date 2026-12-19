import AppKit
import ScriptKit

/// Draws the script and scrolls it so the word at a given position sits on the reading line.
///
/// The reading line is the second line slot: one dimmed line of what was just said stays above it,
/// so a line never starts leaving the view while it is still being read.
final class PrompterTextView: NSView {
    var onUserScroll: ((Double) -> Void)?

    private struct Line {
        var top: CGFloat
        var bottom: CGFloat
        var firstToken: Int
        var tokenCount: Int
    }

    private let scrollView = NSScrollView()
    private let textView = NSTextView(usingTextLayoutManager: false)
    private let fade = CAGradientLayer()

    /// The appearance chosen in Settings.
    private var requestedAppearance = PrompterAppearance()
    /// What is drawn: the chosen appearance, or a slightly smaller size so a card fits without scrolling.
    private var appearanceSettings = PrompterAppearance()
    private var fitsCard = false
    /// The whole card is in view, so the text stays still and only the highlight moves.
    private(set) var isFitted = false
    private var fittedSize: CGSize = .zero
    private var ink = Ink(PrompterAppearance(), increasedContrast: false)
    /// Reduce Motion: the text moves a whole line at a time instead of gliding.
    private var movesInLineSteps = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    private var source: (tokens: [ScriptToken], visible: Range<Int>)?
    private var tokens: [ScriptToken] = []
    /// Index in the whole script of the first token shown.
    private var tokenOffset = 0
    private var tokenRanges: [NSRange] = []
    private var tokenLine: [Int] = []
    private var lines: [Line] = []
    private var spokenThrough = 0
    private var currentToken: Int?
    private var laidOutWidth: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.mask = fade
        fade.startPoint = CGPoint(x: 0.5, y: 1)
        fade.endPoint = CGPoint(x: 0.5, y: 0)

        textView.isEditable = false
        textView.isSelectable = false
        textView.drawsBackground = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityElement(false)

        scrollView.documentView = textView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.verticalScrollElasticity = .none
        // Inside a window with a toolbar (the settings preview) AppKit would otherwise inset the content under it.
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.autoresizingMask = [.width, .height]
        scrollView.frame = bounds
        addSubview(scrollView)

        NotificationCenter.default.addObserver(self, selector: #selector(userScrolled), name: NSScrollView.didLiveScrollNotification, object: scrollView)

        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("Prompter text")

        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(displayOptionsChanged), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    /// The colours of each layer of text, from the chosen ink and the Increase Contrast setting.
    private struct Ink {
        var upcoming: NSColor
        var current: NSColor
        var spoken: NSColor
        var heading: NSColor

        init(_ appearance: PrompterAppearance, increasedContrast: Bool) {
            let base = appearance.textColor.color
            let levels = Theme.Ink.Levels.current(increasedContrast: increasedContrast)
            upcoming = base.withAlphaComponent(levels.upcoming)
            current = base
            spoken = base.withAlphaComponent(levels.spoken)
            heading = base.withAlphaComponent(levels.secondary)
        }
    }

    @objc private func displayOptionsChanged() {
        movesInLineSteps = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if let source { setContent(tokens: source.tokens, visible: source.visible, appearance: requestedAppearance, fitsCard: fitsCard) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Content

    /// `fitsCard`: a card shows whole when it can, stepping the text down a little (to 85% of the chosen size) if
    /// that is what it takes. A card too long for that scrolls like a script.
    func setContent(tokens allTokens: [ScriptToken], visible: Range<Int>, appearance: PrompterAppearance, fitsCard: Bool = false) {
        source = (allTokens, visible)
        requestedAppearance = appearance
        self.fitsCard = fitsCard
        build(appearance)
        fitCard()
        needsLayout = true
    }

    private func fitCard() {
        isFitted = false
        fittedSize = bounds.size
        guard fitsCard, bounds.height > 1, let source else { return }
        let available = bounds.height - Theme.Metric.readingTop - 2
        let floor = max(PrompterAppearance.fontSizes.lowerBound, (requestedAppearance.fontSize * 0.85).rounded())
        var appearance = requestedAppearance
        while true {
            if let first = lines.first, let last = lines.last, last.bottom - first.top <= available {
                isFitted = true
                return
            }
            guard appearance.fontSize - 1 >= floor else { break }
            appearance.fontSize -= 1
            build(appearance, tokens: source.tokens, visible: source.visible)
        }
        if appearanceSettings != requestedAppearance { build(requestedAppearance) }
    }

    private func build(_ appearance: PrompterAppearance) {
        guard let source else { return }
        build(appearance, tokens: source.tokens, visible: source.visible)
    }

    private func build(_ appearance: PrompterAppearance, tokens allTokens: [ScriptToken], visible: Range<Int>) {
        appearanceSettings = appearance
        ink = Ink(appearance, increasedContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
        tokens = Array(allTokens[visible])
        tokenOffset = visible.lowerBound
        spokenThrough = 0
        currentToken = nil

        let text = NSMutableAttributedString()
        tokenRanges = []
        tokenRanges.reserveCapacity(tokens.count)

        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = appearance.lineHeight
        paragraph.maximumLineHeight = appearance.lineHeight
        paragraph.paragraphSpacing = (appearance.lineHeight * 0.3).rounded()
        paragraph.lineBreakMode = .byWordWrapping

        for (index, token) in tokens.enumerated() {
            if index > 0 {
                let previous = tokens[index - 1]
                let breaks = token.startsParagraph || (previous.kind == .heading) != (token.kind == .heading)
                text.append(NSAttributedString(string: breaks ? "\n" : " ", attributes: attributes(for: previous, paragraph: paragraph)))
            }
            let start = text.length
            text.append(NSAttributedString(string: token.text, attributes: attributes(for: token, paragraph: paragraph)))
            tokenRanges.append(NSRange(location: start, length: text.length - start))
        }

        // One line of context above the reading line, plus a paragraph gap so a heading above it is not clipped.
        textView.textContainerInset = NSSize(width: Theme.Metric.textInset, height: Theme.Metric.readingTop + appearance.lineHeight + paragraph.paragraphSpacing)
        textView.textStorage?.setAttributedString(text)
        setAccessibilityValue(text.string)
        rebuildLines()
    }

    private func attributes(for token: ScriptToken, paragraph: NSParagraphStyle) -> [NSAttributedString.Key: Any] {
        let font: NSFont
        let color: NSColor
        switch token.kind {
        case .heading:
            font = appearanceSettings.headingFont
            color = ink.heading
        case .cue:
            font = appearanceSettings.cueFont
            color = Theme.Signal.amberDim
        case .spoken:
            font = token.isEmphasized ? appearanceSettings.emphasisFont : appearanceSettings.font
            color = ink.upcoming
        }
        let natural = font.ascender - font.descender + font.leading
        return [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph,
            .kern: token.kind == .heading ? 0 : appearanceSettings.kern,
            .baselineOffset: ((appearanceSettings.lineHeight - natural) / 2).rounded(.down),
        ]
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        scrollView.frame = bounds
        if fitsCard, bounds.size != fittedSize {
            build(requestedAppearance)
            fitCard()
        } else if abs(bounds.width - laidOutWidth) > 0.5 {
            rebuildLines()
        }

        let top = appearanceSettings.lineHeight * 0.3
        // A card that fits has nothing below it to fade into.
        let bottom = isFitted ? 0 : appearanceSettings.lineHeight * 1.1
        let height = max(bounds.height, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = bounds
        fade.colors = [NSColor(white: 0, alpha: 0.25).cgColor, NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        fade.locations = [0, NSNumber(value: Double(min(top / height, 0.5))), NSNumber(value: Double(max(1 - bottom / height, 0.5))), 1]
        CATransaction.commit()
    }

    private func rebuildLines() {
        guard let layoutManager = textView.layoutManager, let container = textView.textContainer else { return }
        laidOutWidth = bounds.width
        textView.frame.size.width = bounds.width
        layoutManager.ensureLayout(for: container)

        let inset = textView.textContainerInset.height
        var fragments: [(top: CGFloat, bottom: CGFloat, characters: NSRange)] = []
        let glyphs = layoutManager.glyphRange(for: container)
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, glyphRange, _ in
            let characters = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
            fragments.append((rect.minY + inset, rect.maxY + inset, characters))
        }

        lines = []
        tokenLine = Array(repeating: 0, count: tokens.count)
        var fragmentIndex = 0
        for (index, range) in tokenRanges.enumerated() {
            while fragmentIndex < fragments.count - 1, range.location >= NSMaxRange(fragments[fragmentIndex].characters) {
                fragmentIndex += 1
            }
            guard fragmentIndex < fragments.count else { break }
            let fragment = fragments[fragmentIndex]
            if let last = lines.indices.last, lines[last].top == fragment.top {
                lines[last].tokenCount += 1
            } else {
                lines.append(Line(top: fragment.top, bottom: fragment.bottom, firstToken: index, tokenCount: 1))
            }
            tokenLine[index] = lines.count - 1
        }

        // Room below the last line so it can travel up to the reading line.
        let used = layoutManager.usedRect(for: container).height + inset
        textView.minSize = NSSize(width: 0, height: used + bounds.height)
        textView.frame.size.height = used + bounds.height
    }

    // MARK: Position

    /// Top of the reading line, in document coordinates, for a position in whole-script token units.
    private func readingY(for position: Double) -> CGFloat {
        guard !lines.isEmpty else { return textView.textContainerInset.height }
        let local = position - Double(tokenOffset)
        if local >= Double(tokens.count) { return lines[lines.count - 1].bottom }
        let clamped = max(local, 0)
        let index = Int(clamped)
        let lineIndex = tokenLine[index]
        let line = lines[lineIndex]
        if movesInLineSteps { return line.top }
        let progress = (Double(index - line.firstToken) + (clamped - Double(index))) / Double(line.tokenCount)
        let nextTop = lineIndex + 1 < lines.count ? lines[lineIndex + 1].top : line.bottom
        return line.top + (nextTop - line.top) * CGFloat(progress)
    }

    private func position(forReadingY y: CGFloat) -> Double {
        guard let first = lines.first, let last = lines.last else { return Double(tokenOffset) }
        if y <= first.top { return Double(tokenOffset) }
        if y >= last.bottom { return Double(tokenOffset + tokens.count) }
        let lineIndex = lines.lastIndex { $0.top <= y } ?? 0
        let line = lines[lineIndex]
        let nextTop = lineIndex + 1 < lines.count ? lines[lineIndex + 1].top : line.bottom
        let progress = Double((y - line.top) / max(nextTop - line.top, 1))
        return Double(tokenOffset + line.firstToken) + min(progress, 1) * Double(line.tokenCount)
    }

    func show(position: Double) {
        let inset = textView.textContainerInset.height
        let scale = window?.backingScaleFactor ?? 2
        // A card that fits sits still with its title at the top; otherwise the reading line follows the position.
        let target = isFitted ? (lines.first?.top ?? inset) - Theme.Metric.readingTop : readingY(for: position) - inset
        let y = (target * scale).rounded() / scale
        if abs(scrollView.contentView.bounds.origin.y - y) > 0.01 {
            scrollView.contentView.setBoundsOrigin(NSPoint(x: 0, y: max(y, 0)))
        }
        updateHighlight(position: position)
    }

    /// A position on the `word`th token of laid-out line `line`, for previews that need text on both sides of the reading line.
    func position(line: Int, word: Int) -> Double? {
        guard lines.indices.contains(line) else { return nil }
        return Double(tokenOffset + lines[line].firstToken + min(word, lines[line].tokenCount - 1))
    }

    @objc private func userScrolled() {
        let y = scrollView.contentView.bounds.origin.y + textView.textContainerInset.height
        onUserScroll?(position(forReadingY: y))
    }

    private func updateHighlight(position: Double) {
        guard let layoutManager = textView.layoutManager, !tokens.isEmpty else { return }
        let reached = min(max(Int(position) - tokenOffset, 0), tokens.count)

        if reached > spokenThrough {
            let range = NSUnionRange(tokenRanges[spokenThrough], tokenRanges[reached - 1])
            layoutManager.addTemporaryAttribute(.foregroundColor, value: ink.spoken, forCharacterRange: range)
            // Headings stay readable after they pass: they label what is being said now.
            for index in spokenThrough..<reached where tokens[index].kind == .heading {
                layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: tokenRanges[index])
            }
        } else if reached < spokenThrough {
            let range = NSUnionRange(tokenRanges[reached], tokenRanges[spokenThrough - 1])
            layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
        }
        spokenThrough = reached

        let current = reached < tokens.count ? reached : nil
        if current != currentToken {
            if let previous = currentToken, previous >= reached {
                layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: tokenRanges[previous])
            }
            if let current, tokens[current].kind == .spoken {
                layoutManager.addTemporaryAttribute(.foregroundColor, value: ink.current, forCharacterRange: tokenRanges[current])
            }
            currentToken = current
        }
    }
}
