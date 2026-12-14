//
//  VendorDraft.swift
//  Project iRockgel
//

import Foundation

/// A vendor's details while they are being edited (SRS 3.2.4). Nothing is
/// saved to the vendor until `apply(to:checklists:events:)`.
struct VendorDraft: Equatable {
    var name = ""
    var emoji = Vendor.defaultEmoji
    var phone = ""
    var isTextable = false
    var email = ""
    var address = ""
    var notes = ""
    /// The `id`s of the checklists to link (SRS 3.2.4.7).
    var linkedChecklistIDs: Set<UUID> = []
    /// The `id`s of the schedule events to link (SRS 3.2.4.7).
    var linkedEventIDs: Set<UUID> = []

    init() {}

    init(vendor: Vendor) {
        name = vendor.name
        emoji = vendor.emoji
        phone = vendor.phone
        isTextable = vendor.isTextable
        email = vendor.email
        address = vendor.address
        notes = vendor.notes
        linkedChecklistIDs = Set(vendor.checklists.map(\.id))
        linkedEventIDs = Set(vendor.events.map(\.id))
    }

    /// A vendor needs a name (SRS 3.2.4.1).
    var isValid: Bool {
        !name.trimmed.isEmpty
    }

    /// Links the checklist if it isn't linked, or unlinks it if it is.
    mutating func toggleLink(to checklist: Checklist) {
        if linkedChecklistIDs.contains(checklist.id) {
            linkedChecklistIDs.remove(checklist.id)
        } else {
            linkedChecklistIDs.insert(checklist.id)
        }
    }

    /// Links the event if it isn't linked, or unlinks it if it is.
    mutating func toggleLink(to event: Event) {
        linkedEventIDs.formSymmetricDifference([event.id])
    }

    /// Copies the draft into `vendor`.
    ///
    /// - Parameters:
    ///   - checklists: every checklist, to find the linked ones in.
    ///   - events: every event, to find the linked ones in.
    func apply(to vendor: Vendor, checklists: [Checklist], events: [Event]) {
        vendor.name = name.trimmed
        vendor.emoji = emoji
        vendor.phone = phone.trimmed
        // SRS R6.2d: only a phone number can receive texts.
        vendor.isTextable = isTextable && !phone.trimmed.isEmpty
        vendor.email = email.trimmed
        vendor.address = address.trimmed
        vendor.notes = notes.trimmed
        vendor.checklists = checklists.filter { linkedChecklistIDs.contains($0.id) }
        vendor.events = events.filter { linkedEventIDs.contains($0.id) }
    }
}
