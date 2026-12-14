//
//  EventDraft.swift
//  Project iRockgel
//

import Foundation

/// An event's details while they are being edited (SRS 2.2.4). Nothing is
/// saved to the event until `apply(to:categories:vendors:checklists:)`.
struct EventDraft: Equatable {
    var title = ""

    /// Changing the start moves the end with it, keeping the event's length,
    /// as calendar apps do.
    var start: Date {
        didSet {
            guard start != oldValue else { return }
            end = start.addingTimeInterval(end.timeIntervalSince(oldValue))
        }
    }
    var end: Date

    /// The category's `id`. "other" when it has none.
    var categoryID = EventCategory.otherID

    /// Minutes before the start, or nil for none. Unused with a custom time.
    var reminderMinutesBefore: Int?
    /// A reminder date and time picked by the user, or nil.
    var customReminderAt: Date?

    var location = ""
    var notes = ""
    var linkedVendorIDs: Set<UUID> = []
    var linkedChecklistIDs: Set<UUID> = []

    /// A new hour-long event on `day`, starting `startMinute` minutes after
    /// midnight (9:00 AM if nil).
    init(day: Date, startMinute: Int? = nil, calendar: Calendar = .current) {
        let dayStart = calendar.startOfDay(for: day)
        let minute = min(max(startMinute ?? 9 * 60, 0), DayLayout.minutesPerDay - 1)
        let startTime = calendar.date(
            bySettingHour: minute / 60,
            minute: minute % 60,
            second: 0,
            of: dayStart
        ) ?? dayStart
        start = startTime
        end = calendar.date(byAdding: .hour, value: 1, to: startTime) ?? startTime
    }

    init(event: Event) {
        title = event.title
        start = event.start
        end = event.end
        categoryID = event.categoryID
        reminderMinutesBefore = event.reminderMinutesBefore
        customReminderAt = event.customReminderAt
        location = event.location
        notes = event.notes
        linkedVendorIDs = Set(event.vendors.map(\.id))
        linkedChecklistIDs = Set(event.checklists.map(\.id))
    }

    /// An event needs a title (SRS R3.2a), and must end after it starts
    /// (SRS R3.2b).
    var isValid: Bool {
        hasTitle && endIsValid
    }

    var hasTitle: Bool {
        !title.trimmed.isEmpty
    }

    /// SRS R3.2b: the end must be after the start.
    var endIsValid: Bool {
        end > start
    }

    /// Why the times can't be saved, or nil if they can.
    var timeProblem: String? {
        endIsValid ? nil : "The event must end after it starts."
    }

    var hasCustomReminder: Bool {
        customReminderAt != nil
    }

    /// When the reminder would go off, or nil if there is none.
    var reminderDate: Date? {
        if let customReminderAt {
            return customReminderAt
        }
        guard let reminderMinutesBefore else { return nil }
        return Calendar.current.date(byAdding: .minute, value: -reminderMinutesBefore, to: start)
    }

    /// Switches to a reminder `minutes` before the start (nil for none).
    mutating func chooseReminder(minutesBefore minutes: Int?) {
        reminderMinutesBefore = minutes
        customReminderAt = nil
    }

    /// Switches to a custom reminder, starting an hour before the event.
    mutating func chooseCustomReminder() {
        customReminderAt = Calendar.current.date(byAdding: .hour, value: -1, to: start) ?? start
        reminderMinutesBefore = nil
    }

    mutating func toggleLink(to vendor: Vendor) {
        linkedVendorIDs.formSymmetricDifference([vendor.id])
    }

    mutating func toggleLink(to checklist: Checklist) {
        linkedChecklistIDs.formSymmetricDifference([checklist.id])
    }

    /// Copies the draft into `event`.
    ///
    /// - Parameters:
    ///   - categories: every category, to find the chosen one in.
    ///   - vendors: every vendor, to find the linked ones in.
    ///   - checklists: every checklist, to find the linked ones in.
    func apply(
        to event: Event,
        categories: [EventCategory],
        vendors: [Vendor],
        checklists: [Checklist]
    ) {
        event.title = title.trimmed
        event.start = start
        event.end = end
        event.category = categories.first { $0.id == categoryID }
        event.reminderMinutesBefore = customReminderAt == nil ? reminderMinutesBefore : nil
        event.customReminderAt = customReminderAt
        event.location = location.trimmed
        event.notes = notes.trimmed
        event.vendors = vendors.filter { linkedVendorIDs.contains($0.id) }
        event.checklists = checklists.filter { linkedChecklistIDs.contains($0.id) }
    }
}
