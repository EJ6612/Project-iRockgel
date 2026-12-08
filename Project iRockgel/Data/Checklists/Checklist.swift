//
//  Checklist.swift
//  Project iRockgel
//

import Foundation
import SwiftData

/// A checklist, e.g. "Pack for the honeymoon" (SRS 4.2).
///
/// Deleting a checklist deletes its items too, and removes it from any
/// event or vendor it was linked to (SRS 1.4.1).
@Model
final class Checklist {
    /// A stable ID, used for its reminder and, later, for backups.
    var id: UUID = UUID()

    /// SRS 4.2.4.1.
    var title: String = ""

    /// SRS 4.2.4.3: the day, saved as text such as "2027-04-17" (see
    /// `DayText`), or nil for no date. A plain day keeps the checklist on the
    /// same day if the phone changes time zone, as on Android.
    var dueDayText: String?

    /// An optional time on that day, in minutes after midnight, e.g. 900 for
    /// 3:00 PM. Nil means no time was set.
    var dueTimeMinutes: Int?

    /// True to show a reminder notification when the checklist is due.
    var remind: Bool = false

    /// SRS 4.2.4.2 and 4.3. Unordered: use `sortedItems` for display.
    @Relationship(deleteRule: .cascade, inverse: \ChecklistItem.checklist)
    var items: [ChecklistItem] = []

    /// SRS 4.2.4.5: the vendors this checklist is linked to. The same links
    /// as each vendor's `checklists`. Unordered: use `sortedVendors`.
    var vendors: [Vendor] = []

    /// SRS 4.2.4.4: the events this checklist is linked to. The same links
    /// as each event's `checklists`. Unordered: use `sortedEvents`.
    var events: [Event] = []

    init(title: String) {
        self.title = title
    }

    /// The due day at midnight, or nil if no date is set.
    var dueDay: Date? {
        dueDayText.flatMap(DayText.date(from:))
    }

    /// When the checklist is due: the time on the due day, or the start of
    /// the day if no time is set. Nil if no date is set.
    var dueDate: Date? {
        guard let dueDay else { return nil }
        guard let dueTimeMinutes else { return dueDay }
        // Setting the hour and minute, rather than adding minutes to
        // midnight, stays right on days when the clocks change.
        return Calendar.current.date(
            bySettingHour: dueTimeMinutes / 60,
            minute: dueTimeMinutes % 60,
            second: 0,
            of: dueDay
        )
    }

    /// The items in the user's order (SRS 4.3.3.3).
    var sortedItems: [ChecklistItem] {
        items.sorted { first, second in
            if first.position != second.position {
                return first.position < second.position
            }
            // A steady order for items that share a position.
            return first.id.uuidString < second.id.uuidString
        }
    }

    /// The linked vendors by name. A vendor being deleted is left out, as
    /// its details can no longer be read.
    var sortedVendors: [Vendor] {
        vendors.filter { !$0.isGone }.sortedByName
    }

    /// The linked events, earliest first, leaving out any being deleted.
    var sortedEvents: [Event] {
        events.filter { !$0.isGone }.sortedByStart
    }

    var completedCount: Int {
        items.count(where: \.isComplete)
    }
}

/// One line in a checklist (SRS 4.3), e.g. "Book the photographer". It is
/// shown as plain text (SRS 4.3.4).
@Model
final class ChecklistItem {
    var id: UUID = UUID()
    var title: String = ""
    var isComplete: Bool = false

    /// The order within the checklist, lowest first (SRS 4.3.3.3). Positions
    /// only need to be in the right order; gaps are fine.
    var position: Int = 0

    var checklist: Checklist?

    init(title: String, position: Int) {
        self.title = title
        self.position = position
    }
}

extension Array where Element == Checklist {
    /// The checklists by title, as the Checklists tab lists them. Capital
    /// and small letters sort together ("apples" before "Bread").
    var sortedByTitle: [Checklist] {
        sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
}
