//
//  BackgroundWork.swift
//  Project iRockgel
//

import BackgroundTasks
import Foundation

/// Work done while the app is closed, when iOS gives it time: automatic
/// backups (SRS R10.6).
///
/// iOS decides when, and may wait hours or skip a day if the phone is low on
/// power, so the same work also runs when the app opens (see `RootView`).
/// The identifier is listed in Info.plist.
enum BackgroundWork {
    static let refreshIdentifier = "dev.ej6612.rockgel.refresh"

    /// Asks iOS to wake the app around when the next piece of work is due.
    /// Asking again replaces the earlier request.
    static func scheduleNext(now: Date = .now) {
        let scheduler = BGTaskScheduler.shared
        guard let interval = AutoBackup.frequency.interval else {
            scheduler.cancel(taskRequestWithIdentifier: refreshIdentifier)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: refreshIdentifier)
        let next = AutoBackup.lastBackup.map { $0.addingTimeInterval(interval) } ?? now
        request.earliestBeginDate = max(next, now.addingTimeInterval(15 * 60))
        try? scheduler.submit(request)
    }

    /// The work for one wake-up.
    static func runRefresh() async {
        let context = AppModelContainer.shared.mainContext
        await AutoBackup.runIfDue(in: context)
        scheduleNext()
    }
}
