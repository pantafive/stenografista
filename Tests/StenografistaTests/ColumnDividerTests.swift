import AppKit
@testable import Stenografista
import Testing

@MainActor
@Suite("The borders between the columns stay where they were dragged", .serialized)
struct ColumnDividerTests {
    private let library: RecordingManagerWindow
    private let window: NSWindow
    private let split: NSSplitView

    init() throws {
        let app = App(
            config: Config(transcriptionEnabled: false, summaryEnabled: false), micMonitor: MockMicMonitor(),
            factory: MockRecordingFactory(), pipeline: nil, errorReporter: MockErrorReporter()
        )
        library = RecordingManagerWindow(app: app)
        library.capturesSheets = true
        library.buildWindow(tab: .recordings, present: false)
        window = try #require(library.window)
        split = try #require(library.librarySplit?.splitView)
    }

    private var columns: [CGFloat] {
        window.contentView?.layoutSubtreeIfNeeded()
        return split.arrangedSubviews.map(\.frame.width)
    }

    private func resize(to width: CGFloat) {
        window.setFrame(NSRect(x: 0, y: 0, width: width, height: 760), display: false)
    }

    private func grabPoint(of divider: Int) throws -> CGFloat {
        let border = split.arrangedSubviews[divider].frame.maxX
        let strip = stride(from: border - 8, through: border + 8, by: 0.5).filter {
            split.hitTest(split.convert(NSPoint(x: $0, y: 300), to: split.superview)) === split
        }
        return try #require(strip.isEmpty ? nil : strip[strip.count / 2], "No place to grab border \(divider) at \(border)")
    }

    private func drag(_ divider: Int, by distance: CGFloat) throws {
        let start = try grabPoint(of: divider)
        func event(_ type: NSEvent.EventType, _ x: CGFloat) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: split.convert(NSPoint(x: x, y: 300), to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
        }
        let press = try event(.leftMouseDown, start)
        let moves = try (1...5).map { try event(.leftMouseDragged, start + distance * CGFloat($0) / 5) }
        let release = try event(.leftMouseUp, start + distance)
        var finished = false
        RunLoop.main.perform { [split] in
            for event in moves + [release] { NSApplication.shared.postEvent(event, atStart: false) }
            split.mouseDown(with: press)
            finished = true
        }
        while !finished { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 1)) }
    }

    @Test(arguments: [(1200, 400), (1500, 536), (1800, 536)] as [(CGFloat, CGFloat)])
    func untouchedColumnsKeepTheirWidths(windowWidth: CGFloat, listWidth: CGFloat) {
        for width in [windowWidth, 1100, windowWidth] { resize(to: width); _ = columns }
        library.select(.people)
        library.select(.recordings)
        #expect(columns[0] == listWidth)
        #expect(columns[2] == Metrics.inspectorWidth)
        #expect(abs(columns[1] - (windowWidth - listWidth - Metrics.inspectorWidth)) <= 2)
    }

    @Test(arguments: [1200, 1500, 1800] as [CGFloat])
    func listStaysWhereItWasDragged(windowWidth: CGFloat) throws {
        resize(to: windowWidth)
        let list = columns[0]
        try drag(0, by: 90)
        #expect(columns[0] == list + 90)
        library.select(.people)
        library.select(.recordings)
        resize(to: windowWidth + 100)
        #expect(columns[0] == list + 90)
    }

    @Test(arguments: [1200, 1300, 1500, 1800] as [CGFloat])
    func speakersStayWhereTheyWereDragged(windowWidth: CGFloat) throws {
        resize(to: windowWidth)
        let list = columns[0]
        try drag(1, by: -50)
        #expect(columns[2] > Metrics.inspectorWidth + 40)
        #expect(columns[0] == list)
    }

    @Test func personCardFitsTheNarrowestColumn() throws {
        library.select(.people)
        resize(to: 1052)
        _ = columns
        try drag(0, by: 400)
        let card = try #require(library.personDetailView)
        card.isHidden = false
        card.show(subject: [UUID()], name: "Alice", color: .systemTeal, recordings: 3, samples: 4, callNames: ["Alice A."])
        #expect(columns[1] < 400)
        #expect(card.frame.width == columns[1])
        for part in card.subviews where !part.isHidden {
            #expect(part.frame.minX >= 0)
            #expect(part.frame.maxX <= card.frame.width)
        }
    }
}
