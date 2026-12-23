import Foundation

/// Whether a cluster ends between two scalars, read one after the other (#1193): `computeGraphemeBreakNoControl` of
/// uucode, which libghostty uses. Unicode's rules (UAX #29), but a skin tone only joins a base for it (UTS #51).
struct VTGraphemeBreak {
    /// uucode's `GraphemeBreakNoControl`, in its order (`generate-width-tables.py`).
    enum Class: UInt8 {
        case other, prepend, regionalIndicator, spacingMark, l, v, t, lv, lvt, zwj, zwnj, pictographic, modifierBase, modifier,
             indicExtend, indicLinkerExtend, indicLinkerOther, indicConsonant

        var isExtend: Bool { self == .zwnj || self == .indicExtend || self == .indicLinkerExtend }
        var isPictographic: Bool { self == .pictographic || self == .modifierBase }
        var isIndicLinker: Bool { self == .indicLinkerExtend || self == .indicLinkerOther }
        var isIndicExtend: Bool { self == .indicExtend || self == .zwj }
        /// May stand in an emoji sequence.
        fileprivate var isInEmoji: Bool { isPictographic || self == .modifier || isExtend || self == .zwj }
    }

    private enum Base { case none, pictographic, regionalIndicator }
    private var afterLinker = false
    private var base = Base.none

    mutating func isBreak(_ a: Unicode.Scalar, _ b: Unicode.Scalar) -> Bool {
        isBreak(VTWidth.properties(a).kind, VTWidth.properties(b).kind)
    }

    mutating func isBreak(_ a: Class, _ b: Class) -> Bool {
        // Most pairs, Japanese and Chinese text among them.
        if a == .other, b == .other {
            self = VTGraphemeBreak()
            return true
        }
        let afterLinker = a.isIndicLinker || (self.afterLinker && a.isIndicExtend)
        self.afterLinker = afterLinker && b.isIndicExtend
        switch base {
        case .regionalIndicator: if a != .regionalIndicator || b != .regionalIndicator { base = .none }
        case .pictographic: if !a.isInEmoji || !b.isInEmoji { base = .none }
        case .none: break
        }
        // GB6 to GB8: Hangul syllables.
        if a == .l, b == .l || b == .v || b == .lv || b == .lvt { return false }
        if a == .lv || a == .v, b == .v || b == .t { return false }
        if a == .lvt || a == .t, b == .t { return false }
        if b == .spacingMark { return false } // GB9a
        if a == .prepend { return false } // GB9b
        // GB9c: Indic conjuncts.
        if afterLinker, b == .indicConsonant {
            base = .none
            return false
        }
        // GB11: emoji joined by ZWJ, and skin tones.
        if a.isPictographic {
            if b.isExtend || b == .zwj || (a == .modifierBase && b == .modifier) {
                base = .pictographic
                return false
            }
        } else if base == .pictographic {
            if a.isExtend || a == .modifier, b.isExtend || b == .zwj { return false }
            base = .none
            if a == .zwj, b.isPictographic { return false }
        }
        // GB12 and GB13: flags are pairs.
        if a == .regionalIndicator, b == .regionalIndicator {
            base = base == .none ? .regionalIndicator : .none
            return base == .none
        }
        return !(b.isExtend || b == .zwj) // GB9
    }
}
