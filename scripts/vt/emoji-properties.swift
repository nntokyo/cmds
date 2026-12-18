// Prints the emoji properties the terminal engine's width tables need (#1047), one range per line:
// "<property> <first hex> <last hex>". Read by scripts/vt/generate-width-tables.py.
//   E: Emoji   P: Emoji_Presentation   B: Emoji_Modifier_Base
func ranges(_ name: String, _ test: (Unicode.Scalar.Properties) -> Bool) {
    var start: UInt32?
    for v in UInt32(0)...0x110000 {
        let hit = v <= 0x10FFFF && Unicode.Scalar(v).map { test($0.properties) } == true
        if hit, start == nil { start = v }
        if !hit, let s = start {
            print(name, String(s, radix: 16), String(v - 1, radix: 16))
            start = nil
        }
    }
}
ranges("E") { $0.isEmoji }
ranges("P") { $0.isEmojiPresentation }
ranges("B") { $0.isEmojiModifierBase }
