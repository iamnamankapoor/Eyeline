import AppKit
import SwiftUI

/// The prompter is a stage: black, one warm light, nothing else.
/// The library is the desk: quiet paper, system chrome.
enum Theme {
    enum Ink {
        /// Warm white. Pure white on black glares at reading sizes.
        static let primary = NSColor(srgbRed: 0.965, green: 0.949, blue: 0.918, alpha: 1)

        /// How strongly each layer of the stage is drawn. Increase Contrast lifts the dim layers.
        struct Levels: Equatable {
            var upcoming: CGFloat
            var spoken: CGFloat
            var secondary: CGFloat
            var hairline: CGFloat

            static let standard = Levels(upcoming: 0.86, spoken: 0.26, secondary: 0.55, hairline: 0.14)
            static let increased = Levels(upcoming: 1, spoken: 0.45, secondary: 0.8, hairline: 0.4)

            static func current(increasedContrast: Bool) -> Levels { increasedContrast ? .increased : .standard }
        }
    }

    /// Amber, after the phosphor of studio prompters and tally lights.
    enum Signal {
        static let amber = NSColor(srgbRed: 1.0, green: 0.71, blue: 0.22, alpha: 1)
        static let amberDim = amber.withAlphaComponent(0.7)
    }

    enum Stage {
        static let black = NSColor.black
        static let raised = NSColor(white: 0.11, alpha: 1)
    }

    enum Metric {
        static let bodyRadius: CGFloat = 20
        static let earRadius: CGFloat = 9
        static let textInset: CGFloat = 22
        /// Gap between the notch and the first line. Small, so the reading line stays near the lens.
        static let readingTop: CGFloat = 4
        /// Room for the hover controls, the card strip above them, and the status band below.
        static let chromeHeight: CGFloat = 86
        /// Always-visible band at the bottom for the status light and progress line.
        static let statusBand: CGFloat = 16
    }

    enum Motion {
        static let quick = Animation.snappy(duration: 0.18)
        static let settle = Animation.smooth(duration: 0.32)
    }
}

extension Color {
    static let ink = Color(nsColor: Theme.Ink.primary)
    static let signal = Color(nsColor: Theme.Signal.amber)
    static let stageRaised = Color(nsColor: Theme.Stage.raised)
}

/// The ink for prompter chrome, following Increase Contrast.
struct StageInk {
    let levels: Theme.Ink.Levels

    init(contrast: ColorSchemeContrast) {
        levels = .current(increasedContrast: contrast == .increased)
    }

    var secondary: Color { Color(nsColor: Theme.Ink.primary.withAlphaComponent(levels.secondary)) }
    var hairline: Color { Color(nsColor: Theme.Ink.primary.withAlphaComponent(levels.hairline)) }
}

// MARK: Prompter text

enum PrompterFontDesign: String, CaseIterable, Identifiable {
    case system, rounded, serif

    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: "System"
        case .rounded: "Rounded"
        case .serif: "Serif"
        }
    }
    fileprivate var design: NSFontDescriptor.SystemDesign {
        switch self {
        case .system: .default
        case .rounded: .rounded
        case .serif: .serif
        }
    }
}

enum PrompterLineSpacing: String, CaseIterable, Identifiable {
    case compact, standard, relaxed

    var id: String { rawValue }
    var label: String {
        switch self {
        case .compact: "Compact"
        case .standard: "Standard"
        case .relaxed: "Relaxed"
        }
    }
    var multiple: CGFloat {
        switch self {
        case .compact: 1.1
        case .standard: 1.24
        case .relaxed: 1.45
        }
    }
}

enum PrompterLetterSpacing: String, CaseIterable, Identifiable {
    case normal, wide

    var id: String { rawValue }
    var label: String {
        switch self {
        case .normal: "Normal"
        case .wide: "Wide"
        }
    }
    /// Extra space between letters, as a fraction of the text size.
    var tracking: CGFloat {
        switch self {
        case .normal: 0
        case .wide: 0.08
        }
    }
}

/// The classic prompter inks. Each one, at the upcoming-text level, reads at better than 7:1 on black.
enum PrompterTextColor: String, CaseIterable, Identifiable {
    case warmWhite, white, amber, green

    var id: String { rawValue }
    var label: String {
        switch self {
        case .warmWhite: "Warm white"
        case .white: "White"
        case .amber: "Amber"
        case .green: "Green"
        }
    }
    var color: NSColor {
        switch self {
        case .warmWhite: Theme.Ink.primary
        case .white: .white
        case .amber: Theme.Signal.amber
        case .green: NSColor(srgbRed: 0.5, green: 0.96, blue: 0.56, alpha: 1)
        }
    }

    /// WCAG contrast ratio of this ink at `alpha` over black.
    func contrastOnBlack(alpha: CGFloat) -> CGFloat {
        guard let rgb = color.usingColorSpace(.sRGB) else { return 1 }
        func linear(_ channel: CGFloat) -> CGFloat {
            let value = channel * alpha
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
        return (luminance + 0.05) / 0.05
    }
}

struct PrompterAppearance: Equatable {
    static let fontSizes: ClosedRange<CGFloat> = 14...44

    var fontSize: CGFloat = 21
    var fontDesign: PrompterFontDesign = .system
    var lineSpacing: PrompterLineSpacing = .standard
    var letterSpacing: PrompterLetterSpacing = .normal
    var textColor: PrompterTextColor = .warmWhite

    var font: NSFont { font(size: fontSize, weight: .medium) }
    var emphasisFont: NSFont { font(size: fontSize, weight: .bold) }
    var cueFont: NSFont { NSFontManager.shared.convert(font(size: fontSize * 0.82, weight: .regular), toHaveTrait: .italicFontMask) }
    var headingFont: NSFont { font(size: fontSize * 0.66, weight: .semibold) }
    var lineHeight: CGFloat { ceil(fontSize * lineSpacing.multiple * 1.19) }
    var kern: CGFloat { (fontSize * letterSpacing.tracking).rounded(.toNearestOrEven) }

    private func font(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        guard fontDesign != .system, let descriptor = base.fontDescriptor.withDesign(fontDesign.design) else { return base }
        return NSFont(descriptor: descriptor, size: size) ?? base
    }
}
