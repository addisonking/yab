import Foundation

/// HTML as plain text (AgentRead.plain, mail's snippets and bodies).
public enum HTMLText {
    /// A run of spaces, as one: tabs and no-break spaces, and the invisible
    /// marks a newsletter pads its preview line with ("&zwnj;&nbsp;" over
    /// and over) when they come with a space. Alone between two letters a
    /// zero-width mark is kept: Persian writes words with one inside.
    static let spaces = "[\\x{200C}\\x{200B}\\x{034F}\\x{FEFF}]*[ \\t\\x{00A0}][ \\t\\x{00A0}\\x{200C}\\x{200B}\\x{034F}\\x{FEFF}]*"

    /// A page's words, its lines kept: what a message's print view or a
    /// help page says, without the eighty thousand characters of markup
    /// round it.
    public static func plain(_ html: String) -> String {
        var text = html
        for dead in ["script", "style", "head", "noscript", "svg"] {
            text = text.replacingOccurrences(of: "<\(dead)\\b[^>]*>[\\s\\S]*?</\(dead)>", with: " ", options: [.regularExpression, .caseInsensitive])
        }
        text = text.replacingOccurrences(of: "<!--[\\s\\S]*?-->", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "<(br|/p|/div|/tr|/li|/h[1-6]|/table|/blockquote)\\b[^>]*>", with: "\n", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: "<(td|th)\\b[^>]*>", with: " ", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        text = MailRich.decode(text)
        let lines = text.components(separatedBy: "\n")
            .map { $0.replacingOccurrences(of: spaces, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
        var out: [String] = []
        for line in lines where !(line.isEmpty && (out.last?.isEmpty ?? true)) { out.append(line) }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
