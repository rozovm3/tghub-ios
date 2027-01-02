import CryptoKit
import Foundation
import Postbox
import Security
import SwiftSignalKit

// TGHub Sync: what it keeps on this device. Rows of bytes in the account's encrypted database (Postbox's
// TGHubSyncRows.swift), told apart by their first byte; the engine's secrets among them are wrapped with a key from the
// Keychain, which neither a backup nor iCloud carries to another device.

enum TGHubSyncRow {
    /// + the engine's key: a byte for the kind (`TGHubSyncChange.Kind`), then the value.
    static let engine = Data([0x01])
    /// Of these: the records that wait to be sent (QUEUE of engine/store.rs in the core), and the files (UPLOAD).
    static let engineQueue = engine + Data([0x71])
    static let engineUploads = engine + Data([0x75])
    static let meta = Data([0x02, 0x01])
    /// There only while this device is connected: the id of the account, for hooks that do not know it.
    static let active = Data([0x02, 0x02])
    /// The person's secret, wrapped, while the Keychain does not take it.
    static let member = Data([0x02, 0x03])
    /// When everything was the same here and on the server, and the last error (`TGHubSyncProgress`).
    static let progress = Data([0x02, 0x04])
    /// + a number of 8 bytes: what waits to be passed to the engine (`TGHubSyncOutboxItem`).
    static let outbox = Data([0x03])
    /// + message: a copy another device has erased, until it is deleted for good.
    static let stash = Data([0x04])
    /// + target: the media of a copy or version whose media another device has erased.
    static let stashedMedia = Data([0x05])
    /// + target: removed on this device only; it must not come back.
    static let hidden = Data([0x06])
    /// + the number of a local resource: the target it belongs to.
    static let resource = Data([0x07])
    /// + target: its file on the server (`TGHubSyncFile`).
    static let file = Data([0x08])
    /// + target: a record that waits for its chat to be known here.
    static let waiting = Data([0x09])
    /// + chat and topic: the last mark passed or received (`TGHubSyncSeen`).
    static let seen = Data([0x0a])
    /// + chat: everything saved in this chat until the moment in the value was removed here only.
    static let hiddenChat = Data([0x0b])
    /// + target: a record that waited for its chat and that another device has erased meanwhile.
    static let waitingAside = Data([0x0c])
    /// + target: what is hidden of it after a device was disconnected (`TGHubSyncGone`). It is kept until the user
    /// decides.
    static let gone = Data([0x0d])
    /// + a number of 8 bytes: an option of Ghost Mode another device has turned off, until the application is open.
    static let ghostOff = Data([0x0e])
    /// + setting: the last value the devices had in common, for those this device may have otherwise. The engine also
    /// tells what was so already.
    static let common = Data([0x0f])
    /// There while nothing is deleted by age, until the user has confirmed the terms: they may have come from a device that
    /// is not theirs. It outlives every connection.
    static let termsHeld = Data([0x10])
    /// + target: when what this device has saved itself was saved first, if another device was earlier. What is erased up
    /// to a moment goes by that; the time shown and counted here stays this device's own.
    static let captured = Data([0x11])
    /// + target: this device has saved a file of its own that the server has not had yet. Set in the transaction that saves
    /// the file. Such a file takes the place of a smaller one on the server, whichever of the two is known first; one that
    /// was there before does not.
    static let own = Data([0x12])
    /// + target: the larger file that is to take the place of the one loaded before, once it is here
    /// (`TGHubSyncReplacement`).
    static let replacement = Data([0x13])
    /// + target: its file is loaded because the user wants it, and has not come yet. The engine remembers only one of the
    /// messages with the same file, and what is loaded by itself is found without this.
    static let wanted = Data([0x14])
    /// + chat and topic: up to where another device has seen the kept copies (`TGHubSyncSeen`), whether or not Ghost Mode
    /// holds the reads back here.
    static let seenCopies = Data([0x15])
    // Not Sync's, and never removed with it: "Save Read Time" and "Save Last Seen" (TGHubTimesContext.swift).
    /// + person: when they read my messages.
    static let readTime = Data([0x16])
    /// + person: when they were certainly there.
    static let seenTime = Data([0x17])
    /// The last moment up to which everything had come.
    static let timesContact = Data([0x18])
    /// + person: when their account was created and the country of their number (TGHubRegistration.swift).
    static let registration = Data([0x19])
    /// + target: the user has cleared its file on this device, and the server has it (TGHubSyncClearing.swift). It is not
    /// loaded by itself any more. Sync's again, like all above the times.
    static let cleared = Data([0x1a])

