import AppKit
import CmdsCore

/// Colours of usage meters, shared by the sidebar footer and the menu bar item's ring charts (#95).
extension UsageLevel {
    /// Account limits: the signal blue, a warning from 80 %, critical from 95 %.
    var color: NSColor {
        switch self {
        case .normal: return ChromeColors.horizon
        case .warning: return ChromeColors.caution
        case .critical: return ChromeColors.failed
        }
    }
}

extension MemoryPressure {
    /// Memory meters: the signal blue (also while unknown), a warning, critical.
    var meterColor: NSColor {
        switch self {
        case .critical: return ChromeColors.failed
        case .warning: return ChromeColors.caution
        case .normal, .unknown: return ChromeColors.horizon
        }
    }
}
