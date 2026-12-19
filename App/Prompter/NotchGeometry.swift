import AppKit

/// Where the prompter hangs on a given screen.
struct NotchGeometry: Equatable {
    /// Height of the band the prompter's top edge covers: the notch, or the menu bar on screens without one.
    var topInset: CGFloat
    /// Horizontal centre of the camera housing, in screen coordinates.
    var centerX: CGFloat
    var hasNotch: Bool
    var screenFrame: CGRect

    init(screen: NSScreen) {
        screenFrame = screen.frame
        let left = screen.auxiliaryTopLeftArea
        let right = screen.auxiliaryTopRightArea
        if screen.safeAreaInsets.top > 0, let left, let right {
            hasNotch = true
            topInset = screen.safeAreaInsets.top
            centerX = (left.maxX + right.minX) / 2
        } else {
            hasNotch = false
            topInset = 0
            centerX = screen.frame.midX
        }
    }

    /// Frame for a prompter whose text area is `bodySize`.
    func panelFrame(bodySize: CGSize) -> CGRect {
        let width = bodySize.width + (hasNotch ? Theme.Metric.earRadius * 2 : 0)
        let height = bodySize.height + topInset
        // Without a notch the prompter floats just under the menu bar instead of covering it.
        let top = hasNotch ? screenFrame.maxY : NSScreen.menuBarBottom(in: screenFrame) - 6
        return CGRect(x: (centerX - width / 2).rounded(), y: top - height, width: width, height: height)
    }
}

extension NSScreen {
    static func menuBarBottom(in frame: CGRect) -> CGFloat {
        let screen = NSScreen.screens.first { $0.frame == frame }
        return screen?.visibleFrame.maxY ?? frame.maxY
    }

    /// The built-in display if present, since that is where the camera is.
    static var prompterDefault: NSScreen? {
        screens.first { $0.safeAreaInsets.top > 0 } ?? main ?? screens.first
    }
}