    static func key(_ prefix: Data, _ value: TGHubSyncCodable) -> Data {
        return prefix + value.tghubSyncEncoded()
    }

    static func key(_ prefix: Data, number: Int64) -> Data {
        var result = prefix
        let value = UInt64(bitPattern: number)
        for shift in stride(from: 56, through: 0, by: -8) {
            result.append(UInt8(truncatingIfNeeded: value >> UInt64(shift)))
        }
        return result
    }

    static func number(_ data: Data) -> Int64? {
        let bytes = [UInt8](data)
        if bytes.count < 8 {
            return nil
        }
        var value: UInt64 = 0
        for byte in bytes.suffix(8) {
            value = (value << 8) | UInt64(byte)
        }
        return Int64(bitPattern: value)
    }

    /// For "Disconnect": all rows but those with something saved in them, which is hidden or waits for its chat, and the
    /// question about the terms.
    static func removeAll(_ rows: TGHubSyncRows) {
        self.removeConnection(rows)
        for prefix in [self.hidden, self.resource, self.hiddenChat] {
            rows.removeAll(prefix: prefix)
        }
    }

    /// The engine's own rows and what only makes sense with them. What was saved stays, also what is hidden or waits for its
    /// chat.
    static func removeConnection(_ rows: TGHubSyncRows, keepingEngine: Bool = false) {
        for prefix in [Data([0x02]), self.outbox, self.file, self.seen, self.ghostOff, self.common, self.captured, self.own, self.replacement, self.wanted, self.seenCopies, self.cleared] {
            rows.removeAll(prefix: prefix)
        }
        if !keepingEngine {
            rows.removeAll(prefix: self.engine)
        }
    }
}

/// A file that is loaded beside the one that is shown until then: the number of its resource, and which file it is.
struct TGHubSyncReplacement: Equatable {
    let fileId: Int64
    let blob: Data

    init(fileId: Int64, blob: Data) {
        self.fileId = fileId
        self.blob = blob
    }

    init?(_ data: Data) {
        guard data.count > 8, let fileId = TGHubSyncRow.number(Data(data.prefix(8))) else {
            return nil
        }
        self.fileId = fileId
        self.blob = Data(data.dropFirst(8))
    }

    var data: Data {
        return TGHubSyncRow.key(Data(), number: self.fileId) + self.blob
    }
}

/// What is hidden of a target since a device was disconnected, and what the user needs to decide about it.
struct TGHubSyncGone: Codable, Equatable {
    /// When it was hidden.
    var date: Int32
    /// The copy or version itself.
    var isMessage: Bool = false
    /// Its file only; the message stays.
    var isFile: Bool = false
    /// The devices it may have come from, as they call themselves.
    var devices: [String] = []

    init(date: Int32) {
        self.date = date
    }
}

struct TGHubSyncGoneSummary: Equatable {
    var count: Int = 0
    var devices: [String] = []
}

/// Something hidden since a device was disconnected, for the user to look at.
public struct TGHubSyncHiddenItem {
    public let id: Data
    /// Nil: this device does not know the chat.
    public let peer: EnginePeer?
    public let date: Int32
    public let text: String
    public let hasMedia: Bool
    /// The devices it may have come from, as they call themselves.
    public let devices: [String]
}

/// A warning kept until it is closed on the Sync screen.
public struct TGHubSyncNotice: Codable, Equatable {
    public enum Kind: String, Codable {
        case server
        case restored
        case noRoom
        case denied
        case withheld
        case silent
        case notUnderstood
        case notRemoved
        case stillCounts
        case unreadable
        case noSnapshot
        case clock
        case removedDevice
        case contradicts
        case leftOut
        case unsent
        case alsoRemoved
        case nothingSince
        /// The server does not know this account any more: another invitation is needed.
        case inviteGone
        /// A recovery key was set or replaced.
        case recovery
        /// There is none any more.
        case recoveryEnded
    }

