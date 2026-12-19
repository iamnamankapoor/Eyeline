import AppKit
import SwiftUI

final class PrompterPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Owns the overlay window and drives it from the session once per display frame.
final class PrompterController: NSObject {
    let session: PrompterSession
    var onClose: (() -> Void)?
    var onOpenVoiceSettings: (() -> Void)?
    var onOpenSettings: (() -> Void)?

    private let panel: PrompterPanel
    private let content: PrompterContentView
    private let glow = VoiceGlow()
    private lazy var quickJump = QuickJumpController(session: session)
    private var displayLink: CADisplayLink?
    private var shownContentVersion = -1
    private var shownAppearance: PrompterAppearance?
    private var settings: AppSettings { session.settings }
    private var bodySize: CGSize {
        get { settings.prompterSize ?? CGSize(width: 420, height: session.appearance.lineHeight * 3.9 + Theme.Metric.statusBand) }
        set { settings.prompterSize = newValue }
    }

    init(session: PrompterSession) {
        self.session = session

        panel = PrompterPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        content = PrompterContentView(session: session)
        super.init()

        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.animationBehavior = .none
        panel.sharingType = session.settings.windowSharingType
        panel.contentView = content
        panel.setAccessibilityTitle("Eyeline prompter")

        content.onResize = { [weak self] size in self?.resize(to: size) }
        content.onClose = { [weak self] in self?.onClose?() }
        content.onOpenVoiceSettings = { [weak self] in self?.onOpenVoiceSettings?() }
        content.onOpenSettings = { [weak self] in self?.onOpenSettings?() }

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(reposition), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        center.addObserver(self, selector: #selector(reposition), name: PrompterDisplay.choiceChanged, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(reposition), name: NSWorkspace.didWakeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(reposition), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    }

    var isVisible: Bool { panel.isVisible }
    /// Where the prompter is, in screen coordinates.
    var panelFrame: CGRect { panel.frame }
    var screen: NSScreen? { panel.screen ?? PrompterDisplay.screen(in: settings).screen }

    func show() {
        reposition()
        panel.orderFrontRegardless()
        followGlow()
        if displayLink == nil {
            let link = content.displayLink(target: self, selector: #selector(frame(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
        #if DEBUG
        // With the display asleep or the screen locked the display link stops, which would freeze simulations and
        // snapshots. A slow timer keeps the prompter stepping in development builds only.
        if fallbackTimer == nil {
            fallbackTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, CACurrentMediaTime() - self.lastFrame > 0.2 else { return }
                    self.step(at: CACurrentMediaTime())
                }
            }
        }
        #endif
    }

    #if DEBUG
    private var fallbackTimer: Timer?
    #endif
    private var lastFrame: TimeInterval = 0

    func hide() {
        displayLink?.invalidate()
        displayLink = nil
        #if DEBUG
        fallbackTimer?.invalidate()
        fallbackTimer = nil
        #endif
        glow.hide()
        quickJump.close()
        panel.orderOut(nil)
    }

    /// Opens the field that finds a card by typing, hanging from the top of the prompter's text.
    func showQuickJump(query: String = "") {
        guard isVisible, let geometry = content.geometry else { return }
        let ear = geometry.hasNotch ? Theme.Metric.earRadius : 0
        let body = CGRect(x: panel.frame.minX + ear, y: panel.frame.minY, width: panel.frame.width - ear * 2, height: panel.frame.height - geometry.topInset)
        quickJump.show(below: body, hasNotch: geometry.hasNotch, sharing: panel.sharingType, query: query)
    }

    var isQuickJumpOpen: Bool { quickJump.isOpen }

    /// The display the prompter was last put on when it was chosen in Settings, to notice it going away.
    private var chosenDisplay: PrompterDisplay.Option?

    @objc private func reposition() {
        let placement = PrompterDisplay.screen(in: settings)
        if let previous = chosenDisplay, placement.chosen == nil, !PrompterDisplay.options.contains(where: { $0.id == previous.id }) {
            session.showNotice("“\(previous.name)” was disconnected, so the prompter moved here.")
        }
        chosenDisplay = placement.chosen
        guard let screen = placement.screen else { return }
        let geometry = NotchGeometry(screen: screen)
        content.geometry = geometry
        panel.setFrame(geometry.panelFrame(bodySize: bodySize), display: true)
        followGlow()
    }

    private func followGlow() {
        guard let geometry = content.geometry else { return }
        let ear = geometry.hasNotch ? Theme.Metric.earRadius : 0
        glow.window.sharingType = panel.sharingType
        glow.follow(body: panel.frame.insetBy(dx: ear, dy: 0), on: panel)
    }

    private func resize(to size: CGSize) {
        let lineHeight = session.appearance.lineHeight
        bodySize = CGSize(
            width: min(max(size.width, 280), 900).rounded(),
            height: min(max(size.height, lineHeight * 2.6), lineHeight * 14).rounded()
        )
        reposition()
    }

    @objc private func frame(_ link: CADisplayLink) {
        lastFrame = CACurrentMediaTime()
        step(at: link.timestamp)
    }

    private func step(at timestamp: TimeInterval) {
        session.tick(at: timestamp)
        let appearance = session.appearance
        if session.contentVersion != shownContentVersion || appearance != shownAppearance {
            let lineHeightChanged = appearance.lineHeight != shownAppearance?.lineHeight
            let move = session.contentVersion != shownContentVersion ? session.lastMove : nil
            shownContentVersion = session.contentVersion
            shownAppearance = appearance
            content.reloadText()
            if let move { content.animateCardChange(forward: move.forward) }
            if lineHeightChanged, settings.prompterSize != nil { resize(to: bodySize) }
        }
        if panel.sharingType != settings.windowSharingType {
            panel.sharingType = settings.windowSharingType
            glow.window.sharingType = panel.sharingType
        }
        var level = session.inputLevel
        var listening = session.voice == .listening && session.isPlaying && !session.isHovering
        #if DEBUG
        // `--glow-level 0.8` holds the glow at a level, for looking at it without speaking.
        if let index = CommandLine.arguments.firstIndex(of: "--glow-level"), let value = CommandLine.arguments.dropFirst(index + 1).first {
            listening = true
            if let forced = Float(value) {
                level = forced
            } else {
                // `--glow-level speech`: 2.9 s of syllables at 4.5 a second, then a 1.1 s pause, stepped ten times a second like real audio buffers.
                let t = (timestamp * 10).rounded(.down) / 10
                let talking = t.truncatingRemainder(dividingBy: 4) < 2.9
                level = talking ? Float(0.18 + 0.5 * (0.5 + 0.5 * sin(2 * .pi * 4.5 * t)) + 0.1 * sin(t * 37)) : 0.01
            }
        }
        #endif
        glow.update(
            level: level,
            active: listening && settings.voiceGlowEnabled,
            style: settings.voiceGlow,
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            at: timestamp
        )
        content.textView.show(position: session.position)
    }
}

/// The black shape, the text inside it, and the strip of controls along its bottom edge.
final class PrompterContentView: NSView {
    let textView = PrompterTextView(frame: .zero)
    var onResize: ((CGSize) -> Void)?
    var onClose: (() -> Void)?
    var onOpenVoiceSettings: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var geometry: NotchGeometry? { didSet { needsLayout = true } }

    private let session: PrompterSession
    private let shape = CAShapeLayer()
    /// Clips the text and controls to the same outline as the black shape.
    private let outline = CAShapeLayer()
    private var chrome: NSHostingView<PrompterChrome>!
    private var drag: (edge: Edge, start: NSPoint, size: CGSize)?

    private enum Edge { case left, right, bottom }
    private let grip: CGFloat = 7

    init(session: PrompterSession) {
        self.session = session
        super.init(frame: .zero)
        wantsLayer = true
        shape.fillColor = Theme.Stage.black.cgColor
        layer?.addSublayer(shape)
        layer?.mask = outline
        addSubview(textView)

        chrome = NSHostingView(rootView: PrompterChrome(
            session: session,
            onClose: { [weak self] in self?.onClose?() },
            onOpenVoiceSettings: { [weak self] in self?.onOpenVoiceSettings?() },
            onOpenSettings: { [weak self] in self?.onOpenSettings?() }
        ))
        addSubview(chrome)

        textView.onUserScroll = { [weak session] position in
            session?.userScrolled(to: position, at: CACurrentMediaTime())
        }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var bodyRect: CGRect {
        guard let geometry else { return bounds }
        let ear = geometry.hasNotch ? Theme.Metric.earRadius : 0
        return CGRect(x: ear, y: 0, width: bounds.width - ear * 2, height: bounds.height - geometry.topInset)
    }

    func reloadText() {
        textView.setContent(tokens: session.parsed.tokens, visible: session.visibleTokens, appearance: session.appearance, fitsCard: session.showsCards)
    }

    /// A new card rises into place when moving forward and drops into place when going back, so the speaker sees
    /// which way they went. With Reduce Motion it only fades in.
    func animateCardChange(forward: Bool) {
        guard let layer = textView.layer else { return }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        var animations: [CAAnimation] = [fade]
        if !reduceMotion {
            let slide = CABasicAnimation(keyPath: "transform.translation.y")
            // Layer coordinates run upward: a card that comes from below starts lower.
            slide.fromValue = forward ? -10 : 10
            slide.toValue = 0
            animations.append(slide)
        }
        let group = CAAnimationGroup()
        group.animations = animations
        group.duration = reduceMotion ? 0.16 : 0.24
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(group, forKey: "cardChange")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.frame = bounds
        shape.path = geometry?.hasNotch == true ? PrompterShape.hanging(in: bounds) : PrompterShape.floating(in: bounds)
        outline.frame = bounds
        outline.path = shape.path
        CATransaction.commit()

        let body = bodyRect
        // The bottom band belongs to the status light and progress line, so text never runs under them.
        textView.frame = CGRect(x: body.minX, y: body.minY + Theme.Metric.statusBand, width: body.width, height: body.height - Theme.Metric.statusBand)
        chrome.frame = CGRect(x: body.minX, y: body.minY, width: body.width, height: Theme.Metric.chromeHeight)
        window?.invalidateCursorRects(for: self)
    }

    override func mouseEntered(with event: NSEvent) { session.isHovering = true }
    override func mouseExited(with event: NSEvent) { session.isHovering = false }

    // MARK: Resizing by the edges

    private func edge(at point: NSPoint) -> Edge? {
        let body = bodyRect
        guard body.insetBy(dx: -2, dy: -2).contains(point) else { return nil }
        if point.y < body.minY + 4 { return .bottom }
        if point.x < body.minX + grip { return .left }
        if point.x > body.maxX - grip { return .right }
        return nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return edge(at: local) != nil ? self : super.hitTest(point)
    }

    override func resetCursorRects() {
        let body = bodyRect
        addCursorRect(CGRect(x: body.minX, y: body.minY, width: grip, height: body.height), cursor: .resizeLeftRight)
        addCursorRect(CGRect(x: body.maxX - grip, y: body.minY, width: grip, height: body.height), cursor: .resizeLeftRight)
        addCursorRect(CGRect(x: body.minX + grip, y: body.minY, width: body.width - grip * 2, height: 4), cursor: .resizeUpDown)
    }

    override func mouseDown(with event: NSEvent) {
        guard let edge = edge(at: convert(event.locationInWindow, from: nil)) else { return super.mouseDown(with: event) }
        drag = (edge, NSEvent.mouseLocation, bodyRect.size)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let now = NSEvent.mouseLocation
        var size = drag.size
        switch drag.edge {
        // The prompter stays centred on the camera, so a side drag changes both sides.
        case .left: size.width += (drag.start.x - now.x) * 2
        case .right: size.width += (now.x - drag.start.x) * 2
        case .bottom: size.height += drag.start.y - now.y
        }
        onResize?(size)
    }

    override func mouseUp(with event: NSEvent) { drag = nil }
}
