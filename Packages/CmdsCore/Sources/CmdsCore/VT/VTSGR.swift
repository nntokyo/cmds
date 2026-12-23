import Foundation

/// SGR (CSI … m) applied to a style (#1047, stage 2 PR 5).
///
/// Colours take their arguments either as `:` sub-parameters (`38:2::r:g:b`, `38:5:n`) or as the following `;`
/// parameters (`38;2;r;g;b`, `38;5;n`). A colour with missing or out-of-range arguments is ignored, and its
/// arguments are never read as other SGR codes: with `;` the rest of the sequence is dropped (it cannot be told
/// apart from the arguments), with `:` only that parameter.
enum VTSGR {
    static func apply(_ params: [[Int]], to style: inout VTStyle) { apply(Nested(params: params), to: &style) }

    /// `values`: parameters without sub-parameters, -1 for an omitted one. Output with colours has one of these for every
    /// few words, so they are read without arrays.
    static func apply(_ values: UnsafeBufferPointer<Int>, to style: inout VTStyle) { apply(Flat(values: values), to: &style) }

    private struct Nested: Parameters {
        let params: [[Int]]
        var count: Int { params.count }
        func value(_ index: Int) -> Int { params[index].first ?? -1 }
        func subParameters(_ index: Int) -> ArraySlice<Int> { params[index].dropFirst() }
    }

    private struct Flat: Parameters {
        let values: UnsafeBufferPointer<Int>
        var count: Int { values.count }
        func value(_ index: Int) -> Int { values[index] }
        func subParameters(_ index: Int) -> ArraySlice<Int> { [] }
    }

    private protocol Parameters {
        var count: Int { get }
        func value(_ index: Int) -> Int
        func subParameters(_ index: Int) -> ArraySlice<Int>
    }

    private static func apply<P: Parameters>(_ params: P, to style: inout VTStyle) {
        if params.count == 0 {
            style = VTStyle()
            return
        }
        var index = 0
        while index < params.count {
            let code = params.value(index), at = index
            index += 1
            // Only these have sub-parameters: with some, another code is no attribute.
            if ![4, 38, 48, 58].contains(code), !params.subParameters(at).isEmpty { continue }
            switch code {
            case -1, 0: style = VTStyle()
            case 1: style.bold = true
            case 2: style.faint = true
            case 3: style.italic = true
            case 4:
                // 4:0 none, 4:1 single, 4:2 double, 4:3 curly, 4:4 dotted, 4:5 dashed.
                if let kind = params.subParameters(at).first {
                    switch kind {
                    case 0: style.underline = .none
                    case -1, 1: style.underline = .single
                    case 2: style.underline = .double
                    case 3: style.underline = .curly
                    case 4: style.underline = .dotted
                    case 5: style.underline = .dashed
                    default: break
                    }
                } else {
                    style.underline = .single
                }
            case 5, 6: style.blink = true
            case 7: style.inverse = true
            case 8: style.invisible = true
            case 9: style.strikethrough = true
            case 21: style.underline = .double
            case 22: style.bold = false; style.faint = false
            case 23: style.italic = false
            case 24: style.underline = .none
            case 25: style.blink = false
            case 27: style.inverse = false
            case 28: style.invisible = false
            case 29: style.strikethrough = false
            case 30...37: style.foreground = .indexed(UInt8(code - 30))
            case 39: style.foreground = .default
            case 40...47: style.background = .indexed(UInt8(code - 40))
            case 49: style.background = .default
            case 53: style.overline = true
            case 55: style.overline = false
            case 59: style.underlineColor = .default
            case 90...97: style.foreground = .indexed(UInt8(code - 90 + 8))
            case 100...107: style.background = .indexed(UInt8(code - 100 + 8))
            case 38, 48, 58:
                let color: VTColor?
                let arguments = params.subParameters(at)
                if !arguments.isEmpty {
                    color = colorFromSubParameters(Array(arguments))
                } else {
                    let read = colorFromParameters(params, from: index)
                    guard let found = read else { return } // missing or malformed arguments: the rest is dropped
                    color = found.color
                    index = found.next
                }
                guard let color else { continue }
                switch code {
                case 38: style.foreground = color
                case 48: style.background = color
                default: style.underlineColor = color
                }
            default: break
            }
        }
    }

    /// `38:5:n` or `38:2:[colour space]:r:g:b` (the colour space may be left out: `38:2:r:g:b`).
    private static func colorFromSubParameters(_ args: [Int]) -> VTColor? {
        switch args.first {
        case 5:
            guard args.count >= 2, let n = byte(args[1]) else { return nil }
            return .indexed(n)
        case 2:
            // 2:r:g:b (four values) or 2:colour space:r:g:b (five or more; the rest is ignored).
            let start = args.count == 4 ? 1 : 2
            guard args.count >= start + 3, let r = byte(args[start]), let g = byte(args[start + 1]),
                  let b = byte(args[start + 2]) else { return nil }
            return .rgb(r, g, b)
        default:
            return nil
        }
    }

    /// `38;5;n` or `38;2;r;g;b` from the parameters after the code. nil when arguments are missing or carry `:`
    /// sub-parameters (they cannot be told apart from other codes); a colour of nil when all arguments are there but
    /// one is out of range (it is skipped and the codes after it still run).
    private static func colorFromParameters<P: Parameters>(_ params: P, from start: Int) -> (color: VTColor?, next: Int)? {
        func value(_ i: Int) -> Int? { i < params.count && params.subParameters(i).isEmpty ? params.value(i) : nil }
        switch value(start) {
        case 5:
            guard let raw = value(start + 1) else { return nil }
            return (byte(raw).map { .indexed($0) }, start + 2)
        case 2:
            guard let r = value(start + 1), let g = value(start + 2), let b = value(start + 3) else { return nil }
            guard let r = byte(r), let g = byte(g), let b = byte(b) else { return (nil, start + 4) }
            return (.rgb(r, g, b), start + 4)
        default:
            return nil
        }
    }

    /// 0…255; an omitted value (-1) counts as 0, as in xterm.
    private static func byte(_ value: Int) -> UInt8? {
        if value == -1 { return 0 }
        return (0...255).contains(value) ? UInt8(value) : nil
    }
}