    public let kind: Kind
    /// The device it is about, as it calls itself.
    public let device: String?
    /// For `restored` the moment the server went back to, if it is known; else when it was noticed.
    public let date: Int32
    /// Shown once as a window, if it is one of the important ones.
    public var wasShown: Bool = false

    public var isImportant: Bool {
        switch self.kind {
        case .restored, .withheld, .stillCounts, .leftOut, .alsoRemoved, .inviteGone, .recovery:
            return true
        default:
            return false
        }
    }
}

/// Why nothing is sent or read until the user decides.
public enum TGHubSyncStopReason: String, Codable {
    /// Another device has disconnected this one.
    case removed
    /// The server shows devices different things. The only reason `resume` is for.
    case fork
    /// The server has lost what this device wrote.
    case lost
    /// Sync's rows or keys on this device are gone or cannot be read.
    case damaged

    /// Everything of the connection was deleted here: the device has to be connected anew.
    public var isFinal: Bool {
        return self != .fork
    }

    /// Whether nothing may be deleted by age any more until the user has confirmed the terms: the user has not ended the
    /// connection, so whoever has may have set them too.
    var holdsTerms: Bool {
        return self.isFinal
    }

    init?(_ stop: TGHubSyncStop) {
        switch stop {
        case .left:
            return nil
        case .removed:
            self = .removed
        case .fork, .logFork, .rollback, .damaged:
            self = .fork
        case .logLost:
            self = .lost
        }
    }
}

/// A device of this account's space.
public struct TGHubSyncDevice: Codable, Equatable {
    public let id: Data
    /// As Telegram's list of sessions names it.
    public let name: String
    public let platform: String
    /// The login to Telegram.
    public let created: Int32
    let apiId: UInt64
    /// When it was connected to Sync.
    public let joined: Int32
    public let isThis: Bool
    public let isConnected: Bool
    /// This device has decided to disconnect it, or to undo what it has written, and the server has not taken it yet.
    public let isPending: Bool

    /// Whether this entry of Telegram's list of sessions is the same device: a session does not know its own number, so
    /// it is told by the rest.
    public func isSame(as session: RecentAccountSession) -> Bool {
        return Int64(session.creationDate) == Int64(self.created) && UInt64(clamping: session.apiId) == self.apiId && session.platform == self.platform && session.deviceModel == self.name
    }
}

/// A connection that has ended, for the time of an attempt to make another.
struct TGHubSyncEnded: Codable, Equatable {
    var host: String
    var serverKey: Data
    var stop: TGHubSyncStopReason
}

struct TGHubSyncMeta: Codable, Equatable {
    var host: String
    var serverKey: Data
    var isConnected: Bool = false
    var uploadsMedia: Bool = true
    var wifiOnly: Bool = true
    var downloadsMedia: Bool = true
    /// With a final reason there is nothing else but this row, so that the Sync screen can say what happened.
    var stop: TGHubSyncStopReason?
    var stopWasShown: Bool = false
    /// With `fork`: the device whose records came in two forms, if it is one.
    var stopDevice: String?
    /// Who is connected, as the engine said last: a warning may come before it says so again after a start.
    var devices: [TGHubSyncDevice] = []
    var notices: [TGHubSyncNotice] = []
    /// The server refuses this account until it is given another invitation.
    var needsInvitation: Bool = false
    var syncedAt: Int32 = 0
    var heldAt: Int32 = 0
    /// What another device has set differently and could not be told yet ("Ghost Mode was changed on another device").
    var ghostChanged: Bool = false
    /// While this device is being connected: what the Sync screen told before.
    var before: TGHubSyncEnded?
    /// The user is disconnecting this device and was told how much others have erased: it goes too. Otherwise it is shown
    /// again.
    var deletesErased: Bool?
    /// Which kinds of media are not saved has been told, or need not be: nil after an update from a version that could
    /// not tell it.
    var toldSkippedMedia: Bool?
    /// When this device was connected: what others had saved before is not unread here. For one that was connected with a
    /// version that did not know it, when the first one that does was started.
    var since: Int32?

