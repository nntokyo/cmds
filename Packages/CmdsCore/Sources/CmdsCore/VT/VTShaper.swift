import CoreText
import Foundation

/// Cells of a row drawn together with one face (libghostty `font/shaper/run.zig` `TextRun`): what a ligature or a
/// combining mark can span.
public struct VTTextRun: Equatable, Sendable {
    public enum Face: Hashable, Sendable {
        /// Drawn by `VTSprite`, one shape a character.
        case sprite
        /// An index in `VTFontResolver.faces`.
        case font(Int)
    }

    /// A character to shape and the cell it belongs to, counted from the run's first.
    struct Character: Hashable, Sendable {
        let codepoint: UInt32
        let cell: Int
    }

    /// The run's first column.
    public let column: Int
    /// The columns it covers, wide tails included.
    public let cells: Int
    public let face: Face
    let characters: [Character]
}

/// A glyph of a shaped run (`font/shape.zig` `Cell`).
public struct VTShapedGlyph: Equatable, Sendable {
    /// The cell it is drawn in, counted from the run's first. Cells of a ligature after its first may have none.
    public var cell: Int
    /// Added to the glyph's own place in the cell, in pixels (y up).
    public var offsetX = 0
    public var offsetY = 0
    /// The glyph in the run's face; for a sprite the character.
    public var glyph: UInt32
}

/// Text to glyphs (#1047 stage 4 step 4): splits a row into runs as `font/shaper/run.zig` does and shapes each with
/// Core Text as `font/shaper/coretext.zig` does, with ligatures (`liga`) on unless the user's config says otherwise,
/// always left to right.
///
/// Differences: a joiner (U+200D) the run's face lacks is left out, as Core Text would set the text around it in
/// another font, and libghostty draws that font's glyph numbers with the run's face; a sprite followed by a joiner or
/// a presentation selector stays the sprite, not U+FFFD; a selection of the first column alone also ends a run.
///
/// Not thread-safe: the renderer that owns the resolver owns it.
public final class VTShaper {
    private let resolver: VTFontResolver
    /// Each face with the features on, made when first used.
    private var fonts: [Int: CTFont] = [:]
    /// Shaped runs: the ones used lately, and those before them, dropped when the first are full again.
    private var recent: [Key: [VTShapedGlyph]] = [:]
    private var older: [Key: [VTShapedGlyph]] = [:]
    /// The most runs in each of the two (libghostty keeps 2048 in all), and the most characters: a run can be a whole
    /// row of cells with many marks.
    static let cacheLimit = 1024, cacheCharacters = 65_536
    private var recentCharacters = 0
    /// How many runs Core Text has shaped (for the tests).
    private(set) var shapedRuns = 0

    /// A run wherever it is in its row.
    private struct Key: Hashable {
        let face: VTTextRun.Face
        let characters: [VTTextRun.Character]
    }

    public init(resolver: VTFontResolver) { self.resolver = resolver }

    // MARK: Runs (run.zig)

    /// The runs of a row, left to right. A run ends where the face or the style changes (colours and lines too, but
    /// not the background), at the edges of `selection` (columns, inclusive), before and after the cell of `cursor` (not
    /// with `font-shaping-break = no-cursor`), so no ligature hides the character there, and inside "fl", "fi" and "st", whose ligatures are hard to read in a
    /// grid. As in libghostty the run goes on after a cursor on a wide character, and through one on a cell with joined
    /// characters. Invisible cells are in no run.
    public func runs(in cells: [VTCell], selection: ClosedRange<Int>? = nil, cursor: Int? = nil) -> [VTTextRun] {
        // Erased cells with a background count, as libghostty keeps them.
        let end = (cells.lastIndex { !$0.text.isEmpty || $0.isWideTail || $0.style.background != .default } ?? -1) + 1
        var runs: [VTTextRun] = []
        var start = 0
        while true {
            while start < end, cells[start].style.invisible { start += 1 }
            guard start < end else { return runs }
            let run = run(in: cells, from: start, to: end, selection: selection, cursor: cursor)
            runs.append(run)
            start += run.cells
        }
    }

