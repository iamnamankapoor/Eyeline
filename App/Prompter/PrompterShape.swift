import AppKit

enum PrompterShape {
    /// Hanging from the notch: flared "ears" at the top join the screen edge, the bottom corners are round.
    /// Coordinates are AppKit's (origin bottom-left).
    static func hanging(in bounds: CGRect) -> CGPath {
        let ear = Theme.Metric.earRadius
        let radius = min(Theme.Metric.bodyRadius, bounds.height / 2)
        let left = bounds.minX + ear
        let right = bounds.maxX - ear
        let path = CGMutablePath()
        path.move(to: CGPoint(x: bounds.minX, y: bounds.maxY))
        path.addQuadCurve(to: CGPoint(x: left, y: bounds.maxY - ear), control: CGPoint(x: left, y: bounds.maxY))
        path.addLine(to: CGPoint(x: left, y: bounds.minY + radius))
        path.addQuadCurve(to: CGPoint(x: left + radius, y: bounds.minY), control: CGPoint(x: left, y: bounds.minY))
        path.addLine(to: CGPoint(x: right - radius, y: bounds.minY))
        path.addQuadCurve(to: CGPoint(x: right, y: bounds.minY + radius), control: CGPoint(x: right, y: bounds.minY))
        path.addLine(to: CGPoint(x: right, y: bounds.maxY - ear))
        path.addQuadCurve(to: CGPoint(x: bounds.maxX, y: bounds.maxY), control: CGPoint(x: right, y: bounds.maxY))
        path.closeSubpath()
        return path
    }

    static func floating(in bounds: CGRect) -> CGPath {
        let radius = min(Theme.Metric.bodyRadius, bounds.height / 2)
        return CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }
}
