//
//  Color+ARGB.swift
//  Project iRockgel
//

import Foundation
import SwiftUI

extension Color {
    /// A colour from an ARGB number such as 0xFFF06292, the form category
    /// colours are saved in (as on Android).
    init(argb: Int) {
        self.init(
            .sRGB,
            red: Double((argb >> 16) & 0xFF) / 255,
            green: Double((argb >> 8) & 0xFF) / 255,
            blue: Double(argb & 0xFF) / 255,
            opacity: Double((argb >> 24) & 0xFF) / 255
        )
    }

    /// Black or white, whichever is easier to read on the ARGB colour.
    /// Event blocks use their category's colour, which the user picks.
    static func readableText(onARGB argb: Int) -> Color {
        ColorMath.isLight(argb: argb) ? .black : .white
    }
}

/// Colour sums kept apart from SwiftUI, so they can be tested.
enum ColorMath {
    /// True if the colour is light enough that black text reads better on
    /// it than white, judged by its relative luminance (WCAG).
    static func isLight(argb: Int) -> Bool {
        func linear(_ channel: Int) -> Double {
            let value = Double(channel & 0xFF) / 255
            return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(argb >> 16)
            + 0.7152 * linear(argb >> 8)
            + 0.0722 * linear(argb)
        // Where black and white text have the same contrast.
        return luminance > 0.179
    }
}