    private func run(in cells: [VTCell], from start: Int, to end: Int, selection: ClosedRange<Int>?,
                     cursor: Int?) -> VTTextRun {
        let style = Self.compared(cells[start].style)
        let fontStyle = VTFontStyle(bold: style.bold, italic: style.italic)
        var face: VTTextRun.Face?
        var characters: [VTTextRun.Character] = []
        /// The previous cell's character when it is a single one.
        var previous: UInt32?
        var column = start
        while column < end {
            let cell = cells[column]
            if let selection, column > start,
               column == selection.lowerBound || column - 1 == selection.upperBound { break }
            if cell.isWideTail {
                previous = nil
                column += 1
                continue
            }
            let scalars = cell.text.unicodeScalars
            let first = scalars.first?.value
            let isCluster = scalars.count > 1
            if column > start {
                if !isCluster, let previous, let first, Self.isBadLigature(previous, first) { break }
                if cell.style != cells[start].style, Self.compared(cell.style) != style { break }
            }
            if !isCluster, let cursor, resolver.look.breaksAtCursor {
                // The cursor's cell alone; characters joined to it stay with it.
                if start == cursor && column == start + 1 || start < cursor && column == cursor { break }
            }
            let (found, replacement) = self.face(for: scalars, style: fontStyle)
            if face == nil { face = found }
            if found != face { break }
            let position = column - start
            if let replacement {
                characters.append(.init(codepoint: replacement, cell: position))
            } else {
                // The selectors chose the face; a sprite is its first character alone.
                characters.append(.init(codepoint: first ?? 0x20, cell: position))
                if found != .sprite {
                    for scalar in scalars.dropFirst() where !Self.isPresentationSelector(scalar.value) {
                        characters.append(.init(codepoint: scalar.value, cell: position))
                    }
                }
            }
            previous = isCluster ? nil : first
            column += 1
        }
        return VTTextRun(column: start, cells: column - start, face: face ?? .font(0), characters: characters)
    }

    /// The style a run shares: backgrounds may differ, as they are painted by cell.
    private static func compared(_ style: VTStyle) -> VTStyle {
        var style = style
        style.background = .default
        return style
    }

    private static func isBadLigature(_ a: UInt32, _ b: UInt32) -> Bool {
        switch (a, b) {
        case (0x66, 0x6C), (0x66, 0x69), (0x73, 0x74): true // fl, fi, st
        default: false
        }
    }

    private static func isPresentationSelector(_ codepoint: UInt32) -> Bool {
        codepoint == 0xFE0E || codepoint == 0xFE0F
    }

    /// The face for a cell, and what is drawn in place of its text when no font has all of it (U+FFFD, else a space)
    /// or there is none.
    private func face(for scalars: String.UnicodeScalarView, style: VTFontStyle) -> (VTTextRun.Face, UInt32?) {
        // A Kitty image placeholder is blank.
        guard let first = scalars.first?.value, first != VTImagePlaceholder.scalar else {
            return (face(for: 0x20, style: style, presentation: nil) ?? .font(0), 0x20)
        }
        let joined = scalars.dropFirst().map(\.value)
        // Only right after the character does a selector choose the presentation.
        let presentation: VTPresentation? = switch joined.first {
        case 0xFE0E: .text
        case 0xFE0F: .emoji
        default: nil
        }
        if let face = face(for: first, joined: joined, style: style, presentation: presentation) { return (face, nil) }
        for replacement: UInt32 in [0xFFFD, 0x20] {
            if let face = face(for: replacement, style: style, presentation: presentation) {
                return (face, replacement)
            }
        }
        return (.font(0), 0x20)
    }

    /// `run.zig` `indexForCell`: the first of the faces chosen for each character that has them all.
    private func face(for first: UInt32, joined: [UInt32], style: VTFontStyle,
                      presentation: VTPresentation?) -> VTTextRun.Face? {
        guard let primary = face(for: first, style: style, presentation: presentation) else { return nil }
        if joined.isEmpty { return primary }
        let needed = joined.filter { !Self.isPresentationSelector($0) && $0 != 0x200D }
        func hasAll(_ face: VTTextRun.Face) -> Bool {
            // No sprite has a mark: a cell with one comes from a font.
            guard case .font(let index) = face else { return needed.isEmpty }
            return resolver.has(first, face: index, presentation: presentation)
                && needed.allSatisfy { resolver.has($0, face: index) }
        }
        if hasAll(primary) { return primary }
        for codepoint in needed {
            guard let candidate = face(for: codepoint, style: style, presentation: nil) else { return nil }
            if hasAll(candidate) { return candidate }
        }
        return nil
    }

    private func face(for codepoint: UInt32, style: VTFontStyle, presentation: VTPresentation?) -> VTTextRun.Face? {
        if VTSprite.draws(codepoint), resolver.replacement(for: codepoint) == nil { return .sprite }
        return resolver.faceIndex(for: codepoint, style: style, presentation: presentation).map { .font($0) }
    }

    // MARK: Shaping (coretext.zig)

