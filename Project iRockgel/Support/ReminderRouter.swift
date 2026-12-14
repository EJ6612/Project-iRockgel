//
//  ReminderRouter.swift
//  Project iRockgel
//

import Foundation
import Observation

/// An event or checklist to open, from a tapped reminder.
enum ReminderTarget: Equatable {
    case event(UUID)
    case checklist(UUID)
}

/// Opens the event or checklist whose reminder was tapped (SRS R9.4).
///
/// The app delegate sets `pending` when a reminder is tapped, whether the
/// app was running or not. The home screen then switches to the right tab,
/// and that tab's screen opens the item and clears `pending`.
@Observable
final class ReminderRouter {
    static let shared = ReminderRouter()

    /// Where each reminder keeps its item's `id`, in its `userInfo`.
    nonisolated static let eventIDKey = "eventID"
    nonisolated static let checklistIDKey = "checklistID"

    /// The item to open, until a screen has opened it.
    var pending: ReminderTarget?

    /// Takes the ids from a tapped reminder's `userInfo`.
    func open(eventID: String?, checklistID: String?) {
        if let eventID, let id = UUID(uuidString: eventID) {
            pending = .event(id)
        } else if let checklistID, let id = UUID(uuidString: checklistID) {
            pending = .checklist(id)
        }
    }
}
