import AppKit
import SwiftUI

/// The Petals style's ring and centre. Every petal is a small view of its
/// own that's compared before drawing, so moving the pointer redraws just
/// the petal it left and the one it reached, and both can animate.
struct PetalsRing: View {
    @ObservedObject var model: RadialMenuModel
    let highlight: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var geometry: RadialGeometry { model.geometry }

    var body: some View {
        ZStack {
            if model.phase == .ready {
                ring
                    .id(model.mode)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.93)))
            }
            PetalsCenter(title: centerTitle, detail: centerDetail, mode: model.mode, highlight: highlight,
                         isCancelling: model.hit == .center && model.phase == .ready,
                         radius: geometry.innerRadius)
                .equatable()
        }
        // The petals open once the files are known.
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .spring(duration: 0.26, bounce: 0.2), value: model.phase)
    }

    private var ring: some View {
        let slices = model.slices
        let icons = model.mode != .formats
        let labels = slices.map { Self.label($0) }
        let shapes = slices.indices.map { PetalShape($0, of: slices.count, geometry: geometry) }
        let size = shapes.first.map { PetalLabel.fontSize(labels, width: $0.labelWidth, icons: icons) } ?? 12
        return ZStack {
            ForEach(slices) { slice in
                Petal(shape: shapes[slice.id], label: labels[slice.id], symbol: icons ? slice.symbol : nil,
                      fontSize: size, isGroup: slice.isGroup, state: state(of: slice), highlight: highlight,
                      side: geometry.panelSide)
                    .equatable()
            }
        }
    }

    private func state(of slice: RadialMenuModel.Slice) -> Petal.State {
        let isHit = model.hit == .slice(slice.id)
        if slice.isGroup { return isHit || model.openGroup == slice.id ? .open : .resting }
        return isHit ? .chosen : .resting
    }

    /// Petals fit a word or two; these titles are longer.
    static func label(_ slice: RadialMenuModel.Slice) -> String {
        switch slice.title {
        case "Remove Background": return "Remove BG"
        case "Recognize Text": return "Get Text"
        case "Remove Metadata": return "Clean Metadata"
        default: return slice.title
        }
    }

    /// What a drop would do; else what's being dragged.
    private var centerTitle: String {
        guard model.phase == .ready, model.hit != .center, !model.slices.isEmpty else { return model.caption.title }
        switch model.hit {
        case .slice(let index) where model.slices.indices.contains(index):
            return model.slices[index].title
        case .subSlice(let index) where model.openGroupMembers.indices.contains(index):
            return model.openGroupMembers[index].title
        default:
            return model.inputs.count > 1 ? "\(model.inputs.count) files" : model.mode.title
        }
    }

    /// The dragged file's kind and size, under the title.
    private var centerDetail: String? {
        guard model.phase == .ready, model.inputs.count == 1 else { return nil }
        guard model.totalBytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: model.totalBytes, countStyle: .file)
    }
}

/// One petal and its label.
struct Petal: View, Equatable {
    enum State: Equatable {
        case resting
        /// A group the pointer is on, or whose sub-ring is open.
        case open
        /// A drop here would do this.
        case chosen
    }

    let shape: PetalShape
    let label: String
    let symbol: String?
    let fontSize: CGFloat
    let isGroup: Bool
    let state: State
    let highlight: Color
    let side: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.label == b.label && a.symbol == b.symbol && a.state == b.state && a.fontSize == b.fontSize
            && a.isGroup == b.isGroup && a.highlight == b.highlight && a.side == b.side
            && a.shape.middle == b.shape.middle && a.shape.span == b.shape.span
    }

    private var resting: Color {
        let strong = contrast == .increased
        return colorScheme == .dark ? .white.opacity(strong ? 0.26 : 0.13) : .white.opacity(strong ? 1 : 0.72)
    }

    var body: some View {
        let position = RadialGeometry.viewPoint(angle: shape.middle, radius: shape.labelRadius,
                                                center: CGPoint(x: side / 2, y: side / 2))
        ZStack {
            shape.fill(resting)
            shape.fill(highlight).opacity(state == .chosen ? 1 : state == .open ? 0.32 : 0)
            if contrast == .increased { shape.stroke(Color.primary.opacity(0.5), lineWidth: 1) }
            PetalLabel(text: label, symbol: symbol, fontSize: fontSize, isGroup: isGroup)
                .foregroundStyle(state == .chosen ? Color.white : Color.primary)
                .frame(width: shape.labelWidth)
                .position(position)
        }
        .frame(width: side, height: side)
        // The petal reaches out a little towards the pointer.
        .scaleEffect(state == .chosen && !reduceMotion ? 1.025 : 1)
        .animation(reduceMotion ? nil : .easeOut(duration: state == .resting ? 0.16 : 0.09), value: state)
    }
}

/// A petal's text: a format's extension, or a tool's icon over its name.
struct PetalLabel: View {
    let text: String
    let symbol: String?
    let fontSize: CGFloat
    let isGroup: Bool

    var body: some View {
        VStack(spacing: 4) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .medium))
                    .frame(height: 18)
            }
            Text(text + (isGroup ? " ›" : ""))
                .font(.system(size: fontSize, weight: symbol == nil ? .bold : .semibold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        }
    }

    @MainActor private static var sizes: [String: CGFloat] = [:]

    /// One type size for the whole ring, so its labels read as a set: the
    /// largest at which the longest word of every label fits its petal.
    @MainActor
    static func fontSize(_ labels: [String], width: CGFloat, icons: Bool) -> CGFloat {
        let key = "\(icons)|\(Int(width))|" + labels.joined(separator: "\u{1}")
        if let known = sizes[key] { return known }
        let words = labels.flatMap { $0.split(separator: " ").map(String.init) }
        var size: CGFloat = icons ? 11.5 : 15
        let minimum: CGFloat = icons ? 9.5 : 10.5
        while size > minimum, words.contains(where: { wordWidth($0, size: size, bold: !icons) > width }) { size -= 0.5 }
        if sizes.count > 64 { sizes.removeAll() }
        sizes[key] = size
        return size
    }

    static func wordWidth(_ word: String, size: CGFloat, bold: Bool) -> CGFloat {
        (word as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: bold ? .bold : .semibold)]).width
    }
}

/// The middle of the Petals wheel: what a drop would do, the file's size,
/// and which of the three rings is showing.
struct PetalsCenter: View, Equatable {
    let title: String
    let detail: String?
    let mode: RingMode
    let highlight: Color
    let isCancelling: Bool
    let radius: CGFloat

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.primary.opacity(isCancelling ? 0.14 : 0))
                .frame(width: 2 * radius - 6, height: 2 * radius - 6)
            VStack(spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                if let detail {
                    Text(detail)
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: 4) {
                    ForEach(RingMode.wheelOrder, id: \.self) { ring in
                        Capsule()
                            .fill(ring == mode ? highlight : Color.primary.opacity(0.22))
                            .frame(width: ring == mode ? 12 : 5, height: 5)
                    }
                }
                .padding(.top, 5)
                .animation(.easeOut(duration: 0.16), value: mode)
            }
            .frame(width: 2 * radius - 22)
        }
        .animation(.easeOut(duration: 0.12), value: isCancelling)
    }
}
