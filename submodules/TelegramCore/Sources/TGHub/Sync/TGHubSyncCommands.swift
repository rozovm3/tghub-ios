import Foundation

// TGHub Sync: what the application says to the engine and what the engine answers (core/src/engine/types.rs of
// tghub-sync-core). One command goes in, one output comes out; TGHubSyncContext.swift carries the output out.

/// How Telegram's list of sessions names this device: other devices show it when they ask whether to connect it.
struct TGHubSyncSession: Equatable, TGHubSyncCodable {
    static let maxText = 128

    /// 0 for the session itself, which does not know its own.
    let hash: UInt64
    let created: UInt64
    let apiId: UInt64
    let platform: String
    let deviceModel: String

    init(hash: UInt64, created: UInt64, apiId: UInt64, platform: String, deviceModel: String) {
        self.hash = hash
        self.created = created
        self.apiId = apiId
        self.platform = TGHubSyncSession.shortened(platform)
        self.deviceModel = TGHubSyncSession.shortened(deviceModel)
    }

    init(from reader: TGHubSyncReader) throws {
        try reader.structure(5)
        self.hash = try reader.uint()
        self.created = try reader.uint()
        self.apiId = try reader.uint()
        self.platform = try reader.text()
        self.deviceModel = try reader.text()
    }

    func write(to writer: TGHubSyncWriter) {
        writer.array(5)
        writer.uint(self.hash)
        writer.uint(self.created)
        writer.uint(self.apiId)
        writer.text(self.platform)
        writer.text(self.deviceModel)
    }

    private static func shortened(_ value: String) -> String {
        var result = value
        while result.utf8.count > TGHubSyncSession.maxText {
            result.removeLast()
        }
        return result
    }
}

struct TGHubSyncHeld: TGHubSyncCodable {
    /// Nil: texts.
    let kind: TGHubSyncMediaKind?
    let count: UInt32
    let bytes: UInt64

    init(kind: TGHubSyncMediaKind?, count: UInt32, bytes: UInt64) {
        self.kind = kind
        self.count = count
        self.bytes = bytes
    }

    init(from reader: TGHubSyncReader) throws {
        try reader.structure(3)
        self.kind = try reader.optional(TGHubSyncMediaKind.self)
        self.count = try reader.uint32()
        self.bytes = try reader.uint()
    }

    func write(to writer: TGHubSyncWriter) {
        writer.array(3)
        writer.optional(self.kind)
        writer.uint(self.count)
        writer.uint(self.bytes)
    }
}

enum TGHubSyncCommand {
    case tick
    case answer(task: UInt64, result: Data?)
    case listen(Bool)
    case resume
    /// `invite`: the token of the invitation; `member`: the secret of the same person's other account on the server.
    case create(invite: Data?, member: Data?, session: TGHubSyncSession)
    case join(code: String, session: TGHubSyncSession)
    case record(TGHubSyncMerged)
    case set(TGHubSyncSetting)
    case held([TGHubSyncHeld])
    /// The next page of what is saved, for a device that has just been connected or has to look at everything again.
    case show(Data?)
    case invite(Bool)
    case approve(Bool)
    case stopPairing
    case revoke(device: Data, ended: Bool, sinceMs: UInt64?)
    case leave
    case upload(target: TGHubSyncTarget, size: UInt64, content: Data, again: Bool)
    case download(TGHubSyncFile)
    case cancel(TGHubSyncTarget)
    case uploads(Bool)
    case cleanup
    case rewrap
    case usage

    /// The setting an encoded `set` is about; nil for any other command.
    static func settingKey(_ command: Data) -> TGHubSyncSettingKey? {
        let reader = TGHubSyncReader(command)
        guard (try? reader.variant()) == 21, (try? reader.structure(2)) != nil else {
            return nil
        }
        return try? reader.value(TGHubSyncSettingKey.self)
    }

    /// The read mark an encoded `record` passes on; nil for any other command.
    static func seen(_ command: Data) -> TGHubSyncSeen? {
        let reader = TGHubSyncReader(command)
        guard (try? reader.variant()) == 20, let merged = try? reader.value(TGHubSyncMerged.self), case let .seen(seen) = merged.body else {
            return nil
        }
        return seen
    }

