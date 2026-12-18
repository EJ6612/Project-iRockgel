//
//  BackupArchive.swift
//  Project iRockgel
//

import Foundation

/// Why a backup couldn't be restored (SRS R10.4). Nothing is changed in any
/// of these cases.
nonisolated enum RestoreProblem: Error, Equatable {
    /// The file isn't a backup from this app.
    case notABackup
    /// Made by a newer version of the app; update the app first.
    case newerVersion
    /// The backup is encrypted and the recovery code is missing or wrong.
    case wrongRecoveryCode
    /// A cloud backup from an older version, encrypted with an account
    /// backup key that no longer exists.
    case wrongAccount
    /// The file is a backup but parts of it are missing or broken.
    case damaged

    /// What to tell the user, as on Android.
    var message: String {
        switch self {
        case .notABackup:
            "This file isn't a \(AppInfo.name) backup. Nothing was changed."
        case .newerVersion:
            "This backup was made by a newer version of \(AppInfo.name). Update the app, then try again."
        case .wrongRecoveryCode:
            "Wrong recovery code. Nothing was changed."
        case .wrongAccount:
            "This is a cloud backup from an older version of \(AppInfo.name), which can't be restored. Nothing was changed."
        case .damaged:
            "This backup is damaged and can't be restored. Nothing was changed."
        }
    }
}

/// Reads and writes backup files (SRS R10.1, R10.2): a .zip holding
/// manifest.json and either data.json or, when encrypted, data.json.enc.
nonisolated enum BackupArchive {
    static let manifestFile = "manifest.json"
    static let dataFile = "data.json"
    static let encryptedDataFile = "data.json.enc"

    // Limits on what is read, as on Android, so a damaged or hostile file
    // can't use up the phone's memory.
    private static let maxManifestBytes = 64 * 1024
    private static let maxDataBytes = 32 * 1024 * 1024
    private static let maxEntries = 16

    /// How the encryption is chosen when writing.
    enum Encryption {
        case unencrypted
        /// With this phone's recovery code (SRS R10.5).
        case recoveryCode(String, iterations: Int = BackupCrypto.defaultIterations)
        /// With the account's backup key, for a cloud backup (SRS R11.7h).
        case accountKey(Data)
    }

    /// A backup file of `data`.
    static func write(
        _ data: BackupData,
        encryption: Encryption,
        appVersion: String,
        createdAt: Date = .now
    ) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let dataBytes = try encoder.encode(data)

        let manifestEncryption: BackupEncryption?
        let payload: Data
        switch encryption {
        case .unencrypted:
            manifestEncryption = nil
            payload = dataBytes
        case let .recoveryCode(code, iterations):
            let salt = BackupCrypto.newSalt()
            manifestEncryption = BackupEncryption(iterations: iterations, salt: salt.base64EncodedString())
            payload = try BackupCrypto.encrypt(dataBytes, code: code, salt: salt, iterations: iterations)
        case let .accountKey(key):
            manifestEncryption = BackupEncryption(kdf: BackupFormat.kdfAccountKey)
            payload = try BackupCrypto.encrypt(dataBytes, key: key)
        }

        let manifest = BackupManifest(
            createdAt: BackupValues.timestamp(createdAt),
            appVersion: appVersion,
            encryption: manifestEncryption
        )
        return ZipArchive.write([
            ZipArchive.Entry(name: manifestFile, data: try encoder.encode(manifest)),
            ZipArchive.Entry(name: manifestEncryption == nil ? dataFile : encryptedDataFile, data: payload)
        ], modified: createdAt)
    }

    /// Reads a backup file, without decrypting it yet.
    ///
    /// - Throws: `RestoreProblem` if it isn't a backup, is from a newer app,
    ///   or is damaged.
    static func read(_ file: Data) throws -> OpenedBackup {
        let files: [String: Data]
        do {
            files = try ZipArchive.read(file, limits: [
                manifestFile: maxManifestBytes,
                dataFile: maxDataBytes,
                encryptedDataFile: maxDataBytes
            ], maxEntries: maxEntries)
        } catch ZipArchive.Problem.notAZip, ZipArchive.Problem.tooManyEntries {
            throw RestoreProblem.notABackup
        } catch {
            throw RestoreProblem.damaged
        }

        guard let manifestBytes = files[manifestFile],
              let manifest = try? JSONDecoder().decode(BackupManifest.self, from: manifestBytes),
              manifest.format == BackupFormat.name
        else { throw RestoreProblem.notABackup }

        guard manifest.version <= BackupFormat.version else { throw RestoreProblem.newerVersion }

        guard let encryption = manifest.encryption else {
            guard let data = files[dataFile] else { throw RestoreProblem.damaged }
            return OpenedBackup(manifest: manifest, payload: data)
        }
        // Only the methods this app knows; a newer one needs a newer app.
        guard encryption.cipher == BackupFormat.cipherAES256GCM,
              encryption.kdf == BackupFormat.kdfPBKDF2 || encryption.usesAccountKey
        else { throw RestoreProblem.newerVersion }
        if !encryption.usesAccountKey, !BackupCrypto.acceptedIterations.contains(encryption.iterations) {
            throw RestoreProblem.damaged
        }
        guard let sealed = files[encryptedDataFile] else { throw RestoreProblem.damaged }
        return OpenedBackup(manifest: manifest, payload: sealed)
    }
}

/// A backup file that has been read but not yet decrypted.
nonisolated struct OpenedBackup: Sendable {
    let manifest: BackupManifest
    fileprivate let payload: Data

    /// True if a recovery code, or for a cloud backup the account's backup
    /// key, is needed to read it.
    var isEncrypted: Bool {
        manifest.encryption != nil
    }

    /// True for a cloud backup, encrypted with an account's backup key.
    var needsAccountKey: Bool {
        manifest.encryption?.usesAccountKey == true
    }

    /// Decrypts, if needed, and reads the data.
    ///
    /// - Throws: `RestoreProblem.wrongRecoveryCode` if the code is missing
    ///   or wrong, `.wrongAccount` if a cloud backup's key is, or `.damaged`.
    func decode(recoveryCode: String? = nil, accountKey: Data? = nil) throws -> BackupData {
        let plain: Data
        if let encryption = manifest.encryption {
            if encryption.usesAccountKey {
                guard let accountKey else { throw RestoreProblem.wrongAccount }
                do {
                    plain = try BackupCrypto.decrypt(payload, key: accountKey)
                } catch {
                    throw RestoreProblem.wrongAccount
                }
            } else {
                guard let recoveryCode else { throw RestoreProblem.wrongRecoveryCode }
                guard let salt = Data(base64Encoded: encryption.salt) else { throw RestoreProblem.damaged }
                do {
                    plain = try BackupCrypto.decrypt(
                        payload, code: recoveryCode, salt: salt, iterations: encryption.iterations
                    )
                } catch {
                    throw RestoreProblem.wrongRecoveryCode
                }
            }
        } else {
            plain = payload
        }

        do {
            return try JSONDecoder().decode(BackupData.self, from: plain)
        } catch {
            throw RestoreProblem.damaged
        }
    }
}
