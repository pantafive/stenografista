import AppKit

struct TranscriptBlock: Equatable {
    let range: NSRange
    let start: Double
}

struct DetailContent {
    let text: NSAttributedString
    let anchors: [String: NSRange]
    let blocks: [TranscriptBlock]
    let maxWidth: CGFloat

    init(text: NSAttributedString, anchors: [String: NSRange] = [:], blocks: [TranscriptBlock] = [],
         maxWidth: CGFloat = DetailText.proseWidth) {
        self.text = text
        self.anchors = anchors
        self.blocks = blocks
        self.maxWidth = maxWidth
    }
}

enum DetailText {
    static let proseWidth: CGFloat = 640
    static let transcriptWidth: CGFloat = 700
    static let speakerScheme = "speaker"
    static let timeScheme = "time"

    static func message(_ text: String) -> DetailContent {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.paragraphSpacingBefore = 24
        style.lineSpacing = 3
        return DetailContent(text: NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.tertiaryLabelColor, .paragraphStyle: style
        ]))
    }

    static func summary(_ markdown: String) -> DetailContent {
        let output = NSMutableAttributedString()
        var code: [String]?
        for line in markdown.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if let lines = code {
                    append(lines.joined(separator: "\n"), style: .code, to: output)
                    code = nil
                } else {
                    code = []
                }
                continue
            }
            if code != nil {
                code?.append(line)
                continue
            }
            guard !trimmed.isEmpty else { continue }
            append(trimmed, style: Block(trimmed), to: output)
        }
        if let lines = code, !lines.isEmpty { append(lines.joined(separator: "\n"), style: .code, to: output) }
        trimTrailingNewline(output)
        return DetailContent(text: output)
    }

    static func transcript(
        _ segments: [TranscriptSegment], names: [String: String]?, colors: [String: String]?
    ) -> DetailContent {
        guard !segments.isEmpty else { return message("Transcript is empty.") }
        let output = NSMutableAttributedString()
        var anchors: [String: NSRange] = [:]
        var blocks: [TranscriptBlock] = []
        var order: [String] = []
        for segment in segments {
            let label = SRTParser.normalizeSpeakerLabel(segment.speaker)
            if !order.contains(label) { order.append(label) }
            let human = Summarizer.humanReadableLabel(segment.speaker)
            let name = names?[human]
            let start = output.length
            output.append(speakerLine(
                label: label, name: name ?? voiceLabel(label), tag: tag(label: label, named: name != nil),
                color: speakerColor(hex: colors?[human], index: order.firstIndex(of: label) ?? 0), start: segment.startTime))
            output.append(NSAttributedString(string: segment.text + "\n", attributes: utteranceAttributes))
            let block = NSRange(location: start, length: output.length - start)
            if anchors[label] == nil { anchors[label] = block }
            blocks.append(TranscriptBlock(range: block, start: segment.startTime))
        }
        trimTrailingNewline(output)
        return DetailContent(text: output, anchors: anchors, blocks: blocks, maxWidth: transcriptWidth)
    }

    static func blockIndex(at time: Double, in blocks: [TranscriptBlock]) -> Int? {
        guard !blocks.isEmpty else { return nil }
        return blocks.lastIndex { $0.start <= time + 0.05 } ?? 0
    }

    static func blockIndex(containing location: Int, in blocks: [TranscriptBlock]) -> Int? {
        guard !blocks.isEmpty else { return nil }
        return blocks.lastIndex { $0.range.location <= location } ?? 0
    }

    static func centerOffset(
        blockTop: CGFloat, blockHeight: CGFloat, documentHeight: CGFloat, visibleHeight: CGFloat, bottomInset: CGFloat = 0
    ) -> CGFloat {
        let shown = visibleHeight - bottomInset
        let target = blockHeight > shown - 2 * jumpInset
            ? blockTop - jumpInset
            : blockTop + blockHeight / 2 - shown / 2
        return min(max(target, 0), max(0, documentHeight + bottomInset - visibleHeight))
    }

    static let jumpInset: CGFloat = 20

    static func jumpOffset(
        lineTop: CGFloat, inset: CGFloat, documentHeight: CGFloat, visibleHeight: CGFloat,
        topInset: CGFloat = 0, bottomInset: CGFloat = 0
    ) -> CGFloat {
        let lowest = -topInset
        let highest = max(lowest, documentHeight + bottomInset - visibleHeight)
        return min(max(lineTop - inset, lowest), highest)
    }

    static func voiceLabel(_ label: String) -> String {
        let human = Summarizer.humanReadableLabel(SRTParser.normalizeSpeakerLabel(label))
        return human.hasPrefix("Speaker ") ? "Voice " + human.dropFirst("Speaker ".count) : human
    }

    static func timeText(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, total % 60) : String(format: "%d:%02d", minutes, total % 60)
    }

    static func speakerColor(hex: String?, index: Int) -> NSColor {
        BrandColors.speakerColor(hex, index: index)
    }

    static func link(scheme: String, _ value: String) -> URL? {
        URL(string: scheme + ":" + (value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))
    }

    private static func tag(label: String, named: Bool) -> String? {
        if label == "You" { return "You" }
        return named ? nil : "unnamed"
    }

    private static func speakerLine(label: String, name: String, tag: String?, color: NSColor, start: Double) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.tabStops = [NSTextTab(textAlignment: .right, location: 44), NSTextTab(textAlignment: .left, location: 56)]
        style.headIndent = 56
        style.paragraphSpacing = 2
        let line = NSMutableAttributedString(string: "\t", attributes: [.paragraphStyle: style, .font: NSFont.systemFont(ofSize: 13)])
        var time: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.tertiaryLabelColor,
            .paragraphStyle: style, .baselineOffset: 1
        ]
        time[.link] = link(scheme: timeScheme, String(start))
        line.append(NSAttributedString(string: timeText(start), attributes: time))
        line.append(NSAttributedString(string: "\t", attributes: [.paragraphStyle: style]))
        line.append(NSAttributedString(string: "\u{25CF} ", attributes: [
            .font: NSFont.systemFont(ofSize: 9), .foregroundColor: color, .paragraphStyle: style, .baselineOffset: 1.5
        ]))
        var speaker: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.labelColor, .paragraphStyle: style
        ]
        speaker[.link] = link(scheme: speakerScheme, label)
        line.append(NSAttributedString(string: name, attributes: speaker))
        if let tag {
            line.append(NSAttributedString(string: "  " + tag, attributes: [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.tertiaryLabelColor, .paragraphStyle: style
            ]))
        }
        line.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: style]))
        return line
    }

    private static let utteranceAttributes: [NSAttributedString.Key: Any] = {
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = 56
        style.headIndent = 56
        style.lineSpacing = 5
        style.paragraphSpacing = 14
        return [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.labelColor, .paragraphStyle: style]
    }()

    private enum Block {
        case heading(Int, String)
        case bullet(String)
        case numbered(String, String)
        case checkbox(Bool, String)
        case rule
        case paragraph(String)
        case code

        init(_ line: String) {
            let hashes = line.prefix { $0 == "#" }.count
            if hashes > 0, hashes <= 6, line.dropFirst(hashes).first == " " {
                self = .heading(hashes, String(line.dropFirst(hashes + 1)))
            } else if line.count >= 3, line.allSatisfy({ $0 == "-" || $0 == "*" || $0 == "_" }) {
                self = .rule
            } else if line.hasPrefix("- [ ] ") {
                self = .checkbox(false, String(line.dropFirst(6)))
            } else if line.hasPrefix("- [x] ") || line.hasPrefix("- [X] ") {
                self = .checkbox(true, String(line.dropFirst(6)))
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                self = .bullet(String(line.dropFirst(2)))
            } else if let dot = line.firstIndex(of: "."), let number = Int(line[..<dot]), number > 0,
                      line[line.index(after: dot)...].first == " " {
                self = .numbered("\(number).", String(line[line.index(dot, offsetBy: 2)...]))
            } else {
                self = .paragraph(line)
            }
        }
    }

    private static func append(_ text: String, style block: Block, to output: NSMutableAttributedString) {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 5.5
        style.paragraphSpacing = 14
        var font = NSFont.systemFont(ofSize: 14)
        var color = NSColor.labelColor
        var prefix = ""
        var body = text
        switch block {
        case .heading(let level, let content):
            font = .systemFont(ofSize: [0, 20, 17, 15, 14, 14, 14][level], weight: level <= 2 ? .bold : .semibold)
            style.paragraphSpacingBefore = output.length == 0 ? 0 : 8
            style.paragraphSpacing = 8
            body = content
        case .bullet(let content):
            prefix = "\u{2022}\t"
            indent(style, 18)
            style.paragraphSpacing = 6
            body = content
        case .numbered(let number, let content):
            prefix = number + "\t"
            indent(style, 24)
            style.paragraphSpacing = 6
            body = content
        case .checkbox(let checked, let content):
            prefix = (checked ? "\u{2611}" : "\u{2610}") + "\t"
            indent(style, 22)
            style.paragraphSpacing = 6
            color = checked ? .labelColor : .secondaryLabelColor
            body = content
        case .rule:
            body = "\u{00A0}"
            style.paragraphSpacing = 6
        case .paragraph:
            break
        case .code:
            font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            color = .secondaryLabelColor
            style.lineSpacing = 2
            indent(style, 12)
            style.firstLineHeadIndent = 12
            prefix = ""
        }
        let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: style]
        if !prefix.isEmpty {
            var marker = base
            marker[.foregroundColor] = NSColor.secondaryLabelColor
            output.append(NSAttributedString(string: prefix, attributes: marker))
        }
        if case .code = block {
            output.append(NSAttributedString(string: body, attributes: base))
        } else {
            output.append(inline(body, base: base))
        }
        output.append(NSAttributedString(string: "\n", attributes: base))
    }

    private static func indent(_ style: NSMutableParagraphStyle, _ amount: CGFloat) {
        style.tabStops = [NSTextTab(textAlignment: .left, location: amount)]
        style.headIndent = amount
    }

    static func inline(_ text: String, base: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let font = base[.font] as? NSFont ?? .systemFont(ofSize: 14)
        let pattern = "`([^`]+)`|\\*\\*(.+?)\\*\\*|(?<!\\*)\\*([^*]+?)\\*(?!\\*)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return NSAttributedString(string: text, attributes: base)
        }
        func part(_ range: NSRange) -> String { Range(range, in: text).map { String(text[$0]) } ?? "" }
        let length = text.utf16.count
        var cursor = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: length)) {
            result.append(NSAttributedString(string: part(NSRange(location: cursor, length: match.range.location - cursor)),
                                             attributes: base))
            var attributes = base
            if match.range(at: 1).location != NSNotFound {
                attributes[.font] = NSFont.monospacedSystemFont(ofSize: font.pointSize - 1, weight: .regular)
                attributes[.backgroundColor] = Palette.fill
                result.append(NSAttributedString(string: part(match.range(at: 1)), attributes: attributes))
            } else if match.range(at: 2).location != NSNotFound {
                attributes[.font] = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
                result.append(NSAttributedString(string: part(match.range(at: 2)), attributes: attributes))
            } else {
                attributes[.font] = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
                result.append(NSAttributedString(string: part(match.range(at: 3)), attributes: attributes))
            }
            cursor = match.range.location + match.range.length
        }
        result.append(NSAttributedString(string: part(NSRange(location: cursor, length: length - cursor)), attributes: base))
        return result
    }

    private static func trimTrailingNewline(_ text: NSMutableAttributedString) {
        if text.string.hasSuffix("\n") { text.deleteCharacters(in: NSRange(location: text.length - 1, length: 1)) }
    }
}