    func encoded() -> Data {
        let writer = TGHubSyncWriter()
        switch self {
        case .tick:
            writer.variant(0)
            writer.nothing()
        case let .answer(task, result):
            writer.variant(1)
            writer.array(2)
            writer.uint(task)
            writer.optionalBytes(result)
        case let .listen(value):
            writer.variant(2)
            writer.bool(value)
        case .resume:
            writer.variant(3)
            writer.nothing()
        case let .create(invite, member, session):
            writer.variant(10)
            writer.array(3)
            writer.optionalBytes(invite)
            writer.optionalBytes(member)
            writer.value(session)
        case let .join(code, session):
            writer.variant(11)
            writer.array(2)
            writer.text(code)
            writer.value(session)
        case let .record(merged):
            writer.variant(20)
            writer.value(merged)
        case let .set(setting):
            writer.variant(21)
            writer.value(setting)
        case let .held(values):
            writer.variant(22)
            writer.list(values)
        case let .show(after):
            writer.variant(23)
            writer.optionalBytes(after)
        case let .invite(value):
            writer.variant(30)
            writer.bool(value)
        case let .approve(value):
            writer.variant(31)
            writer.bool(value)
        case .stopPairing:
            writer.variant(32)
            writer.nothing()
        case let .revoke(device, ended, sinceMs):
            writer.variant(33)
            writer.array(3)
            writer.bytes(device)
            writer.bool(ended)
            writer.optionalUInt(sinceMs)
        case .leave:
            writer.variant(34)
            writer.nothing()
        case let .upload(target, size, content, again):
            writer.variant(40)
            writer.array(5)
            writer.uint(UInt64(0))
            writer.value(target)
            writer.uint(size)
            writer.bytes(content)
            writer.bool(again)
        case let .download(file):
            writer.variant(41)
            writer.array(2)
            writer.uint(UInt64(0))
            writer.value(file)
        case let .cancel(target):
            writer.variant(42)
            writer.value(target)
        case let .uploads(value):
            writer.variant(43)
            writer.bool(value)
        case .cleanup:
            writer.variant(44)
            writer.nothing()
        case .rewrap:
            writer.variant(45)
            writer.nothing()
        case .usage:
            writer.variant(46)
            writer.nothing()
        }
        return writer.data
    }
}

// MARK: - Output

/// A row of the engine to keep, or to drop if there is no value.
struct TGHubSyncChange: TGHubSyncCodable {
    enum Kind: UInt64 {
        case plain = 0
        /// Keys: never saved as they are.
        case secret = 1
        /// Read only when the engine asks for it.
        case lazy = 2
    }

    let key: Data
    let value: Data?
    let kind: Kind

    init(from reader: TGHubSyncReader) throws {
        try reader.structure(3)
        self.key = try reader.byteString()
        self.value = try reader.optionalBytes()
        guard let kind = Kind(rawValue: try reader.uint()) else {
            throw TGHubSyncCodingError.malformed
        }
        self.kind = kind
    }

    func write(to writer: TGHubSyncWriter) {
        writer.array(3)
        writer.bytes(self.key)
        writer.optionalBytes(self.value)
        writer.uint(self.kind.rawValue)
    }
}

struct TGHubSyncTask: TGHubSyncCodable {
    enum Action {
        case send(body: Data, timeout: UInt32)
        case load([Data])
        case read(upload: TGHubSyncTarget?, blob: Data, offset: UInt64, length: UInt32)
    }

    let id: UInt64
    let replaces: UInt64?
    let action: Action

    init(from reader: TGHubSyncReader) throws {
        try reader.structure(3)
        self.id = try reader.uint()
        self.replaces = try reader.optionalUInt()
        switch try reader.variant() {
        case 0:
            try reader.structure(2)
            let body = try reader.byteString()
            self.action = .send(body: body, timeout: try reader.uint32())
        case 1:
            let count = try reader.array()
            var keys: [Data] = []
            for _ in 0 ..< count {
                keys.append(try reader.byteString())
            }
            self.action = .load(keys)
        case 2:
            try reader.structure(4)
            let upload = try reader.optional(TGHubSyncTarget.self)
            let blob = try reader.byteString(count: 16)
            let offset = try reader.uint()
            self.action = .read(upload: upload, blob: blob, offset: offset, length: try reader.uint32())
        default:
            throw TGHubSyncCodingError.malformed
        }
    }

