//
//  SyncEnd.swift
//  Project iRockgel
//

import Foundation
import UserNotifications

/// When a server-first team stops syncing ("Sync ends after the wedding",
/// SRS R11.4f): at the end of the 15th day after the wedding, in the phone's
/// own time, or the 45th once a partner extends it. Every phone works it out
/// from the synced wedding date, so the server never needs to know it.
nonisolated enum SyncEnd {
    static let days = 15
    static let extendedDays = 45
    /// Reminders when this many days of syncing are left.
    static let reminderDaysLeft = [14, 7, 3, 1, 0]
    /// Reminders go off at this hour.
    static let reminderHour = 10

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        return calendar
    }

    /// The last day of syncing, at its start.
    static func lastDay(wedding: String, extended: Bool) -> Date? {
        DayText.date(from: wedding).flatMap {
            calendar.date(byAdding: .day, value: extended ? extendedDays : days, to: $0)
        }
    }

    /// The moment syncing stops: the start of the day after the last.
    static func stopsAt(wedding: String, extended: Bool) -> Date? {
        lastDay(wedding: wedding, extended: extended).flatMap { calendar.date(byAdding: .day, value: 1, to: $0) }
    }

    /// True once syncing has stopped. With no wedding date, it never does.
    static func hasEnded(wedding: String?, extended: Bool, now: Date) -> Bool {
        guard let wedding, let stops = stopsAt(wedding: wedding, extended: extended) else { return false }
        return now >= stops
    }

    /// Whole days of syncing left after today: 0 on the last day.
    static func daysLeft(wedding: String, extended: Bool, now: Date) -> Int? {
        guard let last = lastDay(wedding: wedding, extended: extended) else { return nil }
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: last).day
    }

    /// When each reminder goes off, with the days left it tells.
    static func reminders(wedding: String, extended: Bool) -> [(date: Date, daysLeft: Int)] {
        guard let last = lastDay(wedding: wedding, extended: extended) else { return [] }
        return reminderDaysLeft.compactMap { left in
            guard let day = calendar.date(byAdding: .day, value: -left, to: last),
                  let date = calendar.date(bySettingHour: reminderHour, minute: 0, second: 0, of: day)
            else { return nil }
            return (date, left)
        }
    }

    static func reminderText(daysLeft: Int, lastDay: Date) -> String {
        let day = lastDay.formatted(.dateTime.weekday(.wide).day().month(.wide))
        switch daysLeft {
        case 0: return "Syncing with your wedding team stops at the end of today. The plan stays on your phone."
        case 1: return "1 day of syncing with your wedding team left. It stops at the end of \(day)."
        default: return "\(daysLeft) days of syncing with your wedding team left. It stops at the end of \(day)."
        }
    }
}

/// The sync-end reminders on partners' and the coordinator's phones
/// (SRS R11.4f), scheduled on the phone like other reminders.
enum SyncEndReminders {
    nonisolated static let category = "sync-end"
    nonisolated static let extendAction = "keep-syncing"
    private static let prefix = "sync-end-"

    /// Registers the reminder's "Keep syncing 30 more days" action.
    static func registerCategory() {
        let extend = UNNotificationAction(identifier: extendAction, title: "Keep syncing 30 more days")
        let withExtend = UNNotificationCategory(identifier: category, actions: [extend], intentIdentifiers: [])
        UNUserNotificationCenter.current().setNotificationCategories([withExtend])
    }

    /// Replaces the reminders with ones for this team, or removes them.
    static func update(for state: GroupState?, wedding: String?, now: Date = .now) {
        let center = UNUserNotificationCenter.current()
        let ids = SyncEnd.reminderDaysLeft.map { prefix + String($0) }
        center.removePendingNotificationRequests(withIdentifiers: ids)
        guard let state, !state.removed, state.group.server != nil,
              state.role == .partner || state.role == .coordinator,
              let wedding, let last = SyncEnd.lastDay(wedding: wedding, extended: state.syncExtended ?? false)
        else { return }
        let canExtend = state.role == .partner && !(state.syncExtended ?? false)
        for reminder in SyncEnd.reminders(wedding: wedding, extended: state.syncExtended ?? false)
        where reminder.date > now {
            let content = UNMutableNotificationContent()
            content.title = "Wedding team sync"
            content.body = SyncEnd.reminderText(daysLeft: reminder.daysLeft, lastDay: last)
            content.sound = .default
            if canExtend { content.categoryIdentifier = category }
            let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: reminder.date)
            center.add(UNNotificationRequest(
                identifier: prefix + String(reminder.daysLeft), content: content,
                trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false)))
        }
    }
}
