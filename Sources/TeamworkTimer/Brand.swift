import AppKit
import SwiftUI

/// Teamwork's palette (teamwork.com/brand) and the app's spacing scale.
enum Brand {
#if KEITO
    // Stint for Keito, in teal so the two apps are told apart at a glance. Stint's own colours, not Keito's; the
    // names below are Teamwork's, shared so every view is written once. In the quiet look (`Look.quiet`) they give its
    // one soft teal.
    /// #0B2F33: header band.
    static let slate = Color(red: 11 / 255, green: 47 / 255, blue: 51 / 255)
    /// #0F766E for interactive accents, #5ECDBE in Dark Mode.
    static var purple: Color { Look.quiet ? Look.softLabel : teal }
    private static let teal = Color(nsColor: NSColor(name: "keitoTeal") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 94 / 255, green: 205 / 255, blue: 190 / 255, alpha: 1)
            : NSColor(red: 15 / 255, green: 118 / 255, blue: 110 / 255, alpha: 1)
    })
    /// #0F766E, fixed: white labels at 5.5:1.
    static let purpleFill = Color(red: 15 / 255, green: 118 / 255, blue: 110 / 255)
    /// #0B5E58, the filled teal under the pointer.
    static let purplePress = Color(red: 11 / 255, green: 94 / 255, blue: 88 / 255)
    /// Switches, links and focus rings.
    static var tint: Color { Look.quiet ? Look.soft : teal }
    /// #FFB020, the live dot.
    static var pink: Color { Look.quiet ? Look.soft : Color(red: 1, green: 176 / 255, blue: 32 / 255) }
#else
    /// tw-slate #1D1C39, the primary dark: header band.
    static let slate = Color(red: 29 / 255, green: 28 / 255, blue: 57 / 255)
    /// tw-purple #6438E0 for interactive accents. Dark Mode uses a lighter tint of it,
    /// because #6438E0 on a dark surface falls below 4.5:1 for small text.
    static let purple = Color(nsColor: NSColor(name: "twPurple") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 156 / 255, green: 130 / 255, blue: 245 / 255, alpha: 1)
            : NSColor(red: 100 / 255, green: 56 / 255, blue: 224 / 255, alpha: 1)
    })
    /// tw-purple #6438E0, fixed, for filled controls in both appearances: white labels stay at 6.9:1,
    /// where the lighter Dark Mode purple would drop them to about 3:1.
    static let purpleFill = Color(red: 100 / 255, green: 56 / 255, blue: 224 / 255)
    /// #5329CF, the filled purple under the pointer (the site's --purple-press).
    static let purplePress = Color(red: 83 / 255, green: 41 / 255, blue: 207 / 255)
    /// tw-pink #FF22B1. Dots only: the brand rules forbid it on buttons and large text.
    static let pink = Color(red: 1, green: 34 / 255, blue: 177 / 255)
    /// Switches, links and focus rings.
    static let tint = purple
#endif
}

/// 4-pt spacing scale: tight steps inside a group, generous steps between groups.
enum Space {
    static let xxs: CGFloat = 4
    static let xs: CGFloat = 8
    static let s: CGFloat = 12
    static let m: CGFloat = 16
    static let l: CGFloat = 20
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32
    /// From the side of a screen to its content.
    static var edge: CGFloat { Look.quiet ? xxl : l }
}

/// The pink "live" dot on a running timer (the logo's dot).
/// ponytail: static on purpose. A pulse (repeatForever animation or symbol effect) redrew the window every
/// frame: 30–50 % CPU while open. If it should breathe again, use a CABasicAnimation on a layer (render server).
struct LiveDot: View {
    var body: some View {
        Circle()
            .fill(Brand.pink)
            .frame(width: 7, height: 7)
            .accessibilityHidden(true)
    }
}