    func write(to writer: TGHubSyncWriter) {
        writer.array(3)
        writer.uint(self.id)
        writer.optionalUInt(self.replaces)
        switch self.action {
        case let .send(body, timeout):
            writer.variant(0)
            writer.array(2)
            writer.bytes(body)
            writer.uint(timeout)
        case let .load(keys):
            writer.variant(1)
            writer.array(keys.count)
            for key in keys {
                writer.bytes(key)
            }
        case let .read(upload, blob, offset, length):
            writer.variant(2)
            writer.array(4)
            writer.optional(upload)
            writer.bytes(blob)
            writer.uint(offset)
            writer.uint(length)
        }
    }

    /// The answer to `load`: the values in the order of the keys.
    static func loaded(_ values: [Data?]) -> Data {
        let writer = TGHubSyncWriter()
        writer.array(values.count)
        for value in values {
            writer.optionalBytes(value)
        }
        return writer.data
    }
}

/// Something of this account's list is gone from the server without anybody having erased it.
enum TGHubSyncLost {
    case message(TGHubSyncTarget)
    case file(TGHubSyncTarget)
    case seen(peer: TGHubSyncPeer, root: UInt32?)
    case setting(TGHubSyncSettingKey)
}

struct TGHubSyncEngineDevice {
    let id: Data
    let session: TGHubSyncSession
    let joinedMs: UInt64
    let connected: Bool
    let this: Bool
    /// Here it was decided to disconnect it or to take back what it has written, and that is not done yet.
    let pending: Bool
}

/// What has happened to the recovery key. This version sets none.
enum TGHubSyncRecoveryChange: UInt64 {
    case set = 0
    case replaced = 1
    case dropped = 2
    /// It came from a device that is not trusted.
    case void = 3
}

/// Why connecting a device by a code has ended.
public enum TGHubSyncPairingFailure: UInt64 {
    case code = 0
    case timeout = 1
    case refused = 2
    case suspicious = 3
    case full = 4
}

enum TGHubSyncFileFailure: UInt64 {
    case gone = 0
    case wrong = 1
    case unreadable = 2
}

enum TGHubSyncLimit: UInt64 {
    case space = 0
    case user = 1
    case server = 2
    case chain = 3
    case spaces = 4
}

enum TGHubSyncDenial: UInt64 {
    case unknown = 0
    case removed = 1
    case blocked = 2
    case userDisabled = 3
    case notConfirmed = 4
}

enum TGHubSyncWarning {
    case server
    case restored(UInt64?)
    case moved(String)
    case noRoom(TGHubSyncLimit)
    case denied(TGHubSyncDenial)
    case inviteGone
    case withheld(Data)
    case silent(Data)
    case notUnderstood(Data)
    case notRemoved(Data)
    case noSnapshot
    case clock
    case unreadable(Data)
    case stillCounts(Data)
    /// `by` reports the log of the device `log` otherwise than this one has read it.
    case contradicts(log: Data, by: Data)
    /// These have changed the secret and not given it to this device.
    case leftOut([Data])
    /// So many records of this device never reached the server, and it has left.
    case unsent(UInt32)
    /// What was saved of Sync here was not whole.
    case notConnected
    /// These are disconnected as well: the one that is not trusted had connected them.
    case alsoRemoved([Data])
    /// It is disconnected, and as far as is known it had written nothing since the moment named.
    case nothingSince(Data)
}

enum TGHubSyncStop {
    case left
    case removed
    case fork
    /// The device whose log it is.
    case logFork(Data)
    case rollback
    case logLost
    case damaged
}

struct TGHubSyncUsage: Equatable {
    let blobs: UInt64
    let text: UInt64
    let user: UInt64
    let userLimit: UInt64?
}

enum TGHubSyncEvent {
    case merged(TGHubSyncMerged)
    case erased(TGHubSyncMerged)
    case returned(TGHubSyncMerged)
    case setting(TGHubSyncSetting)
    case hidden(TGHubSyncMessageKey)
    case reported
    case shown(Data?)
    /// `by`: it came from one of these devices.
    case gone(TGHubSyncLost, by: [Data])
    case synced
    case devices([TGHubSyncEngineDevice])
    case removed(device: Data, ended: Bool)
    case distrusted(device: Data)
    /// `by`: who did it; empty: the key itself.
    case recovery(TGHubSyncRecoveryChange, by: [Data])
    case member(Data)
    case deletedAfter(UInt32?)
    case code(String, untilMs: UInt64)
    case asks(TGHubSyncSession)
    case paired
    case pairingFailed(TGHubSyncPairingFailure)
    case uploaded(TGHubSyncFile)
    case part(blob: Data, offset: UInt64, data: Data)
    case downloaded(TGHubSyncFile)
    case fileFailed(TGHubSyncTarget, TGHubSyncFileFailure)
    case missing(TGHubSyncMerged)
    case usage(TGHubSyncUsage)
    case warning(TGHubSyncWarning)
    case stopped(TGHubSyncStop)

