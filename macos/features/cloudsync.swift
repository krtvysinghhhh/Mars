import CryptoKit
import Foundation
import Security
import SwiftUI

/// Client-side AES-256-GCM encryption + HKDF key derivation for Mars Cloud Sync.
/// Never derives keys solely from public account IDs, never uploads raw keys to
/// Firestore, and never falls back to plaintext.
enum CloudSyncCrypto {
    static func randomBytes(_ count: Int) -> Data? {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        return status == errSecSuccess ? data : nil
    }

    /// Derive a 256-bit account sync key from the user's recovery passphrase + random salt + UID context.
    static func deriveKey(passphrase: String, salt: Data, uid: String) -> SymmetricKey {
        let ikm = SymmetricKey(data: Data(passphrase.utf8))
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: ikm,
            salt: salt,
            info: Data(("mars-e2ee-sync-v1:" + uid).utf8),
            outputByteCount: 32
        )
    }

    static func seal(
        plaintext: Data,
        key: SymmetricKey,
        recordId: String,
        category: String,
        saltBase64: String,
        revision: Int,
        deleted: Bool,
        deviceId: String
    ) throws -> FirebaseIdentity.EncryptedEnvelope {
        let nonce = AES.GCM.Nonce()
        let aad = Data("\(recordId)|\(category)|\(revision)".utf8)
        let sealed = try AES.GCM.seal(plaintext, using: key, nonce: nonce, authenticating: aad)
        return FirebaseIdentity.EncryptedEnvelope(
            recordId: recordId,
            category: category,
            ciphertext: sealed.ciphertext.base64EncodedString(),
            nonce: Data(nonce).base64EncodedString(),
            tag: sealed.tag.base64EncodedString(),
            salt: saltBase64,
            schemaVersion: 1,
            revision: revision,
            deleted: deleted,
            deviceId: deviceId,
            updatedAt: nil
        )
    }

    static func open(envelope: FirebaseIdentity.EncryptedEnvelope, key: SymmetricKey) throws -> Data {
        guard let ct = Data(base64Encoded: envelope.ciphertext),
              let nonceData = Data(base64Encoded: envelope.nonce),
              let tag = Data(base64Encoded: envelope.tag) else {
            throw FirebaseIdentity.Problem.invalid
        }
        let nonce = try AES.GCM.Nonce(data: nonceData)
        let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ct, tag: tag)
        let aad = Data("\(envelope.recordId)|\(envelope.category)|\(envelope.revision)".utf8)
        return try AES.GCM.open(box, using: key, authenticating: aad)
    }
}

/// Real account synchronization state machine and coordinator.
/// Never displays "Up to date" when pending local outbox changes remain.
@MainActor
final class CloudSyncCoordinator: ObservableObject {
    static let shared = CloudSyncCoordinator()

    enum SyncStatus: String {
        case upToDate = "Up to date"
        case synchronizing = "Synchronizing"
        case offline = "Offline"
        case changesPending = "Changes pending"
        case signInRequired = "Sign-in required"
        case recoveryRequired = "Recovery passphrase required"
        case storageLimitReached = "Storage limit reached"
        case paused = "Synchronization paused"
        case error = "Synchronization error"
    }

    @AppStorage("mars.cloudSync.enabled") var enabled = false
    @Published private(set) var status: SyncStatus = .signInRequired
    @Published private(set) var lastSyncedAt: Date?
    @Published private(set) var pendingCount = 0
    @Published private(set) var syncedRecordCount = 0
    @Published private(set) var detailMessage = ""
    @Published private(set) var activeAccountUID: String?

    private var syncKey: SymmetricKey?
    private var keySaltBase64: String?
    private var pendingPayloads: [String: (category: String, data: Data, revision: Int, deleted: Bool)] = [:]
    private let deviceId: String

    private init() {
        if let saved = UserDefaults.standard.string(forKey: "mars.sync.deviceId"), !saved.isEmpty {
            deviceId = saved
        } else {
            let fresh = "mac-" + UUID().uuidString.prefix(12)
            UserDefaults.standard.set(fresh, forKey: "mars.sync.deviceId")
            deviceId = fresh
        }
    }

