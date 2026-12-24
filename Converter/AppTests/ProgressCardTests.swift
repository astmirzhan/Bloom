import AppKit
import ConverterCore
import SwiftUI
import XCTest
@testable import ConverterApp

/// The card that follows a drop: what it says, where it stands, and that it
/// stays as long as there is something to see.
final class ProgressCardTests: XCTestCase {
    var folder: URL!

    override func setUpWithError() throws {
        folder = try makeTemporaryFolder("Card")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: What it says

    @MainActor
    func testFollowsOneFileFromStartToSaved() async throws {
        let queue = JobQueue(), gate = Gate()
        let jobs = queue.enqueue(GatedConverter(gate: gate), on: [try makeImage("photo.png", in: folder)])
        var state = ProgressCardState(jobs: jobs)
        XCTAssertEqual(state.title, "Gated")
        XCTAssertEqual(state.detail, "photo.png")
        guard case .working = state.phase else { return XCTFail("\(state.phase)") }

        gate.openGate()
        try await waitUntilIdle(queue)
        state = ProgressCardState(jobs: jobs)
        XCTAssertEqual(state, ProgressCardState(jobs: jobs))
        XCTAssertEqual(state.title, "Saved")
        XCTAssertEqual(state.detail, "photo.out")
        XCTAssertEqual(state.phase, .done([folder.appendingPathComponent("photo.out")]))
    }

    @MainActor
    func testCountsABatchAndAdmitsWhatFailed() async throws {
        let queue = JobQueue(maxConcurrent: 1), gate = Gate()
        let bad = queue.enqueue(FailingConverter(), on: [try makeImage("a.png", in: folder)])
        try await waitUntilIdle(queue)
        let good = queue.enqueue(GatedConverter(gate: gate), on: [try makeImage("b.png", in: folder)])
        let working = ProgressCardState(jobs: bad + good)
        XCTAssertEqual(working.title, "Converting", "two different conversions have no common name")
        XCTAssertEqual(working.detail, "1 of 2 files")

        gate.openGate()
        try await waitUntilIdle(queue)
        let finished = ProgressCardState(jobs: bad + good)
        XCTAssertEqual(finished.title, "1 of 2 failed")
        XCTAssertEqual(finished.phase, .failed("Conversion failed: simulated"))
        XCTAssertEqual(ProgressCardState(jobs: bad).title, "Couldn’t convert")
    }

    @MainActor
    func testCancelled() throws {
        let queue = JobQueue(maxConcurrent: 1), gate = Gate()
        let jobs = queue.enqueue(GatedConverter(gate: gate), on: try ["a.png", "b.png"].map { try makeImage($0, in: folder) })
        queue.cancel(jobs[1])
        XCTAssertEqual(ProgressCardState(jobs: [jobs[1]]).phase, .cancelled)
        queue.cancel(jobs[0])
    }

    // MARK: Where it stands

    @MainActor
    func testStaysOnScreen() {
        let visible = CGRect(x: 0, y: 60, width: 1440, height: 800), inset = ProgressCardController.inset
        let middle = ProgressCardController.frame(near: CGPoint(x: 700, y: 400), in: visible)
        XCTAssertEqual(middle.midX, 700, accuracy: 0.5)
        XCTAssertEqual(middle.midY, 400, accuracy: 0.5)
        for corner in [CGPoint(x: 0, y: 60), CGPoint(x: 1440, y: 60), CGPoint(x: 0, y: 860), CGPoint(x: 1440, y: 860)] {
            let card = ProgressCardController.frame(near: corner, in: visible).insetBy(dx: inset, dy: inset)
            XCTAssertTrue(visible.contains(card), "\(card) for \(corner)")
        }
    }

    // MARK: On screen

    /// Shows, joins a second drop, finishes, and leaves by itself.
    @MainActor
    func testComesAndGoes() async throws {
        let queue = JobQueue(), gate = Gate()
        let card = ProgressCardController(queue: queue)
        card.show([], near: .zero)
        XCTAssertFalse(card.isVisible, "nothing to follow")

        let first = queue.enqueue(GatedConverter(gate: gate), on: [try makeImage("a.png", in: folder)])
        card.show(first, near: CGPoint(x: 400, y: 400))
        XCTAssertTrue(card.isVisible)
        let second = queue.enqueue(GatedConverter(gate: gate), on: [try makeImage("b.png", in: folder)])
        card.show(second, near: CGPoint(x: 500, y: 400))
        XCTAssertEqual(card.jobs.map(\.id), (first + second).map(\.id))

        gate.openGate()
        try await waitUntilIdle(queue)
        try await wait(for: { card.model.state?.title == "Saved" })
        XCTAssertEqual(card.model.state?.detail, "2 files")
        XCTAssertTrue(card.isVisible, "the result stays long enough to read")
        try await wait(for: { !card.isVisible })
        XCTAssertTrue(card.jobs.isEmpty)
    }

    /// Set TEST_RUNNER_CARD_IMAGES=<folder> to see every state of the card.
    @MainActor
    func testPictures() async throws {
        guard let path = ProcessInfo.processInfo.environment["CARD_IMAGES"] else { throw XCTSkip("Set TEST_RUNNER_CARD_IMAGES to draw the card") }
        let out = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let queue = JobQueue(maxConcurrent: 1), gate = Gate()
        let input = try makeImage("Quarterly report with a long name, final version.png", in: folder)
        let failed = queue.enqueue(FailingConverter(), on: [input])
        try await waitUntilIdle(queue)
        let working = queue.enqueue(GatedConverter(gate: gate), on: [input])
        var states = [ProgressCardState(jobs: working), ProgressCardState(jobs: failed)]
        states[0].phase = .working(0.62)
        gate.openGate()
        try await waitUntilIdle(queue)
        states.append(ProgressCardState(jobs: working))

        let frame = try XCTUnwrap(NSScreen.main).visibleFrame
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let cards = VStack(spacing: 0) {
                ForEach(states.indices, id: \.self) { index in
                    let model = ProgressCardController.Model()
                    let _ = (model.state, model.isPresented) = (states[index], true)
                    ProgressCardView(model: model, onClose: {}, onReveal: { _ in })
                }
            }
            .background(LinearGradient(colors: [.orange, .pink, .indigo, .teal], startPoint: .topLeading, endPoint: .bottomTrailing))
            let view = NSHostingView(rootView: cards)
            let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: frame.midX - 160, y: frame.midY - 170), size: view.fittingSize),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.level = .floating
            window.appearance = NSAppearance(named: appearance)
            window.contentView = view
            window.orderFrontRegardless()
            defer { window.close() }
            try await Task.sleep(nanoseconds: 600_000_000)
            captureOwnWindows([window], to: out.appendingPathComponent("card-\(appearance == .aqua ? "light" : "dark").png"))
        }
    }

    @MainActor
    private func wait(for condition: () -> Bool, timeout: TimeInterval = 6) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}