    init(host: String, serverKey: Data) {
        self.host = host
        self.serverKey = serverKey
    }

    init(_ ended: TGHubSyncEnded) {
        self.init(host: ended.host, serverKey: ended.serverKey)
        self.stop = ended.stop
    }

    /// What is to be told again if an attempt to connect fails that begins now.
    var ended: TGHubSyncEnded? {
        if let stop = self.stop, stop.isFinal {
            return TGHubSyncEnded(host: self.host, serverKey: self.serverKey, stop: stop)
        }
        return self.before
    }

    /// After an attempt that has failed: as before it. Nil: there was nothing.
    var afterAttempt: TGHubSyncMeta? {
        guard let ended = self.ended else {
            return nil
        }
        var result = TGHubSyncMeta(ended)
        result.stopWasShown = true
        return result
    }

    /// Whether anything is saved, readable or not: what cannot be read is not the same as nothing.
    static func exists(_ rows: TGHubSyncRows) -> Bool {
        return rows.get(TGHubSyncRow.meta) != nil
    }

    static func read(_ rows: TGHubSyncRows) -> TGHubSyncMeta? {
        guard let data = rows.get(TGHubSyncRow.meta) else {
            return nil
        }
        return try? JSONDecoder().decode(TGHubSyncMeta.self, from: data)
    }

    func write(_ rows: TGHubSyncRows) {
        if let data = try? JSONEncoder().encode(self) {
            rows.set(TGHubSyncRow.meta, data)
        }
    }
}

// MARK: - What waits for the engine

/// Something saved, erased or set here that the engine has not been told of. It is written in the transaction that
/// saved the message, so that nothing is lost if the application ends.
struct TGHubSyncOutboxItem: Codable {
    enum Kind: Int32, Codable {
        /// A whole command, as it goes to the engine.
        case command = 0
        /// Kept copies: `ids` in the chat `peerId`. What they hold is read when it is their turn.
        case copies = 1
        /// The previous versions of the message `ids[0]` in the chat `peerId`.
        case versions = 2
        /// The file of the target in `data`.
        case upload = 3
    }

    var kind: Kind
    var peerId: Int64 = 0
    var ids: [Int32] = []
    var data: Data?
    /// The server has lost the file.
    var again: Bool = false

    init(kind: Kind) {
        self.kind = kind
    }

    static func command(_ command: TGHubSyncCommand) -> TGHubSyncOutboxItem {
        var result = TGHubSyncOutboxItem(kind: .command)
        result.data = command.encoded()
        return result
    }

    static func upload(_ target: TGHubSyncTarget, again: Bool) -> TGHubSyncOutboxItem {
        var result = TGHubSyncOutboxItem(kind: .upload)
        result.data = target.tghubSyncEncoded()
        result.again = again
        return result
    }
}

/// Which file a row of `engineUploads` is about: the kind, then `UploadRow` of engine/store.rs in the core.
func tghubSyncUploadTarget(_ row: Data) -> TGHubSyncTarget? {
    let reader = TGHubSyncReader(Data(row.dropFirst()))
    guard (try? reader.structure(4)) != nil, (try? reader.uint()) != nil else {
        return nil
    }
    return try? reader.value(TGHubSyncTarget.self)
}

/// Fires after a transaction has put something into an outbox; every host looks at its own.
let tghubSyncOutboxPipe = ValuePipe<Void>()

/// The account whose Sync this database belongs to; nil unless this device is connected.
func tghubSyncActiveAccount(_ transaction: Transaction) -> PeerId? {
    guard let value = transaction.tghubSyncRows?.get(TGHubSyncRow.active), let number = TGHubSyncRow.number(value) else {
        return nil
    }
    return PeerId(number)
}