class ColumnTextView: NSTextView {
    override func resize(withOldSuperviewSize _: NSSize) {
        guard let superview else { return }
        setFrameSize(NSSize(width: superview.bounds.width, height: frame.height))
    }
}

final class DetailTextView: ColumnTextView {
    var maxTextWidth = DetailText.proseWidth {
        didSet { updateContainer() }
    }

    var header: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let header { addSubview(header) }
            updateContainer()
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateContainer()
    }

    func updateContainer() {
        let inset: CGFloat = 36
        textContainer?.containerSize = NSSize(width: min(max(100, bounds.width - inset * 2), maxTextWidth),
                                              height: .greatestFiniteMagnitude)
        guard let header else { return }
        header.frame.size.width = bounds.width
        header.layoutSubtreeIfNeeded()
        let height = header.fittingSize.height
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: height)
        if textContainerInset != NSSize(width: inset, height: height) {
            textContainerInset = NSSize(width: inset, height: height)
        }
    }
    func pulse(_ range: NSRange) {
        guard let layout = layoutManager, let container = textContainer, range.length > 0 else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            tint(range, layout: layout)
            return
        }
        displayIfNeeded()
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
        rect = rect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y).insetBy(dx: -4, dy: -2).intersection(bounds)
        guard !rect.isEmpty, let rep = bitmapImageRepForCachingDisplay(in: rect) else { return }
        cacheDisplay(in: rect, to: rep)
        let snapshot = NSImage(size: rect.size)
        snapshot.addRepresentation(rep)

        let cover = NSView(frame: rect)
        cover.wantsLayer = true
        effectiveAppearance.performAsCurrentDrawingAppearance {
            cover.layer?.backgroundColor = Palette.window.cgColor
        }
        cover.layer?.masksToBounds = false
        let text = CALayer()
        text.contents = snapshot
        text.contentsScale = rep.size.width > 0 ? CGFloat(rep.pixelsWide) / rep.size.width : 2
        text.anchorPoint = CGPoint(x: 0, y: 0.5)
        text.frame = cover.bounds
        cover.layer?.addSublayer(text)
        addSubview(cover)

        let grow = CAKeyframeAnimation(keyPath: "transform.scale")
        grow.values = [1.0, 1.08, 1.0]
        grow.keyTimes = [0, 0.4, 1]
        grow.duration = 0.6
        grow.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeInEaseOut)]
        CATransaction.begin()
        CATransaction.setCompletionBlock { cover.removeFromSuperview() }
        text.add(grow, forKey: "pulse")
        CATransaction.commit()
    }

    private func tint(_ range: NSRange, layout: NSLayoutManager) {
        layout.addTemporaryAttribute(.foregroundColor, value: Palette.accent, forCharacterRange: range)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
        }
    }
}