    /// The glyphs of a run, by cell from the left. Shaped once: a run drawn again, anywhere, is looked up.
    public func shape(_ run: VTTextRun) -> [VTShapedGlyph] {
        guard case .font(let index) = run.face else {
            return run.characters.map { VTShapedGlyph(cell: $0.cell, glyph: $0.codepoint) }
        }
        let key = Key(face: run.face, characters: run.characters)
        if let known = recent[key] { return known }
        let glyphs = older[key] ?? shape(run.characters, font: font(index))
        if recent.count >= Self.cacheLimit || recentCharacters >= Self.cacheCharacters {
            older = recent
            recent = [:]
            recentCharacters = 0
        }
        recent[key] = glyphs
        recentCharacters += run.characters.count
        return glyphs
    }

    private func font(_ index: Int) -> CTFont {
        if let known = fonts[index] { return known }
        let face = resolver.faces[index].font
        // The last value of a feature counts.
        let features = [VTFontLook.Feature(tag: "liga", value: 1)] + resolver.look.features
        let settings = features.map { [kCTFontOpenTypeFeatureTag: $0.tag, kCTFontOpenTypeFeatureValue: $0.value] as CFDictionary }
        let attributes = [kCTFontFeatureSettingsAttribute: settings] as CFDictionary
        let font = CTFontCreateCopyWithAttributes(face, 0, nil,
                                                  CTFontDescriptorCreateWithAttributes(attributes))
        fonts[index] = font
        return font
    }

    /// The cells of the glyphs never go down.
    private func shape(_ characters: [VTTextRun.Character], font: CTFont) -> [VTShapedGlyph] {
        shapedRuns += 1
        // Core Text counts in UTF-16 units: the character of each.
        var units: [UInt16] = []
        var owners: [VTTextRun.Character] = []
        for character in characters {
            guard let scalar = Unicode.Scalar(character.codepoint) else { continue }
            if scalar.value == 0x200D, VTFontResolver.glyph(font, scalar.value) == nil { continue }
            for unit in UTF16.encode(scalar)! {
                units.append(unit)
                owners.append(character)
            }
        }
        // An embedding level of 0 for all of it: left to right whatever the script, as the cells are.
        guard !units.isEmpty, let string = CFStringCreateWithCharacters(nil, units, units.count),
              let text = CFAttributedStringCreate(nil, string, [kCTFontAttributeName: font] as CFDictionary),
              let typesetter = CTTypesetterCreateWithAttributedStringAndOptions(
                  text, [kCTTypesetterOptionForcedEmbeddingLevel: 0] as CFDictionary) else { return [] }
        let line = CTTypesetterCreateLine(typesetter, CFRange(location: 0, length: 0))

        var shaped: [VTShapedGlyph] = []
        /// The advances so far and the furthest cell seen.
        var runX = 0.0, runCell = 0
        /// The cell glyphs are placed in and where it starts.
        var cellX = 0.0, cell = 0
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var advances = [CGSize](repeating: .zero, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            var indices = [CFIndex](repeating: 0, count: count)
            let all = CFRange(location: 0, length: 0)
            CTRunGetGlyphs(run, all, &glyphs)
            CTRunGetAdvances(run, all, &advances)
            CTRunGetPositions(run, all, &positions)
            CTRunGetStringIndices(run, all, &indices)
            let used = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName]
            // Another font after all: its glyph numbers mean nothing in the run's face.
            let isSubstitute = used.map { !CFEqual($0 as CFTypeRef, font) } ?? false
            for i in 0..<count where owners.indices.contains(indices[i]) {
                let index = indices[i], owner = owners[index]
                if owner.cell != cell {
                    // A new cell starts where the text is now, unless its first character is missing or came later
                    // than a glyph of a later cell: then it is most likely part of a ligature with the cells before,
                    // and its glyphs (marks) are placed from that ligature's cell.
                    let isFirst = index == 0 || owners[index - 1].cell != owner.cell
                    if isFirst, owner.cell > runCell {
                        cell = owner.cell
                        cellX = runX
                    }
                }
                let glyph = isSubstitute ? VTFontResolver.glyph(font, owner.codepoint) : glyphs[i]
                if let glyph {
                    shaped.append(VTShapedGlyph(cell: cell, offsetX: Self.pixels(positions[i].x - cellX),
                                                offsetY: Self.pixels(positions[i].y), glyph: UInt32(glyph)))
                }
                runX += advances[i].width
                runCell = max(runCell, owner.cell)
            }
        }
        return shaped
    }

    private static func pixels(_ value: Double) -> Int {
        value.isFinite ? Int(min(max(value.rounded(), -32768), 32767)) : 0
    }
}