/// Only while this device is connected (`tghubSyncActiveAccount`).
func tghubSyncEnqueue(_ items: [TGHubSyncOutboxItem], transaction: Transaction) {
    guard !items.isEmpty, let rows = transaction.tghubSyncRows else {
        return
    }
    var next: Int64 = 1
    if let last = rows.lastKey(prefix: TGHubSyncRow.outbox).flatMap(TGHubSyncRow.number) {
        next = last + 1
    }
    let encoder = JSONEncoder()
    for item in items {
        if let data = try? encoder.encode(item) {
            rows.set(TGHubSyncRow.key(TGHubSyncRow.outbox, number: next), data)
            next += 1
        }
    }
    transaction.afterCommit {
        tghubSyncOutboxPipe.putNext(Void())
    }
}

// MARK: - Keys

enum TGHubSyncKeychain {
    enum Value {
        case found(Data)
        case missing
        /// The Keychain cannot be read now, as before the first unlocking after a restart.
        case unavailable
    }

    private static let service = "TGHubSync"

    /// The folder of all accounts, set before anything is read.
    private static let rootPath = Atomic<String?>(value: nil)

    static func setRootPath(_ path: String) {
        let _ = self.rootPath.swap(path)
    }

    /// The Keychain outlives the application, its files do not: without this file, which is made before the first entry,
    /// all entries are of an earlier installation and are deleted. False if that cannot be done now.
    private static func forgetEarlierInstallation() -> Bool {
        guard let path = self.markerPath else {
            return false
        }
        if access(path, F_OK) == 0 {
            return true
        }
        if errno != ENOENT {
            // Not read is not the same as not there.
            return false
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: self.service,
            kSecAttrSynchronizable as String: false
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    private static var markerPath: String? {
        return self.rootPath.with { $0 }.map { $0 + "/tghub-sync-keys" }
    }

    private static func makeMarker() -> Bool {
        guard let path = self.markerPath else {
            return false
        }
        if FileManager.default.fileExists(atPath: path) {
            return true
        }
        return FileManager.default.createFile(atPath: path, contents: Data(), attributes: nil)
    }

    private static func query(_ name: String) -> [String: Any] {
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: self.service,
            kSecAttrAccount as String: name,
            kSecAttrSynchronizable as String: false
        ]
    }

    static func read(_ name: String) -> Value {
        guard self.forgetEarlierInstallation() else {
            return .unavailable
        }
        var query = self.query(name)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, !data.isEmpty {
            return .found(data)
        }
        return status == errSecItemNotFound ? .missing : .unavailable
    }

    /// If this fails, what was there before is still there.
    static func write(_ name: String, _ value: Data) -> Bool {
        guard self.forgetEarlierInstallation(), self.makeMarker() else {
            return false
        }
        let values: [String: Any] = [
            kSecValueData as String: value,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemUpdate(self.query(name) as CFDictionary, values as CFDictionary)
        if status != errSecItemNotFound {
            return status == errSecSuccess
        }
        let query = self.query(name).merging(values, uniquingKeysWith: { _, new in new })
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    static func remove(_ name: String) {
        let _ = SecItemDelete(self.query(name) as CFDictionary)
    }

    static func accountName(_ id: AccountRecordId) -> String {
        return "account-\(id.int64)"
    }

    /// The person's secret on a server: with it their other accounts need no invitation.
    static func memberName(serverKey: Data) -> String {
        return "member-" + serverKey.base64EncodedString()
    }
}

/// For the account being logged out (AccountManager.swift): its rows go with its database, this with them.
func tghubSyncForgetKeys(accountId: AccountRecordId) {
    TGHubSyncKeychain.remove(TGHubSyncKeychain.accountName(accountId))
}

/// Wraps the engine's secret rows for the database: AES-GCM of the system, bound to the row's key.
struct TGHubSyncWrapping {
    private let key: SymmetricKey

    init(key: Data) {
        self.key = SymmetricKey(data: key)
    }

    func wrap(_ value: Data, row: Data) -> Data? {
        return (try? AES.GCM.seal(value, using: self.key, authenticating: row))?.combined
    }

    func unwrap(_ value: Data, row: Data) -> Data? {
        guard let box = try? AES.GCM.SealedBox(combined: value) else {
            return nil
        }
        return try? AES.GCM.open(box, using: self.key, authenticating: row)
    }
}
