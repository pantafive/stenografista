import AppKit

final class AboutViewController: NSObject {
    static let websiteURL = URL(string: "https://stenografista.com")!

    private(set) lazy var view: NSView = buildView()

    private func buildView() -> NSView {
        let icon = NSImageView()
        icon.image = BrandMark.image ?? NSImage(named: NSImage.applicationIconName)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 64).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 64).isActive = true

        let nameLabel = NSTextField(labelWithString: "Stenografista")
        nameLabel.font = NSFont.systemFont(ofSize: 22, weight: .semibold)
        nameLabel.textColor = BrandColors.accent

        let versionLabel = NSTextField(labelWithString: "Version \(appVersion) (\(buildInfo))")
        versionLabel.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        versionLabel.textColor = .secondaryLabelColor

        let taglineLabel = NSTextField(labelWithString: "Private meeting notes, powered by on-device AI")
        taglineLabel.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        taglineLabel.textColor = .secondaryLabelColor

        let websiteAddress = Self.websiteURL.formatted(.url.scheme(.never))
        let websiteButton = NSButton(title: websiteAddress, target: self, action: #selector(openWebsite))
        websiteButton.bezelStyle = .inline
        websiteButton.isBordered = false
        websiteButton.attributedTitle = NSAttributedString(string: websiteAddress, attributes: [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: NSColor.linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ])

        let identity = NSStackView(views: [icon, nameLabel, versionLabel, taglineLabel, websiteButton])
        identity.orientation = .vertical
        identity.alignment = .centerX
        identity.spacing = 6
        identity.setCustomSpacing(Spacing.medium, after: icon)

        let separator = NSBox()
        separator.boxType = .separator

        let ackHeader = NSTextField(labelWithString: "Open Source Acknowledgments")
        ackHeader.font = NSFont.systemFont(ofSize: 13, weight: .semibold)

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        scrollView.drawsBackground = true

        let textView = ColumnTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.drawsBackground = false
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.textStorage?.setAttributedString(buildAcknowledgmentsText())
        scrollView.documentView = textView

        let stack = NSStackView(views: [identity, separator, ackHeader, scrollView])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Spacing.medium
        stack.edgeInsets = NSEdgeInsets(top: Spacing.xxlarge, left: Spacing.xxlarge, bottom: Spacing.xxlarge, right: Spacing.xxlarge)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for row in [identity, separator, scrollView] as [NSView] {
            row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -Spacing.xxlarge * 2).isActive = true
        }

        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])
        return content
    }

    // MARK: - Acknowledgments content

    private func buildAcknowledgmentsText() -> NSAttributedString {
        let result = NSMutableAttributedString()

        let titleFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let bodyFont = NSFont.systemFont(ofSize: 11, weight: .regular)
        let labelFont = NSFont.systemFont(ofSize: 11, weight: .regular)
        let linkFont = NSFont.systemFont(ofSize: 11, weight: .regular)

        let titleColor = NSColor.labelColor
        let bodyColor = NSColor.secondaryLabelColor
        let badgeColor = NSColor.tertiaryLabelColor

        func append(title: String, badge: String) {
            result.append(NSAttributedString(
                string: title,
                attributes: [.font: titleFont, .foregroundColor: titleColor]
            ))
            result.append(NSAttributedString(
                string: "  \(badge)",
                attributes: [.font: labelFont, .foregroundColor: badgeColor]
            ))
            result.append(NSAttributedString(string: "\n"))
        }

        func appendBody(_ text: String) {
            result.append(NSAttributedString(
                string: text,
                attributes: [.font: bodyFont, .foregroundColor: bodyColor]
            ))
        }

        func appendLink(_ urlString: String) {
            result.append(NSAttributedString(string: "\n"))
            result.append(NSAttributedString(
                string: urlString,
                attributes: [
                    .font: linkFont,
                    .foregroundColor: NSColor.linkColor,
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                    .link: urlString
                ]
            ))
        }

        append(title: "OpenAI Whisper", badge: "MIT")
        appendBody("Copyright (c) 2022 OpenAI")

        result.append(NSAttributedString(string: "\n\n"))
        append(title: "WhisperKit", badge: "MIT")
        appendBody("Copyright (c) 2024 Argmax, Inc.")

        result.append(NSAttributedString(string: "\n\n"))
        append(title: "MLX Swift", badge: "MIT")
        appendBody("Copyright (c) 2024 Apple Inc.")

        let mitText = """

Permission is hereby granted, free of charge, to any person obtaining a copy \
of this software and associated documentation files (the "Software"), to deal \
in the Software without restriction, including without limitation the rights \
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell \
copies of the Software, and to permit persons to whom the Software is \
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in \
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR \
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, \
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE \
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER \
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING \
FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS \
IN THE SOFTWARE.
"""
        appendBody(mitText)

        result.append(NSAttributedString(string: "\n\n"))
        append(title: "Qwen 3.5", badge: "Apache 2.0")
        appendBody("Copyright (c) Alibaba Cloud.\n")
        appendBody(
            "Licensed under the Apache License, Version 2.0 (the \"License\"); "
                + "you may not use this file except in compliance with the License. "
                + "You may obtain a copy of the License at "
                + "http://www.apache.org/licenses/LICENSE-2.0"
        )

        result.append(NSAttributedString(string: "\n\n"))
        append(title: "Gemma 4", badge: "Apache 2.0")
        appendBody("Copyright (c) Google LLC.\n")
        appendBody(
            "Licensed under the Apache License, Version 2.0 (the \"License\"); "
                + "you may not use this file except in compliance with the License. "
                + "You may obtain a copy of the License at "
                + "http://www.apache.org/licenses/LICENSE-2.0"
        )

        result.append(NSAttributedString(string: "\n\n"))
        append(title: "NVIDIA Parakeet", badge: "CC-BY-4.0")
        appendBody("Speech recognition powered by NVIDIA Parakeet, licensed under Creative Commons Attribution 4.0 International.")
        appendLink("https://creativecommons.org/licenses/by/4.0/")

        result.append(NSAttributedString(string: "\n\n"))
        append(title: "NVIDIA Nemotron 3 Diarization", badge: "OpenMDW 1.1")
        appendBody("Speaker diarization powered by NVIDIA Nemotron 3 Diarization, licensed under the OpenMDW License 1.1.")
        appendLink("https://huggingface.co/nvidia/Nemotron-3-Diarization")

        return result
    }

    // MARK: - Actions

    @objc private func openWebsite() {
        NSWorkspace.shared.open(Self.websiteURL)
    }
}