    init(from reader: TGHubSyncReader) throws {
        switch try reader.variant() {
        case 0:
            self = .merged(try reader.value(TGHubSyncMerged.self))
        case 1:
            self = .setting(try reader.value(TGHubSyncSetting.self))
        case 2:
            self = .hidden(try reader.value(TGHubSyncMessageKey.self))
        case 3:
            // What another device holds: no screen of this version compares it.
            try reader.skip()
            self = .reported
        case 4:
            self = .shown(try reader.optionalBytes())
        case 5:
            try reader.structure(3)
            let _ = try reader.uint()
            let lost = try TGHubSyncEvent.readLost(reader)
            self = .gone(lost, by: try TGHubSyncEvent.readIds(reader))
        case 6:
            self = .erased(try reader.value(TGHubSyncMerged.self))
        case 7:
            self = .returned(try reader.value(TGHubSyncMerged.self))
        case 10:
            try reader.nothing()
            self = .synced
        case 11:
            try reader.structure(2)
            try reader.skip()
            let count = try reader.array()
            var devices: [TGHubSyncEngineDevice] = []
            for _ in 0 ..< count {
                try reader.structure(6)
                let id = try reader.byteString(count: 16)
                let session = try reader.value(TGHubSyncSession.self)
                let joined = try reader.uint()
                let connected = try reader.bool()
                let this = try reader.bool()
                let pending = try reader.bool()
                devices.append(TGHubSyncEngineDevice(id: id, session: session, joinedMs: joined, connected: connected, this: this, pending: pending))
            }
            self = .devices(devices)
        case 12:
            try reader.structure(3)
            let device = try reader.byteString(count: 16)
            try reader.skip()
            self = .removed(device: device, ended: try reader.bool())
        case 13:
            self = .member(try reader.byteString(count: 32))
        case 14:
            self = .deletedAfter(try reader.optionalUInt32())
        case 15:
            try reader.structure(2)
            let device = try reader.byteString(count: 16)
            try reader.skip()
            self = .distrusted(device: device)
        case 16:
            try reader.structure(2)
            let change = try TGHubSyncEvent.readCode(reader, TGHubSyncRecoveryChange.self)
            self = .recovery(change, by: try TGHubSyncEvent.readIds(reader))
        case 20:
            try reader.structure(2)
            let code = try reader.text()
            self = .code(code, untilMs: try reader.uint())
        case 21:
            self = .asks(try reader.value(TGHubSyncSession.self))
        case 22:
            try reader.nothing()
            self = .paired
        case 23:
            self = .pairingFailed(try TGHubSyncEvent.readCode(reader, TGHubSyncPairingFailure.self))
        case 30:
            self = .uploaded(try reader.value(TGHubSyncFile.self))
        case 31:
            try reader.structure(3)
            let blob = try reader.byteString(count: 16)
            let offset = try reader.uint()
            self = .part(blob: blob, offset: offset, data: try reader.byteString())
        case 32:
            self = .downloaded(try reader.value(TGHubSyncFile.self))
        case 33:
            try reader.structure(2)
            let target = try reader.value(TGHubSyncTarget.self)
            self = .fileFailed(target, try TGHubSyncEvent.readCode(reader, TGHubSyncFileFailure.self))
        case 34:
            self = .missing(try reader.value(TGHubSyncMerged.self))
        case 35:
            try reader.structure(4)
            let blobs = try reader.uint()
            let text = try reader.uint()
            let user = try reader.uint()
            self = .usage(TGHubSyncUsage(blobs: blobs, text: text, user: user, userLimit: try reader.optionalUInt()))
        case 40:
            self = .warning(try TGHubSyncEvent.readWarning(reader))
        case 41:
            self = .stopped(try TGHubSyncEvent.readStop(reader))
        default:
            throw TGHubSyncCodingError.malformed
        }
    }

