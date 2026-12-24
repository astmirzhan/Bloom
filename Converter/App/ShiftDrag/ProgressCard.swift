import AppKit
import Combine
import ConverterCore
import SwiftUI

/// What the progress card says about the jobs it follows.
struct ProgressCardState: Equatable {
    enum Phase: Equatable {
        case working(Double)
        case done([URL])
        case failed(String)
        case cancelled
    }

    var title: String
    var detail: String
    var phase: Phase

    /// One line for all the jobs dropped so far. Failures win over
    /// successes: a batch that lost a file must say so.
    @MainActor
    init(jobs: [Job]) {
        let single = jobs.count == 1 ? jobs[0] : nil
        let format = Set(jobs.map(\.converter.title)).count == 1 ? jobs.first?.converter.title : nil
        let source = single.map { $0.inputs.count == 1 ? $0.inputs[0].url.lastPathComponent : "\($0.inputs.count) files" }
            ?? "\(jobs.count) files"
        var outputs: [URL] = [], errors: [String] = []
        for job in jobs {
            if case .succeeded(let url) = job.state { outputs.append(url) }
            if case .failed(let message) = job.state { errors.append(message) }
        }
        if jobs.contains(where: \.isActive) {
            let total = jobs.map { $0.isActive ? $0.progress : 1 }.reduce(0, +)
            title = format ?? "Converting"
            detail = jobs.count == 1 ? source : "\(jobs.filter { !$0.isActive }.count) of \(jobs.count) files"
            phase = .working(total / Double(jobs.count))
        } else if let error = errors.first {
            title = jobs.count == 1 ? "Couldn’t convert" : "\(errors.count) of \(jobs.count) failed"
            detail = error
            phase = .failed(error)
        } else if !outputs.isEmpty {
            title = "Saved"
            detail = outputs.count == 1 ? outputs[0].lastPathComponent : "\(outputs.count) files"
            phase = .done(outputs)
        } else {
            title = "Cancelled"
            detail = source
            phase = .cancelled
        }
    }
}

/// A small card where the files were dropped: progress with a cancel
/// button, then the result. Goes away by itself, unless the pointer is on it.
@MainActor
final class ProgressCardController {
    @MainActor
    final class Model: ObservableObject {
        @Published var state: ProgressCardState?
        @Published var isPresented = false
        var isHovered = false
    }

    static let size = CGSize(width: 272, height: 66)
    /// Room round the card for its shadow.
    static let inset: CGFloat = 24

    let model = Model()
    private(set) var jobs: [Job] = []
    private let queue: JobQueue
    private var panel: NSPanel?
    private var subscriptions: Set<AnyCancellable> = []
    private var hideTask: Task<Void, Never>?

