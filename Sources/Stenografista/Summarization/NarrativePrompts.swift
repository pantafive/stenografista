import Foundation

enum NarrativePrompts {
    static let system = """
        You write clear, faithful summaries of conversations as flowing narrative prose, organized \
        strictly by topic — never speaker by speaker. The speakers are not identified, so you write \
        about what was discussed and decided, never who said it, and you never use or invent a name. \
        You write in the same language as the conversation. You use only paragraphs — never bullet \
        points, numbered lists, headings, or labels.
        """

    private static func additionBlock(_ customAddition: String?) -> String {
        guard let text = customAddition?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return ""
        }
        return "\n\nAlso follow these extra instructions from the user, on top of the rules above " +
            "(they refine the summary, they do not replace it):\n\(text)"
    }

    private static let rules = """
        Rules:
        - The transcript's speakers are unidentified. Refer to participants only impersonally \
        ("it was decided", "the team agreed", "one concern was", "a proposal was"). Never use a \
        name and never invent one.
        - Organize STRICTLY by topic. Do NOT structure the summary speaker by speaker. Group \
        everything said about one topic into a single paragraph. The number of paragraphs equals \
        the number of distinct topics. Separate paragraphs with a blank line.
        - Prose only. No lists, bullet points, numbered items, headings, or labels.
        - Preserve every concrete fact, number, date, and especially every decision, agreement, or \
        commitment. Weave them into the prose.
        - Length matches substance: if little of substance was said — even in a long conversation — \
        write only a sentence or two. Never pad, never repeat, never invent anything not present.
        - Output only the summary itself, with no preamble or closing remark.
        """

    static func narrate(transcript: String, languageClause: String, customAddition: String? = nil) -> String {
        """
        Below is a transcript of a recorded conversation (speakers unidentified). Write a summary \
        of what was discussed, as flowing narrative prose organized strictly by topic, \(languageClause).

        \(rules)\(additionBlock(customAddition))

        Transcript:
        \(transcript)
        """
    }

    static func chunk(partIndex: Int, partCount: Int, transcript: String, languageClause: String, customAddition: String? = nil) -> String {
        """
        Below is part \(partIndex) of \(partCount) of a conversation transcript (speakers \
        unidentified). Summarize the topics discussed in THIS part as short flowing prose (no \
        lists), \(languageClause), preserving concrete facts and any decisions or agreements. \
        Describe what was discussed by topic; never use or invent a name. Be brief if little of \
        substance is said. Output only the summary.\(additionBlock(customAddition))

        Transcript part:
        \(transcript)
        """
    }

    static func fuse(partials: [String], languageClause: String, customAddition: String? = nil) -> String {
        let joined = partials.enumerated()
            .map { "[\($0.offset + 1)] \($0.element)" }
            .joined(separator: "\n\n")
        return """
            Below are summaries of consecutive parts of one conversation, in order. Combine them into \
            a SINGLE flowing narrative summary in prose, organized strictly by topic, \(languageClause).

            Write ONE paragraph per distinct topic, merging what the parts say about the same topic. \
            The number of paragraphs equals the number of distinct topics. Do NOT compress everything \
            into one or two large paragraphs and do NOT structure it speaker by speaker. Separate \
            paragraphs with a blank line.

            Refer to participants only impersonally; never use or invent a name. Preserve every \
            concrete fact, number, date, and every decision, agreement, or commitment. Merge \
            duplicates; drop nothing important; do not invent. Output only the summary.\(additionBlock(customAddition))

            Part summaries:
            \(joined)
            """
    }

    static func languageClause(targetLanguage: String?) -> String {
        if let code = targetLanguage, !code.isEmpty, code.lowercased() != "auto" {
            return "in \(Summarizer.languageName(for: code))"
        }
        return "in the same language as the conversation"
    }
}