    var hasRecoveryKey: Bool { syncKey != nil }

    /// Configure or unlock client-side encryption for `uid` using the user's recovery passphrase.
    func unlockEncryption(passphrase: String, uid: String, existingSaltBase64: String? = nil) -> Bool {
        let trimmed = passphrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 8 else {
            detailMessage = "Recovery passphrase must be at least 8 characters."
            return false
        }
        let salt: Data
        if let b64 = existingSaltBase64, let decoded = Data(base64Encoded: b64), decoded.count >= 16 {
            salt = decoded
        } else if let fresh = CloudSyncCrypto.randomBytes(16) {
            salt = fresh
        } else {
            return false
        }
        syncKey = CloudSyncCrypto.deriveKey(passphrase: trimmed, salt: salt, uid: uid)
        keySaltBase64 = salt.base64EncodedString()
        activeAccountUID = uid
        detailMessage = ""
        refreshStatus()
        return true
    }

    /// Strict account isolation: switching or signing out immediately drops key material and outbox.
    func resetForAccountChange(newUID: String?) {
        syncKey = nil
        keySaltBase64 = nil
        pendingPayloads.removeAll()
        pendingCount = 0
        syncedRecordCount = 0
        lastSyncedAt = nil
        activeAccountUID = newUID
        detailMessage = ""
        refreshStatus()
    }

    func queueRecord(id: String, category: String, payload: Data, revision: Int, deleted: Bool = false) {
        pendingPayloads[id] = (category, payload, revision, deleted)
        pendingCount = pendingPayloads.count
        refreshStatus()
    }

    func refreshStatus() {
        if activeAccountUID == nil {
            status = .signInRequired
        } else if !enabled {
            status = .paused
        } else if syncKey == nil {
            status = .recoveryRequired
        } else if pendingCount > 0 {
            status = .changesPending
        } else {
            status = .upToDate
        }
    }

    /// Push pending client-side encrypted envelopes and pull incremental updates from Firestore.
    func syncNow(login: FirebaseIdentity.Login) async {
        guard let firebase = FirebaseIdentity.current else {
            status = .error
            detailMessage = "Firebase configuration is not bundled in this build."
            return
        }
        guard enabled else {
            status = .paused
            return
        }
        guard let key = syncKey, let saltB64 = keySaltBase64 else {
            status = .recoveryRequired
            detailMessage = "Enter your recovery passphrase to encrypt and synchronize data."
            return
        }
        if activeAccountUID != login.uid {
            resetForAccountChange(newUID: login.uid)
            return
        }

        status = .synchronizing
        detailMessage = ""
        do {
            // 1. Push pending outbox records as AES-256-GCM envelopes.
            let snapshot = pendingPayloads
            for (recordId, item) in snapshot {
                let envelope = try CloudSyncCrypto.seal(
                    plaintext: item.data,
                    key: key,
                    recordId: recordId,
                    category: item.category,
                    saltBase64: saltB64,
                    revision: item.revision,
                    deleted: item.deleted,
                    deviceId: deviceId
                )
                try await firebase.commitEncryptedEnvelope(login, envelope: envelope)
                if pendingPayloads[recordId]?.revision == item.revision {
                    pendingPayloads.removeValue(forKey: recordId)
                }
            }
            pendingCount = pendingPayloads.count

            // 2. Pull incremental encrypted envelopes for this account.
            let remote = try await firebase.listEncryptedEnvelopes(login)
            syncedRecordCount = remote.count
            lastSyncedAt = Date()
            status = pendingCount == 0 ? .upToDate : .changesPending
        } catch FirebaseIdentity.Problem.offline {
            status = .offline
            detailMessage = "Offline. Local changes are safely queued and will sync on reconnect."
        } catch FirebaseIdentity.Problem.quota {
            status = .storageLimitReached
            detailMessage = "Firebase Spark daily quota reached. Local data is unaffected."
        } catch FirebaseIdentity.Problem.expired {
            status = .signInRequired
            detailMessage = "Session expired. Sign in again to resume sync."
        } catch {
            status = .error
            detailMessage = "Synchronization paused due to a server or encryption error. Local data is safe."
        }
    }
}