    init(queue: JobQueue) {
        self.queue = queue
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    func show(_ added: [Job], near point: CGPoint) {
        guard !added.isEmpty else { return }
        hideTask?.cancel()
        // A second drop while the first is still running joins its card.
        jobs = jobs.filter(\.isActive) + added
        subscriptions = []
        for job in jobs {
            // objectWillChange fires before the change; read it next turn.
            job.objectWillChange.receive(on: DispatchQueue.main)
                .sink { [weak self] in MainActor.assumeIsolated { self?.refresh() } }
                .store(in: &subscriptions)
        }
        let panel = panel ?? makePanel()
        self.panel = panel
        panel.setFrame(Self.frame(near: point, in: NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) }?.visibleFrame
                                  ?? NSScreen.main?.visibleFrame ?? .zero), display: false)
        refresh()
        panel.orderFrontRegardless()
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.model.isPresented = true } }
    }

    func hide() {
        hideTask?.cancel()
        model.isPresented = false
        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled, let self else { return }
            self.panel?.orderOut(nil)
            self.subscriptions = []
            self.jobs = []
        }
    }

    /// Centred on `point`, nudged to stay on screen, shadow margin included.
    static func frame(near point: CGPoint, in visible: CGRect) -> CGRect {
        let full = CGSize(width: size.width + 2 * inset, height: size.height + 2 * inset)
        var origin = CGPoint(x: point.x - full.width / 2, y: point.y - full.height / 2)
        if visible != .zero {
            origin.x = min(max(origin.x, visible.minX - inset + 8), visible.maxX - full.width + inset - 8)
            origin.y = min(max(origin.y, visible.minY - inset + 8), visible.maxY - full.height + inset - 8)
        }
        return CGRect(origin: origin, size: full)
    }

    private func refresh() {
        guard !jobs.isEmpty else { return }
        let state = ProgressCardState(jobs: jobs)
        guard state != model.state else { return }
        model.state = state
        hideTask?.cancel()
        switch state.phase {
        case .working: break
        case .done: hide(after: 2.4)
        case .failed: hide(after: 7)
        case .cancelled: hide(after: 0.8)
        }
    }

    private func hide(after seconds: Double) {
        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            while !Task.isCancelled, self?.model.isHovered == true {
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    private func close() {
        jobs.filter(\.isActive).forEach(queue.cancel)
        if !jobs.contains(where: \.isActive) { hide() }
    }

    private func reveal(_ urls: [URL]) {
        NSWorkspace.shared.activateFileViewerSelecting(urls)
        hide()
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.contentView = FirstClickHostingView(rootView: ProgressCardView(
            model: model, onClose: { [weak self] in self?.close() }, onReveal: { [weak self] in self?.reveal($0) }))
        return panel
    }
}

/// Buttons answer the first click though the app is never active.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct ProgressCardView: View {
    @ObservedObject var model: ProgressCardController.Model
    let onClose: () -> Void
    let onReveal: ([URL]) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let state = model.state { card(state) }
        }
        .frame(width: ProgressCardController.size.width, height: ProgressCardController.size.height)
        .onHover { model.isHovered = $0 }
        .scaleEffect(model.isPresented || reduceMotion ? 1 : 0.94)
        .opacity(model.isPresented ? 1 : 0)
        .animation(model.isPresented ? .spring(duration: 0.3, bounce: 0.15) : .easeIn(duration: 0.15), value: model.isPresented)
        .padding(ProgressCardController.inset)
    }

    private func card(_ state: ProgressCardState) -> some View {
        HStack(spacing: 12) {
            icon(state.phase)
                .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(state.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(state.detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(isFailure(state.phase) ? 2 : 1)
                    .truncationMode(.middle)
                    .help(state.detail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing(state.phase)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(CardSurface())
        .animation(.easeOut(duration: 0.18), value: state.title)
    }

    private func isFailure(_ phase: ProgressCardState.Phase) -> Bool {
        if case .failed = phase { return true }
        return false
    }

    @ViewBuilder
    private func icon(_ phase: ProgressCardState.Phase) -> some View {
        switch phase {
        case .working(let fraction):
            ZStack {
                Circle().stroke(Color.primary.opacity(0.13), lineWidth: 3.5)
                Circle().trim(from: 0, to: max(0.04, fraction))
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.2), value: fraction)
            }
            .padding(3)
            .accessibilityLabel("\(Int(fraction * 100)) percent")
        case .done:
            Image(systemName: "checkmark.circle.fill").font(.system(size: 25)).foregroundStyle(.white, .green)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill").font(.system(size: 25)).foregroundStyle(.white, .red)
        case .cancelled:
            Image(systemName: "minus.circle.fill").font(.system(size: 25)).foregroundStyle(.white, .gray)
        }
    }

    @ViewBuilder
    private func trailing(_ phase: ProgressCardState.Phase) -> some View {
        if case .done(let urls) = phase {
            Button("Show") { onReveal(urls) }
                .controlSize(.regular)
                .help("Show in Finder")
        } else {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.primary.opacity(0.09)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isFailure(phase) ? "Dismiss" : "Cancel")
        }
    }
}

private struct CardSurface: ViewModifier {
    private let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.1)))
                .shadow(color: .black.opacity(0.22), radius: 12, y: 4)
        }
    }
}
