import Foundation
import Testing
@testable import CmdsCore

/// Contrast of every pair whose colour says something (WCAG 2.2, 1.4.3 and 1.4.11): 4.5 for text and marks, 3 for the edge of a control.
@Suite struct ColorRoleTests {
    private static let grounds: [ColorRole] = [.skyTop, .skyLow, .window, .bar, .header, .raised, .float]
    private static let texts: [ColorRole] = [.text, .text2, .text3, .horizon, .needsYou, .failed, .done, .notice, .caution]

    @Test(arguments: [true, false], [true, false])
    func contrast(dark: Bool, increased: Bool) {
        func value(_ role: ColorRole) -> UInt32 { role.value(dark: dark, increasedContrast: increased) }
        func check(_ role: ColorRole, on ground: UInt32, _ name: String, atLeast minimum: Double) {
            let ratio = Self.ratio(value(role), ground)
            #expect(ratio >= minimum, "\(role) on \(name), dark \(dark), increased \(increased): \(ratio)")
        }
        for ground in Self.grounds {
            for role in Self.texts { check(role, on: value(ground), "\(ground)", atLeast: role == .text ? 7 : 4.5) }
            check(.edge, on: value(ground), "\(ground)", atLeast: 3)
            if increased { check(.line, on: value(ground), "\(ground)", atLeast: 3) }
        }
        check(.onHorizon, on: value(.horizon), "horizon", atLeast: 4.5)
        check(.onNeedsYou, on: value(.needsYou), "needsYou", atLeast: 4.5)
        let header = Self.mix(value(.horizon), over: value(.bar), share: ColorRole.activeHeaderShare)
        for role in Self.texts { check(role, on: header, "the header of the tile with the keyboard", atLeast: 4.5) }
    }

    /// With Increase Contrast the selected row's frame and the line of a selected tab show on both sides of them, where the
    /// fills alone (1.2 to 1.4) and the texts do not tell it.
    @Test(arguments: [true, false])
    func selectionShowsWithIncreaseContrast(dark: Bool) {
        func value(_ role: ColorRole) -> UInt32 { role.value(dark: dark, increasedContrast: true) }
        let active = Self.mix(value(.horizon), over: value(.bar), share: ColorRole.activeHeaderShare)
        for ground in [value(.skyTop), value(.skyLow), value(.raised), active] { #expect(Self.ratio(value(.horizon), ground) >= 3) }
        for ground in [value(.bar), value(.header)] { #expect(Self.ratio(value(.edge), ground) >= 3) }
    }

    /// Orange says one thing only, and a notice is not work in progress.
    @Test(arguments: [true, false])
    func statesHaveTheirOwnColour(dark: Bool) {
        let states: [ColorRole] = [.horizon, .needsYou, .failed, .done, .notice, .caution]
        #expect(Set(states.map { $0.value(dark: dark) }).count == states.count)
    }

    /// The frame round a terminal takes the set that shows on the terminal's own background: 3 or more on usual themes.
    @Test(arguments: [0x282C34, 0x000000, 0x1E1E2E, 0x002B36, 0x3B4252, 0xFFFFFF, 0xFDF6E3, 0xEFF1F5] as [UInt32])
    func frameShowsOnTheTerminal(ground: UInt32) {
        let dark = ColorRole.isDark(ground)
        #expect(dark == (ground < 0x800000))
        for role in [ColorRole.horizon, .needsYou, .failed, .done, .notice] {
            #expect(Self.ratio(role.value(dark: dark), ground) >= 3)
        }
    }

    private static func channels(_ value: UInt32) -> [Double] { [16, 8, 0].map { Double((value >> $0) & 0xFF) / 255 } }

    private static func luminance(_ value: UInt32) -> Double {
        let parts = channels(value).map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2]
    }

    private static func ratio(_ one: UInt32, _ other: UInt32) -> Double {
        let (a, b) = (luminance(one), luminance(other))
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    private static func mix(_ top: UInt32, over ground: UInt32, share: Double) -> UInt32 {
        zip(channels(top), channels(ground)).reduce(0) { $0 << 8 | UInt32((($1.0 * share + $1.1 * (1 - share)) * 255).rounded()) }
    }
}
