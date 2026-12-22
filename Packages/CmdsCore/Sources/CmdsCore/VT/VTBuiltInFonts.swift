import CoreText
import Foundation

/// The fonts libghostty has built in: JetBrains Mono, which draws when no font is chosen or the chosen one is not
/// installed and helps out in any other, and the icons of Nerd Fonts. Files, as Core Text cannot use libghostty's.
public struct VTBuiltInFonts: Hashable, Sendable {
    /// The folder with the three files.
    public let folder: URL

    public init(folder: URL) {
        self.folder = folder
    }

    /// JetBrains Mono in `style`; nil when the file is missing. One file has all weights: bold is its weight 700.
    func text(_ style: VTFontStyle) -> CTFontDescriptor? {
        let file = style.isItalic ? "JetBrainsMono-Italic-Variable.ttf" : "JetBrainsMono-Variable.ttf"
        guard let font = descriptor(file) else { return nil }
        guard style.isBold else { return font }
        return CTFontDescriptorCreateCopyWithVariation(font, NSNumber(value: 0x7767_6874), 700) // 'wght'
    }

    var symbols: CTFontDescriptor? { descriptor("SymbolsNerdFont-Regular.ttf") }

    /// From the bytes, as libghostty does it: that gives the font's regular weight, its address the list of all named
    /// weights, Thin first.
    private func descriptor(_ file: String) -> CTFontDescriptor? {
        (try? Data(contentsOf: folder.appendingPathComponent(file), options: .mappedIfSafe))
            .flatMap { CTFontManagerCreateFontDescriptorFromData($0 as CFData) }
    }
}
