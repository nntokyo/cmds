import Foundation

/// How large symbols and icons are drawn (#1047 stage 4 step 4), as libghostty's `renderer/cell.zig` and
/// `font/nerd_font_attributes.zig`: an icon keeps to its cell, or takes the empty one after it.
public enum VTSymbols {
    /// The sizing of a cell's glyphs, by its first character: a Nerd Font icon by its rule, another symbol made to
    /// fit its cells, text as the font has it.
    public static func constraint(for codepoint: UInt32) -> VTGlyphConstraint {
        if let index = rules.ranges.binaryIndex(of: codepoint) { return rules.constraints[rules.ranges[index].rule] }
        return isSymbol(codepoint) ? .symbol : .none
    }

    /// How many cells the glyph of the cell at `column` may use: a wide character's two; for a symbol also the next
    /// cell when that is empty and the one before is not a symbol too, Powerline aside (icons in a row keep one size).
    public static func room(in cells: [VTCell], at column: Int) -> Int {
        guard cells.indices.contains(column) else { return 1 }
        if cells[column].width > 1 { return 2 }
        guard isSymbol(codepoint(cells[column])), column + 1 < cells.count else { return 1 }
        if column > 0 {
            let previous = codepoint(cells[column - 1])
            if isSymbol(previous), !isGraphics(previous) { return 1 }
        }
        switch codepoint(cells[column + 1]) {
        case 0, 0x20, 0x2002: return 2
        default: return 1
        }
    }

    /// Private use characters and the blocks of arrows, enclosed letters and digits, dingbats, emoji and other pictures.
    static func isSymbol(_ codepoint: UInt32) -> Bool {
        switch codepoint {
        case 0x2190...0x21FF, 0x2460...0x24FF, 0x2600...0x27BF, 0xE000...0xF8FF, 0x1F100...0x1F1FF,
             0x1F300...0x1F64F, 0x1F680...0x1F6FF, 0xF0000...0xFFFFD, 0x100000...0x10FFFD: true
        default: false
        }
    }

    /// Characters that draw lines and areas: box drawing, blocks, legacy computing and Powerline.
    static func isGraphics(_ codepoint: UInt32) -> Bool {
        switch codepoint {
        case 0x2500...0x259F, 0xE0B0...0xE0D7, 0x1CC00...0x1CEBF, 0x1FB00...0x1FBFF: true
        default: false
        }
    }

    private static func codepoint(_ cell: VTCell) -> UInt32 { cell.text.unicodeScalars.first?.value ?? 0 }

    // MARK: The Nerd Font rules

    struct Range {
        let first: UInt32
        let last: UInt32
        let rule: Int
    }

    /// Read once, when first asked for.
    static let rules: (ranges: [Range], constraints: [VTGlyphConstraint]) = {
        var ranges: [Range] = []
        var constraints: [VTGlyphConstraint] = []
        for line in VTNerdFontTable.rules.split(separator: "\n") {
            let parts = line.split(separator: ":")
            guard parts.count == 2 else { assertionFailure("rule: \(line)"); continue }
            for range in parts[1].split(separator: " ") {
                let ends = range.split(separator: "-").compactMap { UInt32($0, radix: 16) }
                guard let first = ends.first, let last = ends.last else { continue }
                ranges.append(Range(first: first, last: last, rule: constraints.count))
            }
            constraints.append(constraint(parts[0]))
        }
        return (ranges.sorted { $0.first < $1.first }, constraints)
    }()

    static func constraint(_ text: Substring) -> VTGlyphConstraint {
        var c = VTGlyphConstraint()
        for field in text.split(separator: " ") {
            let pair = field.split(separator: "=")
            guard pair.count == 2 else { continue }
            let number = Double(pair[1])
            switch pair[0] {
            case "size":
                switch pair[1] {
                case "fit": c.size = .fit
                case "cover": c.size = .cover
                case "fit_cover1": c.size = .fitCover1
                case "stretch": c.size = .stretch
                default: assertionFailure("size: \(pair[1])")
                }
            case "height": c.height = pair[1] == "icon" ? .icon : .cell
            case "ah": c.alignHorizontal = align(pair[1])
            case "av": c.alignVertical = align(pair[1])
            case "cells": c.maxCells = Int(number ?? 2)
            case "ratio": c.maxXYRatio = number
            case "pl": c.padLeft = number ?? 0
            case "pr": c.padRight = number ?? 0
            case "pt": c.padTop = number ?? 0
            case "pb": c.padBottom = number ?? 0
            case "rw": c.relativeWidth = number ?? 1
            case "rh": c.relativeHeight = number ?? 1
            case "rx": c.relativeX = number ?? 0
            case "ry": c.relativeY = number ?? 0
            default: assertionFailure("field: \(field)")
            }
        }
        return c
    }

    private static func align(_ text: Substring) -> VTGlyphConstraint.Align {
        switch text {
        case "start": .start
        case "end": .end
        case "center": .center
        case "center1": .center1
        default: .none
        }
    }
}

private extension [VTSymbols.Range] {
    func binaryIndex(of codepoint: UInt32) -> Int? {
        var low = 0, high = count - 1
        while low <= high {
            let middle = (low + high) / 2
            if codepoint < self[middle].first { high = middle - 1 }
            else if codepoint > self[middle].last { low = middle + 1 }
            else { return middle }
        }
        return nil
    }
}
