// MARK: - HTMLRenderer

public enum HTMLRenderer {
    // MARK: - Public API

    public static func render(_ raw: String) -> String {
        var output = ""
        let lines = raw.components(separatedBy: "\n")

        var inCodeBlock = false
        var codeBlockLines: [String] = []

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                if inCodeBlock {
                    let code = escapeHTML(codeBlockLines.joined(separator: "\n"))
                    output += "<pre><code>\(code)</code></pre>\n"
                    codeBlockLines = []
                    inCodeBlock = false
                } else {
                    inCodeBlock = true
                }
                continue
            }

            if inCodeBlock {
                codeBlockLines.append(line)
                continue
            }

            if trimmed.isEmpty {
                output += "<br>\n"
                continue
            }

            if trimmed.count >= 3, trimmed.allSatisfy({ $0 == "-" || $0 == "*" || $0 == "_" }) {
                output += "<hr>\n"
                continue
            }

            if let (level, content) = parseHeading(line) {
                let tag = "h\(min(level, 4))"
                output += "<\(tag)>\(applyInlineStyles(escapeHTML(content)))</\(tag)>\n"
                continue
            }

            if let (checked, content) = parseCheckbox(trimmed) {
                let cls = checked ? "checkbox checked" : "checkbox"
                let symbol = checked ? "&#9745;" : "&#9744;"
                output += "<div class=\"\(cls)\">\(symbol) \(applyInlineStyles(escapeHTML(content)))</div>\n"
                continue
            }

            if let content = parseBullet(trimmed) {
                output += "<div class=\"bullet\">\(applyInlineStyles(escapeHTML(content)))</div>\n"
                continue
            }

            if let (num, content) = parseNumberedItem(trimmed) {
                output += "<div class=\"numbered\"><span class=\"num\">\(num).</span> \(applyInlineStyles(escapeHTML(content)))</div>\n"
                continue
            }

