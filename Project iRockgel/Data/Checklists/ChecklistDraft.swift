//
//  ChecklistDraft.swift
//  Project iRockgel
//

import Foundation

/// A checklist's title and date while they are being edited (SRS 4.2.4).
/// Nothing is saved to the checklist until `apply(to:)`.
struct ChecklistDraft: Equatable {
    var title = ""
    /// The due day at midnight, or nil for no date.
    var dueDay: Date?
    var hasTime = false
    /// The time of day when `hasTime` is on. Only its hour and minute count.
    var time = ChecklistDraft.defaultTime
    var remind = false

    /// 9:00 AM today: where the time picker starts.
    static var defaultTime: Date {
        Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: .now) ?? .now
    }

    init() {}

    init(checklist: Checklist) {
        title = checklist.title
        dueDay = checklist.dueDay
        remind = checklist.remind
        if let minutes = checklist.dueTimeMinutes {
            hasTime = true
            time = Calendar.current.date(
                bySettingHour: minutes / 60,
                minute: minutes % 60,
                second: 0,
                of: .now
            ) ?? ChecklistDraft.defaultTime
        }
    }

    /// A checklist needs a title (SRS 4.2.4.1).
    var isValid: Bool {
        !title.trimmed.isEmpty
    }

    /// The chosen time in minutes after midnight, or nil for no time.
    var timeMinutes: Int? {
        guard dueDay != nil, hasTime else { return nil }
        let parts = Calendar.current.dateComponents([.hour, .minute], from: time)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    /// When the reminder would go off, or nil if there is none.
    var reminderDate: Date? {
        guard remind, let dueDay else { return nil }
        guard let timeMinutes else { return dueDay }
        return Calendar.current.date(
            bySettingHour: timeMinutes / 60,
            minute: timeMinutes % 60,
            second: 0,
            of: dueDay
        )
    }

    /// Sets a date, starting on today.
    mutating func addDate() {
        dueDay = Calendar.current.startOfDay(for: .now)
    }

    /// Removes the date, and with it the time and reminder.
    mutating func removeDate() {
        dueDay = nil
        hasTime = false
        remind = false
    }

    /// Copies the draft into `checklist`.
    func apply(to checklist: Checklist) {
        checklist.title = title.trimmed
        checklist.dueDayText = dueDay.map(DayText.text(from:))
        checklist.dueTimeMinutes = timeMinutes
        checklist.remind = dueDay != nil && remind
    }
}
