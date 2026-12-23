import Foundation

/// Reading CSI parameters (#1047). `VTParser` gives each parameter as its value and `:` sub-parameters, with `-1` for
/// one that was omitted.
enum VTParameters {
    /// A count or position whose default is 1 (CUU, CUP, ICH, ECH…): omitted and an explicit `0` both read as 1, as
    /// in DEC terminals and xterm.
    static func count(_ params: [[Int]], _ index: Int) -> Int {
        max(value(params, index) ?? 1, 1)
    }

    /// A selector whose default is `fallback` (ED, EL, TBC: 0): an explicit `0` stays 0.
    static func selector(_ params: [[Int]], _ index: Int, default fallback: Int = 0) -> Int {
        value(params, index) ?? fallback
    }

    /// The parameter's main value, nil when it is missing or omitted.
    private static func value(_ params: [[Int]], _ index: Int) -> Int? {
        guard index >= 0, index < params.count, let first = params[index].first, first >= 0 else { return nil }
        return first
    }
}