            output += "<p>\(applyInlineStyles(escapeHTML(line)))</p>\n"
        }

        if inCodeBlock, !codeBlockLines.isEmpty {
            let code = escapeHTML(codeBlockLines.joined(separator: "\n"))
            output += "<pre><code>\(code)</code></pre>\n"
        }

        return output
    }

    // MARK: - HTML Page Wrapper

    public static func wrapInHTMLPage(_ body: String) -> String {
        """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
        :root {
            --accent: #ff4f8b;
            --green: #30d158;
            --bg: #ffffff;
            --text: #1d1d1f;
            --text-secondary: #86868b;
            --text-tertiary: #aeaeb2;
            --code-bg: #f5f5f7;
            --code-text: #6e6e73;
            --hr-color: #d2d2d7;
        }
        @media (prefers-color-scheme: dark) {
            :root {
                --accent: #ff6b9d;
                --bg: #1d1d1f;
                --text: #f5f5f7;
                --text-secondary: #a1a1a6;
                --text-tertiary: #6e6e73;
                --code-bg: #2c2c2e;
                --code-text: #a1a1a6;
                --hr-color: #48484a;
            }
        }
        * {
            margin: 0;
            padding: 0;
            box-sizing: border-box;
        }
        body {
            font-family: -apple-system, BlinkMacSystemFont, sans-serif;
            font-size: 13px;
            line-height: 1.5;
            color: var(--text);
            background: var(--bg);
            padding: 12px;
            word-wrap: break-word;
            overflow-wrap: break-word;
            overflow-x: hidden;
            -webkit-text-size-adjust: none;
        }
        h1, h2, h3, h4 {
            color: var(--accent);
            margin-top: 1em;
            margin-bottom: 0.3em;
        }
        h1:first-child, h2:first-child, h3:first-child, h4:first-child {
            margin-top: 0;
        }
        h1 { font-size: 22px; font-weight: 700; }
        h2 { font-size: 18px; font-weight: 700; }
        h3 { font-size: 15px; font-weight: 600; }
        h4 { font-size: 13px; font-weight: 600; }
        p {
            margin: 0;
            padding: 0;
        }
        br {
            display: block;
            content: "";
            margin-top: 0.3em;
        }
        code {
            font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
            font-size: 12px;
            background: var(--code-bg);
            color: var(--code-text);
            padding: 1px 4px;
            border-radius: 3px;
        }
        pre {
            background: var(--code-bg);
            padding: 8px 10px;
            border-radius: 5px;
            margin: 0.5em 0;
            overflow-x: auto;
        }
        pre code {
            background: none;
            padding: 0;
            font-size: 12px;
            color: var(--code-text);
        }
        strong { font-weight: 600; }
        em { font-style: italic; }
        hr {
            border: none;
            border-top: 1px solid var(--hr-color);
            margin: 0.8em 0;
        }
        .bullet {
            padding-left: 1.2em;
            position: relative;
            margin: 0.15em 0;
        }
        .bullet::before {
            content: "\\2022";
            color: var(--accent);
            font-weight: 700;
            position: absolute;
            left: 0;
        }
        .numbered {
            padding-left: 1.8em;
            position: relative;
            margin: 0.15em 0;
        }
        .numbered .num {
            color: var(--accent);
            font-weight: 500;
            font-variant-numeric: tabular-nums;
            position: absolute;
            left: 0;
        }
        .checkbox {
            padding-left: 1.5em;
            position: relative;
            margin: 0.15em 0;
            color: var(--text-tertiary);
        }
        .checkbox.checked {
            color: var(--text);
        }
        .checkbox.checked::first-letter {
            color: var(--green);
        }
        .voice-label {
            background: var(--code-bg); padding: 2px 6px; border-radius: 4px; font-family: -apple-system, sans-serif;
        }
        .speaker-link { color: inherit; text-decoration: none; }
        .speaker-link.voice-label { color: var(--text-secondary); }
        .speaker-link:hover, .speaker-link:focus-visible { text-decoration: underline; }
        .speaker-link { transition: opacity 120ms ease; }
        .speaker-link:active { opacity: 0.5; }
        .segment-focus { animation: speaker-focus 2s ease-out; border-radius: 4px; }
        @keyframes speaker-focus {
            0%, 35% { background-color: rgba(255, 79, 139, 0.16); box-shadow: inset 3px 0 var(--accent); }
            100% { background-color: transparent; box-shadow: inset 3px 0 transparent; }
        }
        @media (prefers-reduced-motion: reduce) {
            .speaker-link { transition: none; }
            .segment-focus { animation: none; background-color: rgba(255, 79, 139, 0.12); }
        }
        .segment { margin-bottom: 1em; }
        .segment-meta {
            font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
            font-size: 11px;
            font-weight: 500;
            color: var(--accent);
        }
        .segment-text {
            margin-top: 2px;
        }
        .meta-heading {
            color: var(--accent);
            font-size: 15px;
            font-weight: 600;
            margin-top: 1.2em;
            margin-bottom: 0.3em;
        }
        .meta-heading:first-child { margin-top: 0; }
        .meta-field {
            display: flex;
            gap: 0.5em;
            margin: 0.15em 0;
            font-size: 12px;
        }
        .meta-label {
            color: var(--text-secondary);
            font-weight: 500;
            flex-shrink: 0;
        }
        .meta-value {
            color: var(--text);
        }
        .empty-state {
            color: var(--text-tertiary);
            text-align: center;
            padding-top: 2em;
            white-space: pre-line;
        }
        </style>
        </head>
        <body>
        <script>
        document.addEventListener('contextmenu', function(e) { e.preventDefault(); });
        </script>
        \(body)
        </body>
        </html>
        """
    }

    // MARK: - Tabbed HTML Page

    public static func wrapInTabbedHTMLPage(tabs: [String], activeTab: Int) -> String {
        var panels = ""
        for (i, body) in tabs.enumerated() {
            let display = i == activeTab ? "block" : "none"
            panels += "<div id=\"tab-\(i)\" class=\"tab-panel\" style=\"display:\(display)\">\(body)</div>\n"
        }

        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
        :root {
            --accent: #ff4f8b;
            --green: #30d158;
            --bg: #ffffff;
            --text: #1d1d1f;
            --text-secondary: #86868b;
            --text-tertiary: #aeaeb2;
            --code-bg: #f5f5f7;
            --code-text: #6e6e73;
            --hr-color: #d2d2d7;
        }
        @media (prefers-color-scheme: dark) {
            :root {
                --accent: #ff6b9d;
                --bg: #1d1d1f;
                --text: #f5f5f7;
                --text-secondary: #a1a1a6;
                --text-tertiary: #6e6e73;
                --code-bg: #2c2c2e;
                --code-text: #a1a1a6;
                --hr-color: #48484a;
            }
        }
        * { margin: 0; padding: 0; box-sizing: border-box; }
        body {
            font-family: -apple-system, BlinkMacSystemFont, sans-serif;
            font-size: 13px; line-height: 1.5;
            color: var(--text); background: var(--bg);
            padding: 12px;
            word-wrap: break-word; overflow-wrap: break-word;
            overflow-x: hidden; -webkit-text-size-adjust: none;
        }
        h1, h2, h3, h4 { color: var(--accent); margin-top: 1em; margin-bottom: 0.3em; }
        h1:first-child, h2:first-child, h3:first-child, h4:first-child { margin-top: 0; }
        h1 { font-size: 22px; font-weight: 700; }
        h2 { font-size: 18px; font-weight: 700; }
        h3 { font-size: 15px; font-weight: 600; }
        h4 { font-size: 13px; font-weight: 600; }
        p { margin: 0; padding: 0; }
        br { display: block; content: ""; margin-top: 0.3em; }
        code {
            font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
            font-size: 12px; background: var(--code-bg); color: var(--code-text);
            padding: 1px 4px; border-radius: 3px;
        }
        pre { background: var(--code-bg); padding: 8px 10px; border-radius: 5px; margin: 0.5em 0; overflow-x: auto; }
        pre code { background: none; padding: 0; font-size: 12px; color: var(--code-text); }
        strong { font-weight: 600; }
        em { font-style: italic; }
        hr { border: none; border-top: 1px solid var(--hr-color); margin: 0.8em 0; }
        .bullet { padding-left: 1.2em; position: relative; margin: 0.15em 0; }
        .bullet::before { content: "\\2022"; color: var(--accent); font-weight: 700; position: absolute; left: 0; }
        .numbered { padding-left: 1.8em; position: relative; margin: 0.15em 0; }
        .numbered .num { color: var(--accent); font-weight: 500; font-variant-numeric: tabular-nums; position: absolute; left: 0; }
        .checkbox { padding-left: 1.5em; position: relative; margin: 0.15em 0; color: var(--text-tertiary); }
        .checkbox.checked { color: var(--text); }
        .checkbox.checked::first-letter { color: var(--green); }
        .segment { margin-bottom: 1em; }
        .segment-meta {
            font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
            font-size: 11px; font-weight: 500; color: var(--accent);
        }
        .segment-text { margin-top: 2px; }
        .voice-label {
            background: var(--code-bg); padding: 2px 6px; border-radius: 4px; font-family: -apple-system, sans-serif;
        }
        .speaker-link { color: inherit; text-decoration: none; }
        .speaker-link.voice-label { color: var(--text-secondary); }
        .speaker-link:hover, .speaker-link:focus-visible { text-decoration: underline; }
        .speaker-link { transition: opacity 120ms ease; }
        .speaker-link:active { opacity: 0.5; }
        .segment-focus { animation: speaker-focus 2s ease-out; border-radius: 4px; }
        @keyframes speaker-focus {
            0%, 35% { background-color: rgba(255, 79, 139, 0.16); box-shadow: inset 3px 0 var(--accent); }
            100% { background-color: transparent; box-shadow: inset 3px 0 transparent; }
        }
        @media (prefers-reduced-motion: reduce) {
            .speaker-link { transition: none; }
            .segment-focus { animation: none; background-color: rgba(255, 79, 139, 0.12); }
        }
        .meta-heading { color: var(--accent); font-size: 15px; font-weight: 600; margin-top: 1.2em; margin-bottom: 0.3em; }
        .meta-heading:first-child { margin-top: 0; }
        .meta-field { display: flex; gap: 0.5em; margin: 0.15em 0; font-size: 12px; }
        .meta-label { color: var(--text-secondary); font-weight: 500; flex-shrink: 0; }
        .meta-value { color: var(--text); }
        .empty-state { color: var(--text-tertiary); text-align: center; padding-top: 2em; white-space: pre-line; }
        </style>
        </head>
        <body>
        <script>
        document.addEventListener('contextmenu', function(e) { e.preventDefault(); });
        function switchTab(idx) {
            document.querySelectorAll('.tab-panel').forEach(function(el, i) {
                el.style.display = i === idx ? 'block' : 'none';
            });
        }
        </script>
        \(panels)
        </body>
        </html>
        """
    }

    // MARK: - Markdown Helpers

    private static func parseHeading(_ line: String) -> (level: Int, content: String)? {
        var level = 0
        for ch in line {
            if ch == "#" { level += 1 } else { break }
        }
        guard level > 0, level <= 6, line.count > level else { return nil }
        let rest = line.dropFirst(level)
        guard rest.first == " " else { return nil }
        return (level, String(rest.dropFirst()).trimmingCharacters(in: .whitespaces))
    }

    private static func parseCheckbox(_ line: String) -> (checked: Bool, content: String)? {
        if line.hasPrefix("- [ ] ") { return (false, String(line.dropFirst(6))) }
        if line.hasPrefix("- [x] ") || line.hasPrefix("- [X] ") { return (true, String(line.dropFirst(6))) }
        return nil
    }

    private static func parseBullet(_ line: String) -> String? {
        if line.hasPrefix("- ") { return String(line.dropFirst(2)) }
        if line.hasPrefix("* ") { return String(line.dropFirst(2)) }
        return nil
    }

    private static func parseNumberedItem(_ line: String) -> (num: Int, content: String)? {
        guard let dotIdx = line.firstIndex(of: ".") else { return nil }
        let numPart = line[line.startIndex..<dotIdx]
        guard let num = Int(numPart), num > 0 else { return nil }
        let rest = line[line.index(after: dotIdx)...]
        guard rest.first == " " else { return nil }
        return (num, String(rest.dropFirst()))
    }

    // MARK: - Inline Styles

    static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func applyInlineStyles(_ text: String) -> String {
        var result = text

        result = result.replacingOccurrences(
            of: "`([^`]+)`",
            with: "<code>$1</code>",
            options: .regularExpression
        )

        result = result.replacingOccurrences(
            of: "\\*\\*(.+?)\\*\\*",
            with: "<strong>$1</strong>",
            options: .regularExpression
        )

        result = result.replacingOccurrences(
            of: "(?<!\\*)\\*([^*]+?)\\*(?!\\*)",
            with: "<em>$1</em>",
            options: .regularExpression
        )

        return result
    }
}
