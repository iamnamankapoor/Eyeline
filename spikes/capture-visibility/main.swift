import AppKit
import ScreenCaptureKit

// Two solid-colour windows: magenta has sharingType .none, cyan is the control.
func makeWindow(x: CGFloat, color: NSColor, hidden: Bool) -> NSWindow {
    let w = NSPanel(contentRect: NSRect(x: x, y: 300, width: 240, height: 240),
                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    w.backgroundColor = color
    w.isOpaque = true
    w.level = .screenSaver
    w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    w.sharingType = hidden ? .none : .readOnly
    w.orderFrontRegardless()
    return w
}

func count(_ img: CGImage) -> (magenta: Int, cyan: Int) {
    let w = img.width, h = img.height
    var buf = [UInt8](repeating: 0, count: w * h * 4)
    let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    var m = 0, c = 0
    var i = 0
    while i < buf.count {
        let r = buf[i], g = buf[i+1], b = buf[i+2]
        if r > 200 && g < 90 && b > 200 { m += 1 }
        if r < 90 && g > 200 && b > 200 { c += 1 }
        i += 4
    }
    return (m, c)
}

final class FrameGrabber: NSObject, SCStreamOutput {
    var cont: CheckedContinuation<CGImage?, Never>?
    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let pb = sb.imageBuffer, let c = cont else { return }
        cont = nil
        let ci = CIImage(cvPixelBuffer: pb)
        c.resume(returning: CIContext().createCGImage(ci, from: ci.extent))
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let a = makeWindow(x: 200, color: NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1), hidden: true)
let b = makeWindow(x: 500, color: NSColor(srgbRed: 0, green: 1, blue: 1, alpha: 1), hidden: false)

Task {
    try? await Task.sleep(nanoseconds: 1_500_000_000)
    // 1. screencapture CLI
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    p.arguments = ["-x", "cli.png"]
    try? p.run(); p.waitUntilExit()
    if let img = NSImage(contentsOfFile: "cli.png")?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
        print("screencapture CLI:", count(img))
    } else { print("screencapture CLI: no image (exit \(p.terminationStatus))") }
    try? FileManager.default.removeItem(atPath: "cli.png")

    do {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let mine = content.windows.filter { $0.owningApplication?.processID == getpid() }
        print("SCShareableContent lists my windows:", mine.count, "(of 2)")
        guard let display = content.displays.first else { print("no display"); exit(1) }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let cfg = SCStreamConfiguration()
        cfg.width = display.width; cfg.height = display.height
        // 2. SCScreenshotManager
        let shot = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        print("SCScreenshotManager:", count(shot))
        // 2b. Other filter shapes a meeting app might build
        let byApp = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        print("Screenshot, filter by applications:", count(try await SCScreenshotManager.captureImage(contentFilter: byApp, configuration: cfg)))
        let allWindows = SCContentFilter(display: display, including: content.windows)
        print("Screenshot, filter naming every window:", count(try await SCScreenshotManager.captureImage(contentFilter: allWindows, configuration: cfg)))
        if let hiddenWin = mine.first(where: { $0.frame.origin.x < 400 }) {
            let one = SCContentFilter(desktopIndependentWindow: hiddenWin)
            do {
                print("Screenshot, hidden window targeted directly:", count(try await SCScreenshotManager.captureImage(contentFilter: one, configuration: cfg)))
            } catch { print("Screenshot, hidden window targeted directly: error:", error.localizedDescription) }
        }
        // 3. SCStream frames (first, and one after 2s)
        let grab = FrameGrabber()
        let stream = SCStream(filter: filter, configuration: cfg, delegate: nil)
        try stream.addStreamOutput(grab, type: .screen, sampleHandlerQueue: .global())
        try await stream.startCapture()
        if let f = await withCheckedContinuation({ grab.cont = $0 }) { print("SCStream first frame:", count(f)) }
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        try await stream.updateContentFilter(SCContentFilter(display: display, excludingWindows: []))
        try? await Task.sleep(nanoseconds: 500_000_000)
        if let f = await withCheckedContinuation({ grab.cont = $0 }) { print("SCStream after filter update:", count(f)) }
        try await stream.stopCapture()
    } catch { print("ScreenCaptureKit error:", error.localizedDescription) }
    exit(0)
}
DispatchQueue.main.asyncAfter(deadline: .now() + 25) { print("timeout"); exit(2) }
app.run()
