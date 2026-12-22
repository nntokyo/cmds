import CoreText
import Foundation

/// The fonts libghostty has built in: JetBrains Mono, which draws when no font is chosen or the chosen one is not
/// installed and helps out in any other, and the icons of Nerd Fonts. They
/// ship as files: libghostty gives no access to the copies inside it.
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
    /// Read once: the app may be moved or replaced while it runs.
    private func descriptor(_ file: String) -> CTFontDescriptor? {
        let url = folder.appendingPathComponent(file)
        return Self.lock.withLock {
            if let known = Self.read[url] { return known }
            let made = (try? Data(contentsOf: url)).flatMap { CTFontManagerCreateFontDescriptorFromData($0 as CFData) }
            Self.read[url] = made
            return made
        }
    }

    private static let lock = NSLock()
    /// Under `lock`.
    nonisolated(unsafe) private static var read: [URL: CTFontDescriptor] = [:]
}
