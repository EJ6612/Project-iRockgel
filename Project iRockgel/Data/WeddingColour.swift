//
//  WeddingColour.swift
//  Project iRockgel
//

import Foundation
import SwiftData

/// One of the couple's wedding colours (SRS S6.1), made in the Android app.
///
/// This app doesn't show them yet, but keeps them, so a plan restored from
/// an Android backup (SRS R10.8) or received by sync (SRS R11.4e) still has
/// them when it is backed up or synced again.
@Model
final class WeddingColour {
    /// Text as on Android, usually a lower-case UUID.
    var id: String = UUID().uuidString.lowercased()

    /// Opaque ARGB, e.g. 0xFF9CAF88.
    var colorARGB: Int = 0xFF9E9E9E

    /// What the couple calls it, e.g. "Sage"; may be blank.
    var name: String = ""

    /// Colours are shown in increasing order, ties by `id`: the time each
    /// was added, in milliseconds since 1970.
    var position: Int64 = 0

    init(id: String, colorARGB: Int, name: String, position: Int64) {
        self.id = id
        self.colorARGB = colorARGB
        self.name = name
        self.position = position
    }
}

extension StorageKeys {
    /// The wedding colour chosen as this phone's accent colour (SRS S6.2),
    /// kept for backups. The same key as on Android.
    static let accentColourID = "accent_colour_id"
}
