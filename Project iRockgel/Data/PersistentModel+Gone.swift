//
//  PersistentModel+Gone.swift
//  Project iRockgel
//

import SwiftData

extension PersistentModel {
    /// True once the record has been deleted. Its details must not be read
    /// then: SwiftData no longer has them, and reading them can crash.
    var isGone: Bool {
        isDeleted || modelContext == nil
    }
}