    private static func readCode<T: RawRepresentable>(_ reader: TGHubSyncReader, _ type: T.Type) throws -> T where T.RawValue == UInt64 {
        guard let value = T(rawValue: try reader.uint()) else {
            throw TGHubSyncCodingError.malformed
        }
        return value
    }

    private static func readIds(_ reader: TGHubSyncReader) throws -> [Data] {
        let count = try reader.array()
        var result: [Data] = []
        for _ in 0 ..< count {
            result.append(try reader.byteString(count: 16))
        }
        return result
    }

    private static func readLost(_ reader: TGHubSyncReader) throws -> TGHubSyncLost {
        switch try reader.variant() {
        case 0:
            return .message(try reader.value(TGHubSyncTarget.self))
        case 1:
            return .file(try reader.value(TGHubSyncTarget.self))
        case 2:
            try reader.structure(2)
            let peer = try reader.value(TGHubSyncPeer.self)
            return .seen(peer: peer, root: try reader.optionalUInt32())
        case 3:
            return .setting(try reader.value(TGHubSyncSettingKey.self))
        default:
            throw TGHubSyncCodingError.malformed
        }
    }

    private static func readWarning(_ reader: TGHubSyncReader) throws -> TGHubSyncWarning {
        switch try reader.variant() {
        case 0:
            try reader.nothing()
            return .server
        case 1:
            return .restored(try reader.optionalUInt())
        case 2:
            return .moved(try reader.text())
        case 3:
            return .noRoom(try TGHubSyncEvent.readCode(reader, TGHubSyncLimit.self))
        case 4:
            return .denied(try TGHubSyncEvent.readCode(reader, TGHubSyncDenial.self))
        case 5:
            try reader.nothing()
            return .inviteGone
        case 6:
            return .withheld(try reader.byteString(count: 16))
        case 7:
            return .silent(try reader.byteString(count: 16))
        case 8:
            return .notUnderstood(try reader.byteString(count: 16))
        case 9:
            return .notRemoved(try reader.byteString(count: 16))
        case 10:
            let _ = try reader.uint()
            return .noSnapshot
        case 11:
            try reader.nothing()
            return .clock
        case 12:
            return .unreadable(try reader.byteString(count: 16))
        case 13:
            return .stillCounts(try reader.byteString(count: 16))
        case 14:
            try reader.structure(2)
            let log = try reader.byteString(count: 16)
            return .contradicts(log: log, by: try reader.byteString(count: 16))
        case 15:
            return .leftOut(try TGHubSyncEvent.readIds(reader))
        case 16:
            return .unsent(try reader.uint32())
        case 17:
            try reader.nothing()
            return .notConnected
        case 18:
            return .alsoRemoved(try TGHubSyncEvent.readIds(reader))
        case 19:
            return .nothingSince(try reader.byteString(count: 16))
        default:
            throw TGHubSyncCodingError.malformed
        }
    }

    private static func readStop(_ reader: TGHubSyncReader) throws -> TGHubSyncStop {
        let number = try reader.variant()
        if number == 3 {
            return .logFork(try reader.byteString(count: 16))
        }
        try reader.skip()
        switch number {
        case 0:
            return .left
        case 1:
            return .removed
        case 2:
            return .fork
        case 4:
            return .rollback
        case 5:
            return .logLost
        case 7:
            return .damaged
        default:
            throw TGHubSyncCodingError.malformed
        }
    }
}

struct TGHubSyncOutput {
    let events: [TGHubSyncEvent]
    let changes: [TGHubSyncChange]
    let tasks: [TGHubSyncTask]
    let wakeMs: UInt64?
    /// Records that wait to be sent.
    let queued: UInt32

    init(data: Data) throws {
        let reader = TGHubSyncReader(data)
        try reader.structure(5)
        let count = try reader.array()
        var events: [TGHubSyncEvent] = []
        for _ in 0 ..< count {
            events.append(try TGHubSyncEvent(from: reader))
        }
        self.events = events
        self.changes = try reader.list(TGHubSyncChange.self)
        self.tasks = try reader.list(TGHubSyncTask.self)
        self.wakeMs = try reader.optionalUInt()
        self.queued = try reader.uint32()
        try reader.finish()
    }
}
