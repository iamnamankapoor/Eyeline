import AppKit
import QuartzCore

/// The colour of the light under the prompter while the speaker talks.
enum VoiceGlowStyle: String, CaseIterable, Identifiable {
    case ember
    case aurora
    case moonlight

    var id: String { rawValue }
    var label: String {
        switch self {
        case .ember: "Ember"
        case .aurora: "Aurora"
        case .moonlight: "Moonlight"
        }
    }

    /// One hue per style: a soft outer tone, the body of the light, and a paler edge.
    fileprivate struct Palette {
        var halo: NSColor
        var body: NSColor
        var edge: NSColor
    }

    /// A sample of the style, for menus.
    var swatch: NSColor { palette.body }

    fileprivate var palette: Palette {
        func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }
        switch self {
        case .ember: return Palette(halo: rgb(1.00, 0.45, 0.10), body: rgb(1.00, 0.62, 0.16), edge: rgb(1.00, 0.84, 0.56))
        case .aurora: return Palette(halo: rgb(0.20, 0.26, 1.00), body: rgb(0.30, 0.42, 1.00), edge: rgb(0.70, 0.80, 1.00))
        case .moonlight: return Palette(halo: rgb(0.62, 0.68, 0.84), body: rgb(0.84, 0.88, 0.98), edge: rgb(1.00, 1.00, 1.00))
        }
    }
}

/// A click-through window that sits behind the prompter and draws the glow.
///
/// The glow is a thin crescent of light along the prompter's bottom edge, like a lamp behind it.
/// It answers one question at a glance: can the prompter hear me. It brightens over a phrase and
/// fades in a pause. It does not follow syllables: a first version did, changed direction about six
/// times a second, and read as a flicker.
final class VoiceGlow {
    let window: NSPanel

    private let root = CALayer()
    private let halo = CAGradientLayer()
    private let body = CAGradientLayer()
    private let edge = CAGradientLayer()

    private var style: VoiceGlowStyle?
    private var panelWidth: CGFloat = 0
    private var anchor = CGPoint.zero

    /// Loudness followed over a phrase, then smoothed again so the ten-per-second steps of the audio buffers do not show.
    private var phrase: CGFloat = 0
    private var shown: CGFloat = 0
    private var lastTime: TimeInterval?

    /// How far the glow window reaches beyond the prompter, and how far it tucks up behind it.
    private let reach = CGSize(width: 40, height: 80)
    private let tuck: CGFloat = 40

    init() {
        window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary]
        window.animationBehavior = .none
        window.hidesOnDeactivate = false
        window.setAccessibilityElement(false)

        let view = NSView()
        view.wantsLayer = true
        view.layer = root
        window.contentView = view

        for layer in [halo, body, edge] {
            layer.type = .radial
            layer.startPoint = CGPoint(x: 0.5, y: 0.5)
            layer.endPoint = CGPoint(x: 1, y: 1)
            layer.opacity = 0
            root.addSublayer(layer)
        }
    }

    /// Places the glow around the prompter's bottom edge. `body` is the black shape's frame in screen coordinates.
    func follow(body: CGRect, on parent: NSWindow) {
        let frame = CGRect(x: body.minX - reach.width, y: body.minY - reach.height, width: body.width + reach.width * 2, height: reach.height + tuck)
        if window.frame != frame { window.setFrame(frame, display: false) }
        anchor = CGPoint(x: frame.width / 2, y: reach.height)
        if panelWidth != body.width {
            panelWidth = body.width
            layoutLayers()
        }
        if window.parent == nil, parent.isVisible {
            parent.addChildWindow(window, ordered: .below)
        }
    }

    func hide() {
        window.parent?.removeChildWindow(window)
        window.orderOut(nil)
        phrase = 0
        shown = 0
        lastTime = nil
    }

    private func layoutLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Everything stays narrower than the prompter and within about 30 points of its edge.
        halo.bounds = CGRect(x: 0, y: 0, width: panelWidth * 0.96, height: 120)
        body.bounds = CGRect(x: 0, y: 0, width: panelWidth * 0.84, height: 56)
        edge.bounds = CGRect(x: 0, y: 0, width: panelWidth * 0.66, height: 16)
        CATransaction.commit()
    }

    private func apply(_ style: VoiceGlowStyle) {
        let palette = style.palette
        halo.colors = Self.falloff(palette.halo, sharpness: 3.4)
        body.colors = Self.falloff(palette.body, sharpness: 3.4)
        edge.colors = Self.falloff(palette.edge, sharpness: 3.0)
        let stops = (0..<Self.stopCount).map { NSNumber(value: Double($0) / Double(Self.stopCount - 1)) }
        for layer in [halo, body, edge] { layer.locations = stops }
    }

    private static let stopCount = 24

    /// A Gaussian falloff. Linear two-stop gradients show a visible edge; this fades the way blurred light does.
    private static func falloff(_ color: NSColor, sharpness: Double) -> [CGColor] {
        let floor = exp(-sharpness)
        return (0..<stopCount).map { index in
            let t = Double(index) / Double(stopCount - 1)
            let alpha = (exp(-sharpness * t * t) - floor) / (1 - floor)
            return color.withAlphaComponent(alpha).cgColor
        }
    }

    /// Call once per display frame. `level` is the input level 0...1; `active` is whether the prompter is listening.
    func update(level: Float, active: Bool, style newStyle: VoiceGlowStyle, reduceMotion: Bool, at time: TimeInterval) {
        if newStyle != style {
            style = newStyle
            apply(newStyle)
        }
        let elapsed = CGFloat(min(time - (lastTime ?? time), 1.0 / 20))
        lastTime = time

        // Loudness is perceived roughly logarithmically, so quiet speech still lights the glow. Room noise does not.
        let heard = CGFloat(min(max(level, 0), 1))
        let target: CGFloat = active && heard > 0.03 ? pow(heard, 0.55) : 0

        // Up in about a fifth of a second, so it answers the first word. Down over most of a second, so it
        // holds through the gaps between words and only fades in a real pause.
        phrase += (target - phrase) * min(elapsed / (target > phrase ? 0.18 : 0.9), 1)
        shown += (phrase - shown) * min(elapsed / 0.12, 1)
        let x = min(max(shown, 0), 1)

        // A slow swell, one cycle in about five seconds, keeps a long sentence from looking frozen.
        let swell = reduceMotion ? 1 : 1 + 0.05 * CGFloat(sin(time * 1.2))

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Brightness carries the level. Size barely changes, so nothing appears to pump.
        place(halo, dy: 10, scale: (0.9 + 0.1 * x) * swell, opacity: 0.34 * x)
        place(body, dy: 4, scale: (0.92 + 0.08 * x) * swell, opacity: 0.78 * x)
        place(edge, dy: 0, scale: 0.94 + 0.06 * x, opacity: 0.85 * x)
        CATransaction.commit()
    }

    private func place(_ layer: CALayer, dy: CGFloat, scale: CGFloat, opacity: CGFloat) {
        layer.position = CGPoint(x: anchor.x, y: anchor.y + dy)
        layer.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        layer.opacity = Float(min(max(opacity, 0), 1))
    }
}
