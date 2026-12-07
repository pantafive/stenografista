import AppKit

final class FollowScrollView: NSScrollView {
    var onUserScroll: (() -> Void)?

    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        onUserScroll?()
    }
}

final class TranscriptFollower {
    private let textView: DetailTextView
    private let scrollView: FollowScrollView
    private let player: AudioPlayerView
    private var blocks: [TranscriptBlock] = []
    private var current: Int?
    private var settle: DispatchWorkItem?
    private var liveScrollObserver: NSObjectProtocol?

    private static let settleDelay: TimeInterval = 0.4

    init(textView: DetailTextView, scrollView: FollowScrollView, player: AudioPlayerView) {
        self.textView = textView
        self.scrollView = scrollView
        self.player = player
        scrollView.onUserScroll = { [weak self] in self?.userScrolled() }
        liveScrollObserver = NotificationCenter.default.addObserver(
            forName: NSScrollView.didLiveScrollNotification, object: scrollView, queue: .main
        ) { [weak self] _ in self?.userScrolled() }
        player.onTimeChange = { [weak self] time in self?.playerMoved(to: time) }
    }

    deinit {
        if let liveScrollObserver { NotificationCenter.default.removeObserver(liveScrollObserver) }
    }

    private var isActive: Bool { !blocks.isEmpty && !player.isHidden }
    private var isUserScrolling: Bool { settle != nil }

    func setBlocks(_ blocks: [TranscriptBlock]) {
        settle?.cancel()
        settle = nil
        self.blocks = blocks
        current = nil
        refresh()
    }

    func refreshBlocks(_ blocks: [TranscriptBlock]) {
        self.blocks = blocks
        guard isActive, let index = current.flatMap({ $0 < blocks.count ? $0 : nil })
            ?? DetailText.blockIndex(at: player.currentTime, in: blocks) else {
            current = nil
            clearDimming()
            return
        }
        current = index
        dim(except: index)
    }

    func refresh() {
        guard isActive else {
            current = nil
            clearDimming()
            return
        }
        let time = player.currentTime
        guard let index = DetailText.blockIndex(at: time, in: blocks) else { return }
        current = index
        dim(except: index)
        if time > 0 { DispatchQueue.main.async { [weak self] in self?.center(index, animated: false) } }
    }

    func userMoved(toCharacter location: Int) {
        guard isActive, let index = DetailText.blockIndex(containing: location, in: blocks) else { return }
        select(index)
    }

    private func playerMoved(to time: TimeInterval) {
        guard isActive, !isUserScrolling, let index = DetailText.blockIndex(at: time, in: blocks),
              index != current else { return }
        current = index
        dim(except: index)
        center(index, animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    private func userScrolled() {
        guard isActive else { return }
        if let index = centeredBlock(), index != current {
            current = index
            dim(except: index)
        }
        settle?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.settle = nil
            guard let index = self.centeredBlock() else { return }
            if index == DetailText.blockIndex(at: self.player.currentTime, in: self.blocks) {
                self.current = index
                self.dim(except: index)
            } else {
                self.select(index)
            }
        }
        settle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleDelay, execute: work)
    }

    private func select(_ index: Int) {
        current = index
        dim(except: index)
        player.seek(to: blocks[index].start)
    }

    private func centeredBlock() -> Int? {
        let clip = scrollView.contentView
        let insets = scrollView.contentInsets
        let lowest = -insets.top
        let highest = max(lowest, textView.frame.height + insets.bottom - clip.bounds.height)
        if clip.bounds.minY <= lowest + 1 { return 0 }
        if clip.bounds.minY >= highest - 1 { return blocks.count - 1 }
        let middle = clip.bounds.minY + (clip.bounds.height - insets.bottom) / 2
        let point = NSPoint(x: textView.textContainerOrigin.x + 80, y: middle)
        return DetailText.blockIndex(containing: textView.characterIndexForInsertion(at: point), in: blocks)
    }

    private func center(_ index: Int, animated: Bool) {
        guard index < blocks.count, let layout = textView.layoutManager, let container = textView.textContainer else { return }
        let range = NSIntersectionRange(blocks[index].range, NSRange(location: 0, length: textView.textStorage?.length ?? 0))
        guard range.length > 0 else { return }
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
        let clip = scrollView.contentView
        let offset = DetailText.centerOffset(
            blockTop: textView.textContainerOrigin.y + rect.minY, blockHeight: rect.height,
            documentHeight: textView.frame.height, visibleHeight: clip.bounds.height,
            bottomInset: scrollView.contentInsets.bottom)
        let target = NSPoint(x: clip.bounds.origin.x, y: offset)
        guard abs(clip.bounds.minY - offset) > 0.5 else { return }
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.35
                context.allowsImplicitAnimation = true
                clip.animator().setBoundsOrigin(target)
            } completionHandler: { [weak self] in
                guard let self else { return }
                self.scrollView.reflectScrolledClipView(self.scrollView.contentView)
            }
        } else {
            clip.scroll(to: target)
            scrollView.reflectScrolledClipView(clip)
        }
    }

    private func clearDimming() {
        guard let layout = textView.layoutManager, let length = textView.textStorage?.length, length > 0 else { return }
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: length))
    }

    private func dim(except index: Int) {
        guard let layout = textView.layoutManager, let storage = textView.textStorage, storage.length > 0 else { return }
        let all = NSRange(location: 0, length: storage.length)
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
        let focus = NSIntersectionRange(blocks[index].range, all)
        let before = NSRange(location: 0, length: focus.location)
        let afterStart = focus.location + focus.length
        let after = NSRange(location: afterStart, length: storage.length - afterStart)
        for range in [before, after] where range.length > 0 {
            storage.enumerateAttribute(.foregroundColor, in: range) { value, run, _ in
                layout.addTemporaryAttribute(.foregroundColor, value: Self.dimmed(value as? NSColor), forCharacterRange: run)
            }
        }
    }

    private static func dimmed(_ color: NSColor?) -> NSColor {
        guard let color, color != .labelColor else { return .secondaryLabelColor }
        return color.type == .catalog ? .tertiaryLabelColor : color.withAlphaComponent(0.45)
    }
}
