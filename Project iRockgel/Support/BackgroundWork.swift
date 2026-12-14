//
//  BackgroundWork.swift
//  Project iRockgel
//

import BackgroundTasks
import Foundation
import SwiftData

/// Work done while the app is closed, when iOS gives it time: automatic
/// backups (SRS R10.6), cloud backups (SRS R11.7b), and, on the wedding day,
/// syncs with the wedding team (SRS R11.4).
///
/// iOS decides when, and may wait hours or skip a day if the phone is low on
/// power, so the same work also runs when the app opens (see `RootView`).
/// The identifier is listed in Info.plist.
enum BackgroundWork {
    static let refreshIdentifier = "dev.ej6612.rockgel.refresh"

    /// How often to ask for time on the wedding day: iOS's usual shortest wait.
    private static let weddingDaySyncInterval: TimeInterval = 15 * 60

    /// Asks iOS to wake the app around when the next piece of work is due.
    /// Asking again replaces the earlier request.
    static func scheduleNext(now: Date = .now) {
        let scheduler = BGTaskScheduler.shared
        guard let next = nextDue(now: now) else {
            scheduler.cancel(taskRequestWithIdentifier: refreshIdentifier)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: refreshIdentifier)
        request.earliestBeginDate = max(next, now.addingTimeInterval(15 * 60))
        try? scheduler.submit(request)
    }

    /// The soonest of the automatic backup, the cloud backup and the
    /// wedding day's syncs, or nil if none is coming.
    private static func nextDue(now: Date) -> Date? {
        var dates: [Date] = []
        if let interval = AutoBackup.frequency.interval {
            dates.append(AutoBackup.lastBackup.map { $0.addingTimeInterval(interval) } ?? now)
        }
        if let cloud = CloudBackup.nextDue() {
            dates.append(cloud)
        }
        if let day = TeamManager.shared.backgroundSyncDay {
            let calendar = Calendar.current
            if calendar.isDate(day, inSameDayAs: now) {
                dates.append(now.addingTimeInterval(weddingDaySyncInterval))
            } else if day > now {
                dates.append(calendar.startOfDay(for: day))
            }
        }
        return dates.min()
    }

    /// The work for one wake-up.
    static func runRefresh() async {
        let context = AppModelContainer.shared.mainContext
        await AutoBackup.runIfDue(in: context)
        await CloudBackup.runIfDue(in: context)
        if TeamManager.shared.isWeddingDay() {
            await TeamManager.shared.syncInBackground()
        }
        scheduleNext()
    }
}
