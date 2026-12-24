import SwiftUI

/// A slice of a ring with rounded corners: the selection pill and the
/// sub-ring. Angles are radians clockwise from 12 o'clock (as in
/// `RadialGeometry`); the shape is centred in its rect.
struct BandShape: Shape {
    var innerRadius: CGFloat
    var outerRadius: CGFloat
    var startAngle: Double
    var endAngle: Double
    var cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        Self.path(center: CGPoint(x: rect.midX, y: rect.midY), inner: innerRadius, outer: outerRadius,
                  from: startAngle, to: endAngle, corner: cornerRadius)
    }

    /// The band between two radii and two angles, corners rounded by up to
    /// `corner` points (less when the band is too thin or too short).
    static func path(center: CGPoint, inner: CGFloat, outer: CGFloat, from start: Double, to end: Double,
                     corner: CGFloat) -> Path {
        let point = { (angle: Double, radius: CGFloat) in
            RadialGeometry.viewPoint(angle: angle, radius: radius, center: center)
        }
        let sweep = end - start
        let c = max(0, min(corner, (outer - inner) / 2, CGFloat(sweep) * inner / 2 - 0.5))
        let outerTrim = Double(c / outer), innerTrim = Double(c / max(inner, 1))

        var path = Path()
        path.move(to: point(start + outerTrim, outer))
        addArc(&path, center: center, radius: outer, from: start + outerTrim, to: end - outerTrim)
        path.addQuadCurve(to: point(end, outer - c), control: point(end, outer))
        path.addLine(to: point(end, inner + c))
        path.addQuadCurve(to: point(end - innerTrim, inner), control: point(end, inner))
        addArc(&path, center: center, radius: inner, from: end - innerTrim, to: start + innerTrim)
        path.addQuadCurve(to: point(start, inner + c), control: point(start, inner))
        path.addLine(to: point(start, outer - c))
        path.addQuadCurve(to: point(start + outerTrim, outer), control: point(start, outer))
        path.closeSubpath()
        return path
    }

    /// Lines along an arc, one segment per 2°: smooth at these sizes.
    private static func addArc(_ path: inout Path, center: CGPoint, radius: CGFloat, from start: Double, to end: Double) {
        let steps = max(1, Int(abs(end - start) / (.pi / 90)))
        for k in 1...steps {
            let angle = start + (end - start) * Double(k) / Double(steps)
            path.addLine(to: RadialGeometry.viewPoint(angle: angle, radius: radius, center: center))
        }
    }
}

/// One petal: a slice of the ring whose sides run parallel to its
/// neighbours', so the gap between petals is the same width all the way in.
struct PetalShape: Shape {
    var innerRadius: CGFloat
    var outerRadius: CGFloat
    /// Middle of the petal, radians clockwise from 12 o'clock.
    var middle: Double
    /// Angle the slice takes up, gaps included.
    var span: Double
    var gap: CGFloat
    var outerCorner: CGFloat = 15
    var innerCorner: CGFloat = 9

    /// The petal for slice `index` of `count` inside the disc's rim.
    init(_ index: Int, of count: Int, geometry g: RadialGeometry) {
        innerRadius = g.innerRadius + 4
        outerRadius = g.outerRadius - WheelTheme.petalRim
        middle = g.centerAngle(ofSlice: index, count: count)
        span = g.span(count: count)
        gap = count > 1 ? WheelTheme.petalGap : 0
    }

    /// Where the label sits. Past halfway, where the petal is wider.
    var labelRadius: CGFloat { innerRadius + (outerRadius - innerRadius) * 0.57 }

    /// Room for a label: the narrower of the petal's width at the label
    /// and its depth, less some padding.
    var labelWidth: CGFloat {
        let across = span >= .pi ? 2 * labelRadius : 2 * labelRadius * CGFloat(sin(span / 2)) - gap
        return max(24, min(across, outerRadius - innerRadius) - 9)
    }

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        if gap == 0 {
            // A lone petal is the whole ring.
            var ring = Path()
            ring.addArc(center: center, radius: (innerRadius + outerRadius) / 2, startAngle: .zero, endAngle: .degrees(360), clockwise: false)
            return ring.strokedPath(StrokeStyle(lineWidth: outerRadius - innerRadius))
        }
        let outerHalf = span / 2 - asin(Double(gap / 2 / outerRadius))
        let innerHalf = max(0.02, span / 2 - asin(Double(gap / 2 / innerRadius)))
        let outerTrim = min(Double(outerCorner / outerRadius), outerHalf * 0.8)
        let innerTrim = min(Double(innerCorner / innerRadius), innerHalf * 0.8)
        func point(_ angle: Double, _ radius: CGFloat) -> CGPoint {
            RadialGeometry.viewPoint(angle: middle + angle, radius: radius, center: center)
        }
        func toward(_ a: CGPoint, _ b: CGPoint, _ distance: CGFloat) -> CGPoint {
            let length = max(hypot(b.x - a.x, b.y - a.y), 0.001)
            let t = min(distance / length, 0.45)
            return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }
        func arc(_ path: inout Path, _ radius: CGFloat, from start: Double, to end: Double) {
            let steps = max(1, Int(abs(end - start) / (.pi / 120)))
            for k in 1...steps { path.addLine(to: point(start + (end - start) * Double(k) / Double(steps), radius)) }
        }
        let outerStart = point(-outerHalf, outerRadius), outerEnd = point(outerHalf, outerRadius)
        let innerStart = point(-innerHalf, innerRadius), innerEnd = point(innerHalf, innerRadius)

        var path = Path()
        path.move(to: point(-outerHalf + outerTrim, outerRadius))
        arc(&path, outerRadius, from: -outerHalf + outerTrim, to: outerHalf - outerTrim)
        path.addQuadCurve(to: toward(outerEnd, innerEnd, outerCorner), control: outerEnd)
        path.addLine(to: toward(innerEnd, outerEnd, innerCorner))
        path.addQuadCurve(to: point(innerHalf - innerTrim, innerRadius), control: innerEnd)
        arc(&path, innerRadius, from: innerHalf - innerTrim, to: -innerHalf + innerTrim)
        path.addQuadCurve(to: toward(innerStart, outerStart, innerCorner), control: innerStart)
        path.addLine(to: toward(outerStart, innerStart, outerCorner))
        path.addQuadCurve(to: point(-outerHalf + outerTrim, outerRadius), control: outerStart)
        path.closeSubpath()
        return path
    }
}

extension WheelAccent {
    var color: Color { Color(red: rgb.red, green: rgb.green, blue: rgb.blue) }
}
