//
//  Vendor.swift
//  Project iRockgel
//

import Foundation
import SwiftData

/// A wedding vendor, e.g. the florist or photographer (SRS 3.2), with the
/// properties from SRS 3.2.4.
///
/// Deleting a vendor removes it from any event or checklist it was linked
/// to (SRS 1.4.1).
@Model
final class Vendor {
    /// The type emoji a new vendor starts with, as on Android. Keep it the
    /// same as `emoji`'s starting value below.
    static let defaultEmoji = "🏢"

    var id: UUID = UUID()

    /// SRS 3.2.4.1.
    var name: String = ""

    /// SRS 3.2.4.2: one emoji for the kind of vendor, e.g. "📷".
    var emoji: String = "🏢"

    /// SRS 3.2.4.3, as the user typed it.
    var phone: String = ""

    /// Whether the vendor accepts text messages. Controls the Text button
    /// (SRS 3.1.3.1.4).
    var isTextable: Bool = false

    /// SRS 3.2.4.4.
    var email: String = ""

    /// SRS 3.2.4.5.
    var address: String = ""

    /// SRS 3.2.4.8.
    var notes: String = ""

    /// SRS 3.2.4.7: the checklists this vendor is linked to. The same links
    /// as each checklist's `vendors`. Unordered: use `sortedChecklists`.
    @Relationship(deleteRule: .nullify, inverse: \Checklist.vendors)
    var checklists: [Checklist] = []

    /// SRS 3.2.4.6: the events this vendor is linked to. The same links as
    /// each event's `vendors`. Unordered: use `sortedEvents`.
    var events: [Event] = []

    init(name: String) {
        self.name = name
    }

    /// The linked checklists by title. A checklist being deleted is left
    /// out, as its details can no longer be read.
    var sortedChecklists: [Checklist] {
        checklists.filter { !$0.isGone }.sortedByTitle
    }

    /// The linked events, earliest first, leaving out any being deleted.
    var sortedEvents: [Event] {
        events.filter { !$0.isGone }.sortedByStart
    }
}

/// Deleting whole vendors.
enum VendorStore {
    /// Deletes a vendor (SRS 3.2.2). Its links go with it.
    static func delete(_ vendor: Vendor, in modelContext: ModelContext) {
        modelContext.delete(vendor)
        try? modelContext.save()
    }
}

extension Array where Element == Vendor {
    /// The vendors by name, as the Vendors tab lists them.
    var sortedByName: [Vendor] {
        sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
