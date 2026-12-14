// The scalars that must not reach a log or a terminal as themselves (is.ars.zeugwart.AUDIT-013): they
// end a line, drive a terminal, or reorder the text around them, so a name holding one can forge
// a row or hide what it is.

public enum VisibleText {
    /// The escape for `u`, or nil when `u` is shown as itself: every control (Cc: U+0000–U+001F,
    /// U+007F, U+0080–U+009F), the line and paragraph separators, and the bidirectional controls.
    /// Fixed-width `\xNN` up to U+00FF and `\u{N}` above, so an escape never runs into the text
    /// after it: `\x1` followed by `f` read the same as `\x1f` (deep run 3).
    public static func escape(_ u: Unicode.Scalar) -> String? {
        switch u.value {
        case 0x00...0x1F, 0x7F...0x9F:
            let hex = String(u.value, radix: 16)
            return "\\x" + (hex.count < 2 ? "0" + hex : hex)
        case 0x2028, 0x2029, 0x061C, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069:
            return "\\u{" + String(u.value, radix: 16) + "}"
        default:
            return nil
        }
    }

    /// `text` with every scalar of `escape` escaped except tab and newline: the CLI's human-readable
    /// output, whose lines and columns are its own. An event title from a calendar invitation or a
    /// file name in a shared folder could carry ESC sequences to the owner's terminal: OSC 52 writes
    /// the clipboard, OSC 8 hides a link (deep run 3, is.ars.zeugwart.CLI-008).
    public static func forTerminal(_ text: String) -> String {
        var out = ""
        for u in text.unicodeScalars {
            if u != "\n", u != "\t", let e = escape(u) { out += e } else { out.unicodeScalars.append(u) }
        }
        return out
    }
}
