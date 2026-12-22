//
//  AndroidBackupTests.swift
//  Project iRockgelTests
//

import Foundation
import SwiftData
import Testing
@testable import Project_iRockgel

/// A backup made on Android restores on iOS with identical data (SRS R10.8).
///
/// The two files below were written the way the Android app writes them
/// (`BackupArchive.write` and `BackupCrypto`, with Java's ZipOutputStream,
/// which compresses each entry, and javax.crypto): one plain, one encrypted
/// with the recovery code ABCD-EFGH-JKLM-NPQR-STUV-WXYZ.
@MainActor
struct AndroidBackupTests {
    static let plain = Data(base64Encoded: "UEsDBBQACAgIAOu7k10AAAAAAAAAAAAAAAANAAAAbWFuaWZlc3QuanNvbqtWSssvyk0sUbJSKspPzk5PzdFNSkzOLi1Q0lEqSy0qzszPU7Iy1FFKLkpNLElNcQQpNDIwMtM1NNI1tAwxNLIyMACiKKDyxIKCMJgOJQM9Ez0TA6Boal5yUWVBCVg0rzQnpxYAUEsHCL0s7xRlAAAAcgAAAFBLAwQUAAgICADru5NdAAAAAAAAAAAAAAAACQAAAGRhdGEuanNvbqVUXW4TMRC+CjKvsWTv//atpAJFAopaxAuqkNeeTUw3duR1aKsqN4AXOADH4FocgfHuprstINGQp+zMfN988+dbsnG21g2Qo1uyEc4bcKcGXos1WshxA9dktre/vbKD/Vys0XwFSmmzPBE+2CIW5ZQllOdkNyMteI++NtD6FXSoE+EuESakBOPntrFbt1BolzwgJNIsrdOAmPe3RAePRahDiOnTng6fErGOHNG8iMo4K2YE1vajxoCf3799Rq4B3XrUDe6DBIcB5mYkmo+WPRdnURwn0ZTr6xeyu0DDJ5Q7EZXVXMYijSivONBEpikt6zSmaZUJpjJZCsaR2GvfPMjVCbrXqrc8PWIMXWDUb444OIa23Cz+UhH+0UaBe6XN1kP7DGrrMG3MELptvV2fDQHHmNlsm2ZGGouk2pogbiU20ITGWB8aT866oYWysWpl3aRuVjHgdS5oWqdYN1ZKC1ECjepYJiqFrM7Z2OI3K+vt0olNP7LJhH6EjVpZE6JSbB7jXQc8XHtRhZZ5t4WAELrBkLAxSjlo2/5jr7QTKVcgLxvdTudTiqLKZaZoCklNExFXtJCRohxYvfdN5nOOQp8EivuECw/rCSkXURXKpKFOJM0DaaloaEmEKXANAukIP0DJCyeMwlvr1m3gArXvx8a2up8auyc0nF8v9KDk6sH1dqPQ3QhZ2a9gv2K9jruDeNetx0ttLvvknXHxiPvo92vxz5t1l3m+L/M/kh/QqvEm/iDgscUcrGB4c/vXc7Kfko9vGXlazo+fF8V4jOdiCWS6QjzPUpaw/re72P0CUEsHCGDse3tdAgAABwYAAFBLAQIUABQACAgIAOu7k129LO8UZQAAAHIAAAANAAAAAAAAAAAAAAAAAAAAAABtYW5pZmVzdC5qc29uUEsBAhQAFAAICAgA67uTXWDse3tdAgAABwYAAAkAAAAAAAAAAAAAAAAAoAAAAGRhdGEuanNvblBLBQYAAAAAAgACAHIAAAA0AwAAAAA=")!
    static let encrypted = Data(base64Encoded: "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")!
    static let code = "ABCD-EFGH-JKLM-NPQR-STUV-WXYZ"

    @Test func bothFilesHoldTheSameData() throws {
        let plain = try BackupArchive.read(Self.plain).decode(recoveryCode: nil)
        let encrypted = try BackupArchive.read(Self.encrypted).decode(recoveryCode: Self.code)
        #expect(plain == encrypted)
        #expect(throws: RestoreProblem.wrongRecoveryCode) {
            try BackupArchive.read(Self.encrypted).decode(recoveryCode: "ABCD-EFGH-JKLM-NPQR-STUV-WXY2")
        }
    }

    @Test func restoresWithIdenticalData() throws {
        let original = try BackupArchive.read(Self.encrypted).decode(recoveryCode: Self.code)
        let container = try ModelContainer(
            for: AppModelContainer.schema,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let defaults = try #require(UserDefaults(suiteName: "AndroidBackupTests-\(UUID().uuidString)"))
        try BackupStore.restore(BackupContents(original), restoreProfile: true, in: container.mainContext, defaults: defaults)

        // Backed up again on iOS, it holds what the Android backup held.
        let again = try BackupStore.collect(from: container.mainContext, defaults: defaults)
        #expect(again.profile == original.profile)
        #expect(again.settings == original.settings)
        #expect(Set(again.categories.map(\.id)) == Set(original.categories.map(\.id)))
        #expect(again.categories.sorted { $0.id < $1.id } == original.categories.sorted { $0.id < $1.id })
        #expect(again.events == original.events)
        #expect(again.vendors == original.vendors)
        #expect(again.checklists == original.checklists)
        #expect(again.checklistItems == original.checklistItems)
        #expect(again.checklistDates == original.checklistDates)
        #expect(Set(again.eventVendorLinks) == Set(original.eventVendorLinks))
        #expect(Set(again.eventChecklistLinks) == Set(original.eventChecklistLinks))
        #expect(Set(again.vendorChecklistLinks) == Set(original.vendorChecklistLinks))
        #expect(again.weddingColours == original.weddingColours)
    }
}
