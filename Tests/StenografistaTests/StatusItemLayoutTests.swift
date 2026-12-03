import AppKit
@testable import Stenografista
import Testing

@MainActor
@Suite("Toolbar status item layout")
struct StatusItemLayoutTests {
    private func state(_ state: App.State, appName: String? = nil, decision: AutoRecordDecision? = nil,
                       transcribing: Bool = false, queue: Int = 0) -> AppState {
        AppState(
            state: state, isMonitoring: true, isMicActive: false,
            isTranscribing: transcribing, isSummarizing: false, isMerging: false,
            progressStatus: nil, recordingConfirmed: false, transcriptionModelsReady: true,
            fileQueueCurrent: queue > 0 ? 1 : 0, fileQueueTotal: queue,
            errors: [], errorCount: 0, config: Config(),
            retryCountdownText: nil, memoryDeferredCount: 0, lastDecision: decision,
            recordingAppName: appName, isHoldingAfterMicRelease: false
        )
    }

    private func host(_ view: NSView) -> NSView {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 60))
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])
        return container
    }

    private func overflowing(_ view: NSView, in root: NSView) -> [NSView] {
        view.subviews.filter { !$0.isHidden }.flatMap { child -> [NSView] in
            let frame = child.convert(child.bounds, to: root).insetBy(dx: 0.5, dy: 0.5)
            let inside = root.bounds.contains(frame) || frame.isEmpty
            return (inside ? [] : [child]) + overflowing(child, in: root)
        }
    }

    @Test func returnsToRecordButtonAfterARecording() {
        let controller = StatusItemController(actions: nil)
        let view = controller.view
        let container = host(view)
        view.availableWidth = 320
        controller.update(state: state(.idle), consentAppName: nil, recordingStartedAt: nil)
        container.layoutSubtreeIfNeeded()
        let idleWidth = view.frame.width

        controller.update(state: state(.recording), consentAppName: nil, recordingStartedAt: Date())
        container.layoutSubtreeIfNeeded()
        #expect(view.shownActions == [.stop, .discard])

        controller.update(state: state(.stopping), consentAppName: nil, recordingStartedAt: Date())
        container.layoutSubtreeIfNeeded()
        controller.update(state: state(.idle), consentAppName: nil, recordingStartedAt: nil)
        container.layoutSubtreeIfNeeded()

        #expect(view.mode == .full)
        #expect(view.shownActions == [.recordNow])
        #expect(view.frame.height == 30)
        #expect(view.frame.width == idleWidth)
        #expect(overflowing(view, in: view).isEmpty)
    }

    @Test func recordingDropsDiscardBeforeCollapsing() {
        let controller = StatusItemController(actions: nil)
        let view = controller.view
        let container = host(view)
        controller.update(state: state(.recording, appName: "Zoom"), consentAppName: nil, recordingStartedAt: Date())
        container.layoutSubtreeIfNeeded()
        let full = view.frame.width
        #expect(view.mode == .full)

        view.availableWidth = full - 1
        container.layoutSubtreeIfNeeded()
        #expect(view.mode == .reduced)
        #expect(view.shownTitle == "Recording")
        #expect(view.shownActions == [.stop])
        #expect(view.frame.width < full)
        #expect(overflowing(view, in: view).isEmpty)

        view.availableWidth = 60
        container.layoutSubtreeIfNeeded()
        #expect(view.mode == .minimal)
        #expect(view.shownActions == [.stop])
        #expect(overflowing(view, in: view).isEmpty)
    }

    @Test func processingKeepsRecordButton() {
        let controller = StatusItemController(actions: nil)
        let view = controller.view
        let container = host(view)
        controller.update(state: state(.idle, transcribing: true), consentAppName: nil, recordingStartedAt: nil)
        container.layoutSubtreeIfNeeded()
        #expect(view.shownActions == [.recordNow])
        view.availableWidth = 60
        container.layoutSubtreeIfNeeded()
        #expect(view.shownActions == [.recordNow])
    }

    @Test func staysInNarrowToolbarWithSettings() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let controller = StatusItemController(actions: nil)
        let toolbarHost = ToolbarHost(status: controller.view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 300),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let toolbar = NSToolbar(identifier: "StatusItemLayoutTests")
        toolbar.delegate = toolbarHost
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        controller.view.hostWindow = window
        controller.view.companions = [toolbarHost.settings]
        controller.update(state: state(.idle, transcribing: true, queue: 2), consentAppName: nil, recordingStartedAt: nil)
        #expect(controller.view.window === window)
        #expect(controller.view.mode == .full)

        window.setContentSize(NSSize(width: 760, height: 300))
        controller.view.availableWidth = 10_000
        #expect(controller.view.window === window)
        #expect(controller.view.mode != .full)
        #expect(controller.view.shownActions == [.recordNow])
        #expect(toolbarHost.settings.window === window)
        window.close()
    }

    @Test func popoverKeepsItsWidthAndWrapsLongDetail() {
        let controller = StatusItemController(actions: nil)
        let decision = AutoRecordDecision(text: String(repeating: "mic held by Voice Memos, excluded app ", count: 3))
        controller.update(state: state(.idle, decision: decision), consentAppName: nil, recordingStartedAt: nil)
        let content = controller.view.popoverContent()
        content.layoutSubtreeIfNeeded()
        #expect(content.fittingSize.width == StatusItemView.popoverWidth)
        let labels = (content as? NSStackView)?.arrangedSubviews.compactMap { $0 as? NSTextField } ?? []
        #expect(labels.count == 2)
        #expect(labels.allSatisfy { $0.frame.maxX <= StatusItemView.popoverWidth })
        #expect((labels.last?.frame.height ?? 0) > 20)
    }
}

private final class ToolbarHost: NSObject, NSToolbarDelegate {
    let status: NSView
    let settings = NSButton(title: "Settings", target: nil, action: nil)

    init(status: NSView) {
        self.status = status
    }

    func toolbar(_: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar _: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        switch id.rawValue {
        case "status":
            item.view = status
            item.isBordered = false
        case "settings":
            item.view = settings
        case "tabs":
            item.view = NSSegmentedControl(labels: ["Summary", "Transcript"], trackingMode: .selectOne,
                                           target: nil, action: nil)
        default:
            item.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
            item.label = id.rawValue
        }
        return item
    }

    func toolbarDefaultItemIdentifiers(_: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, .init("tabs"), .flexibleSpace, .init("share"), .init("inspector"), .flexibleSpace,
         .init("status"), .init("settings")]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }
}
