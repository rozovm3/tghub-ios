#if DEBUG

import Foundation
import Postbox

// TGHub Sync: the check of a debug build (Settings ▸ TGHub ▸ Sync ▸ "Self-Test"). The core checks its cryptography; here
// the encoding is compared with what the core itself writes, byte for byte, and with what must be refused. Neither the
// network nor the database is touched.

/// What does not agree, by name. Empty: all is well.
public func tghubSyncSelfTest() -> [String] {
    let test = TGHubSyncSelfTest()
    test.run()
    return test.failures + tghubSyncProgressSelfTest() + tghubTimesSelfTest() + tghubExceptionListSelfTest() + tghubRegistrationSelfTest()
}

private final class TGHubSyncSelfTest {
    private(set) var failures: [String] = []

    private func check(_ name: String, _ value: Bool) {
        if !value {
            self.failures.append(name)
        }
    }

    func run() {
        self.check("version \(TGHubSyncEngine.coreVersion)", TGHubSyncEngine.isSupported)
        let core = TGHubSyncEngine.selfTest()
        self.check("core \(core)", core == 0)
        self.checkCommands()
        self.checkSavingSettings()
        self.checkRecords()
        self.checkOutput()
        self.checkRefusals()
        self.checkTranslation()
        self.checkGhostMode()
        self.checkOwnEdits()
        self.checkShownCopies()
        self.checkRichMessages()
        self.checkSeenMarks()
        self.checkShownFirst()
        self.checkHiddenBadges()
        self.checkUnseenCopies()
        self.checkReadHere()
        self.checkDeletionNoticed()
        self.checkAccountOrder()
        self.checkLinks()
        self.checkMoving()
        self.checkEnds()
        self.checkErasedKinds()
        self.checkOwnFiles()
        self.checkReplacedFiles()
        self.checkCopyIds()
        self.checkEngine()
    }

    private static func bytes(_ hex: String) -> Data {
        var result = Data()
        var high: UInt8?
        for character in hex.utf8 {
            let digit: UInt8
            switch character {
            case 0x30 ... 0x39:
                digit = character - 0x30
            case 0x61 ... 0x66:
                digit = character - 0x61 + 10
            default:
                // A line break.
                continue
            }
            if let value = high {
                result.append(value << 4 | digit)
                high = nil
            } else {
                high = digit
            }
        }
        return result
    }

    private static func vector(_ name: String) -> Data {
        return TGHubSyncSelfTest.bytes(tghubSyncTestVectors[name] ?? "")
    }

    // MARK: - The values of the vectors

    private let peer = TGHubSyncPeer(kind: .channel, id: 1234567890)
    private let user = TGHubSyncPeer(kind: .user, id: 42)
    private let session = TGHubSyncSession(hash: 0xfedc_ba98_7654_3210, created: 1_700_000_000, apiId: 12345, platform: "iOS", deviceModel: "iPhone 15 Pro Max")
    private let ids = [TGHubSyncMessageId(date: 1_700_000_000, id: 7), TGHubSyncMessageId(date: 1_700_000_000, id: 300)]

    private var key: TGHubSyncMessageKey {
        return TGHubSyncMessageKey(peer: self.peer, date: 1_700_000_000, id: 70000)
    }

    /// Out of order, with one twice and two that do not fit, as in the vectors.
    private var text: TGHubSyncText {
        return TGHubSyncText(text: "Привет, \u{1F642} $TON!", entities: [
            TGHubSyncEntity(offset: 8, length: 2, kind: .customEmoji, id: UInt64.max - 4),
            TGHubSyncEntity(offset: 0, length: 6, kind: .textUrl, text: "https://example.org/"),
            TGHubSyncEntity(offset: 0, length: 6, kind: .bold),
            TGHubSyncEntity(offset: 0, length: 6, kind: .bold),
            TGHubSyncEntity(offset: 11, length: 4, kind: .cashtag),
            TGHubSyncEntity(offset: 15, length: 9, kind: .italic),
            TGHubSyncEntity(offset: 3, length: 0, kind: .italic)
        ])
    }

    private var versionKey: TGHubSyncVersionKey {
        return tghubSyncVersionKey(message: self.key, date: 1_700_000_050, text: self.text.text)
    }

    private var file: TGHubSyncFile {
        return TGHubSyncFile(target: .version(self.versionKey), blob: Data(repeating: 7, count: 16), size: 1 << 20, content: Data(repeating: 9, count: 32))
    }

    private var content: TGHubSyncContent {
        var content = TGHubSyncContent(text: self.text)
        content.from = self.user
        content.edited = 1_700_000_100
        content.topic = 5
        content.group = 1 << 40
        content.author = "A"
        content.viaBot = 43
        content.described = "\u{1F4CA} ?"
        content.media = TGHubSyncMedia(kind: .voice, size: 5_000_000_000, name: "a.ogg", mime: "audio/ogg", width: 640, height: 480, durationMs: 65_536, title: "T", performer: "P", spoiler: true, preview: Data([1, 2, 3]), waveform: Data(repeating: 0xff, count: 24))
        content.reply = TGHubSyncReply(peer: self.peer, id: 24, quote: TGHubSyncText(text: "q", entities: []))
        content.forward = TGHubSyncForward(from: self.user, name: "N", date: 1_600_000_000, id: 255, author: "S")
        content.views = 256
        content.reactions = [
            TGHubSyncReaction(kind: .emoji("\u{1F44D}"), count: 3),
            TGHubSyncReaction(kind: .custom(9), count: 1),
            TGHubSyncReaction(kind: .star(true), count: 65535)
        ]
        return content
    }

    private var records: [(String, TGHubSyncBody)] {
        let group = TGHubSyncMessageKey(peer: TGHubSyncPeer(kind: .group, id: 1), date: 1_700_000_000, id: 23)
        let empty = TGHubSyncContent(text: TGHubSyncText(text: "", entities: []))
        return [
            ("copy", .copy(TGHubSyncCopy(key: self.key, captured: 1_700_000_200, flags: TGHubSyncCopyFlags(rawValue: 255), content: self.content))),
            ("copyEmpty", .copy(TGHubSyncCopy(key: group, captured: 1_700_000_200, flags: .deleted, content: empty))),
            ("version", .version(TGHubSyncVersion(message: self.key, date: 1_700_000_050, captured: 1_700_000_100, text: self.text, media: nil))),
            ("eraseMessages", .eraseMessages(TGHubSyncEraseMessages(peer: TGHubSyncPeer(kind: .channel, id: 42), ids: [self.ids[1], self.ids[0], self.ids[1]], until: nil))),
            ("eraseVersions", .eraseVersions(TGHubSyncEraseVersions(peer: self.peer, keys: [self.versionKey], until: 1_700_000_300))),
            ("eraseMedia", .eraseMedia(TGHubSyncEraseMedia(peer: self.peer, ids: self.ids, kinds: [.sticker, .photo], until: nil))),
            ("eraseMediaUntil", .eraseMedia(TGHubSyncEraseMedia(peer: self.peer, ids: self.ids, kinds: [], until: 1_700_000_100))),
            ("ownClear", .ownClear(TGHubSyncOwnClear(peer: self.peer, last: self.ids[1], at: 1_700_000_400))),
            ("seen", .seen(TGHubSyncSeen(peer: self.peer, root: 12, last: self.ids[0]))),
            ("file", .file(self.file)),
            ("evict", .evict([Data(repeating: 7, count: 16), Data(repeating: 8, count: 16)]))
        ]
    }

    // MARK: - Checks

    /// What is stored is read again as it was, and what goes to other devices comes back the same.
    private func checkSavingSettings() {
        self.check("default saving settings", PreferencesEntry(TGHubMessageHistorySettings.default)?.get(TGHubMessageHistorySettings.self) == TGHubMessageHistorySettings.default)
        var settings = TGHubMessageHistorySettings.default
        settings.retention[TGHubChatKind.groups.rawValue] = TGHubRetention.month.rawValue
        settings.updateMedia(.publicGroups, { choice in
            choice.skipped = [.video, .file]
            choice.ahead = [.photo]
            choice.limit = 50
        })
        settings.mediaAheadWifiOnly = true
        self.check("saving settings", PreferencesEntry(settings)?.get(TGHubMessageHistorySettings.self) == settings)
        var other = TGHubMessageHistorySettings.default
        for (item, value) in settings.tghubSyncValues {
            other.tghubSyncApply(item, value)
        }
        self.check("what to save is shared", other.media(.publicGroups).skipped == [.video, .file] && !other.media(.publicGroups).saves(.file) && other.media(.publicGroups).saves(.photo))
        self.check("at once is not shared", other.media(.publicGroups).ahead.isEmpty && other.media(.publicGroups).limit == 10 && !other.mediaAheadWifiOnly)
        self.check("all are sent", !settings.tghubSyncValues.contains(where: { !$0.item.isKnownToCore }) && settings.tghubSyncValues.filter({ $0.item.isSkippedMedia }).count == TGHubMediaChatKind.allCases.count)
        // After an update only what is not saved is told once.
        let skipped = TGHubSyncCommand.set(TGHubSyncSetting(key: .saving(.mediaSkipPublicGroups), value: .number(UInt32(bitPattern: settings.media(.publicGroups).skipped.rawValue)))).encoded()
        self.check("skipped media are told once", tghubSyncSkippedMediaItems(settings).map(\.data) == [skipped] && tghubSyncSkippedMediaItems(.default).isEmpty)
    }

    private func checkCommands() {
        let commands: [(String, TGHubSyncCommand)] = [
            ("tick", .tick),
            ("answerNone", .answer(task: 1000, result: nil)),
            ("answer", .answer(task: 1, result: Data([1, 2]))),
            ("listen", .listen(true)),
            ("resume", .resume),
            ("create", .create(invite: Data(repeating: 1, count: 16), member: Data(repeating: 2, count: 32), session: self.session)),
            ("join", .join(code: "123-456", session: self.session)),
            ("held", .held([TGHubSyncHeld(kind: nil, count: 5, bytes: 1000), TGHubSyncHeld(kind: .sticker, count: 1, bytes: 1 << 33)])),
            ("showNone", .show(nil)),
            ("show", .show(Data(repeating: 5, count: 3))),
            ("invite", .invite(false)),
            ("approve", .approve(true)),
            ("stopPairing", .stopPairing),
            ("revoke", .revoke(device: Data(repeating: 3, count: 16), ended: false, sinceMs: 1_700_000_000_123)),
            ("leave", .leave),
            ("upload", .upload(target: .copy(self.key), size: 1 << 20, content: Data(repeating: 9, count: 32), again: true)),
            ("download", .download(self.file)),
            ("cancel", .cancel(.copy(self.key))),
            ("uploads", .uploads(true)),
            ("cleanup", .cleanup),
            ("rewrap", .rewrap),
            ("usage", .usage),
            ("setSaving", .set(TGHubSyncSetting(key: .saving(.keepChannels), value: .number(365)))),
            ("setMark", .set(TGHubSyncSetting(key: .saving(.deletedMark), value: .text("\u{1F9F9}")))),
            ("setGhost", .set(TGHubSyncSetting(key: .ghost(.lockOffline), value: .number(1)))),
            ("setException", .set(TGHubSyncSetting(key: .exception(self.user, .typing), value: .number(2))))
        ]
        for (name, command) in commands {
            self.check("command \(name)", command.encoded() == TGHubSyncSelfTest.vector(name))
        }
    }

    private func checkRecords() {
        for (name, body) in self.records {
            let vector = TGHubSyncSelfTest.vector(name)
            self.check("record \(name)", TGHubSyncCommand.record(TGHubSyncMerged(body)).encoded() == vector)
            // Two bytes of the command, then the record as it also comes in events.
            let record = Data(vector.dropFirst(2))
            guard let decoded = try? TGHubSyncMerged.tghubSyncDecoded(record) else {
                self.check("reading \(name)", false)
                continue
            }
            self.check("reading \(name)", decoded.tghubSyncEncoded() == record)
            var refused = true
            for count in 0 ..< record.count {
                if (try? TGHubSyncMerged.tghubSyncDecoded(Data(record.prefix(count)))) != nil {
                    refused = false
                }
            }
            self.check("a part of \(name)", refused)
            self.check("more than \(name)", (try? TGHubSyncMerged.tghubSyncDecoded(record + Data([0]))) == nil)
        }
    }

    private func checkOutput() {
        let vector = TGHubSyncSelfTest.vector("output")
        guard let output = try? TGHubSyncOutput(data: vector) else {
            self.check("output", false)
            return
        }
        self.check("events", output.events.count == tghubSyncTestEventCount)
        self.check("changes", output.changes.count == 3)
        if output.changes.count == 3 {
            self.check("change 0", output.changes[0].value == Data(repeating: 3, count: 40) && output.changes[0].kind == .plain)
            self.check("change 1", output.changes[1].value == nil && output.changes[1].kind == .secret)
            self.check("change 2", output.changes[2].value == Data() && output.changes[2].kind == .lazy)
        }
        self.check("wake", output.wakeMs == 1_700_000_001_000 && output.queued == 17)
        self.check("tasks", output.tasks.count == 3)
        for task in output.tasks {
            switch task.action {
            case let .send(body, timeout):
                self.check("sending", task.id == 9 && task.replaces == 8)
                self.check("sending what", body == Data(repeating: 1, count: 4) && timeout == 60)
            case let .load(keys):
                self.check("loading", task.id == 10 && task.replaces == nil)
                self.check("loading what", keys == [Data([1]), Data([2])])
            case let .read(upload, blob, offset, length):
                self.check("reading a file", upload == TGHubSyncTarget.copy(self.key) && blob == Data(repeating: 7, count: 16))
                self.check("reading where", offset == UInt64(1) << 32 && length == 65536)
            }
        }

        var found = 0
        for event in output.events {
            var isRight: Bool?
            switch event {
            case let .code(code, untilMs):
                isRight = code == "1234-5678" && untilMs == 1_700_000_600_000
            case let .asks(session):
                isRight = session == self.session
            case let .downloaded(file):
                isRight = file == self.file
            case let .part(blob, offset, data):
                isRight = blob == Data(repeating: 7, count: 16) && offset == 70_000 && data == Data(repeating: 1, count: 30)
            case let .devices(devices):
                if let device = devices.first, devices.count == 1 {
                    isRight = device.session == self.session && device.joinedMs == 1_700_000_000_000 && device.connected && !device.this && device.pending
                } else {
                    isRight = false
                }
            case let .removed(device, ended):
                isRight = device == Data(repeating: 3, count: 16) && ended
            case let .usage(usage):
                isRight = usage == TGHubSyncUsage(blobs: 1, text: 2, user: 3, userLimit: 4)
            case let .hidden(key):
                isRight = key == self.key
            case let .pairingFailed(failure):
                isRight = failure == .suspicious
            case let .gone(lost, by):
                if case let .message(target) = lost {
                    isRight = target == TGHubSyncTarget.copy(self.key) && by == [Data(repeating: 5, count: 16), Data(repeating: 6, count: 16)]
                }
            case let .recovery(change, by):
                if change == .replaced {
                    isRight = by.isEmpty
                } else if change != .dropped {
                    isRight = by == [Data(repeating: 5, count: 16)]
                }
            case let .warning(warning):
                switch warning {
                case let .moved(address):
                    isRight = address == "sync.example.org"
                case let .contradicts(log, by):
                    isRight = log == Data(repeating: 3, count: 16) && by == Data(repeating: 5, count: 16)
                case let .unsent(count):
                    isRight = count == 300
                case let .leftOut(devices), let .alsoRemoved(devices):
                    isRight = devices == [Data(repeating: 3, count: 16), Data(repeating: 5, count: 16)]
                case let .nothingSince(device):
                    isRight = device == Data(repeating: 3, count: 16)
                default:
                    break
                }
            default:
                break
            }
            if let isRight {
                found += 1
                self.check("value \(found)", isRight)
            }
        }
        self.check("values \(found)", found == 19)

        var refused = true
        for count in 0 ..< vector.count {
            if (try? TGHubSyncOutput(data: Data(vector.prefix(count)))) != nil {
                refused = false
            }
        }
        self.check("a part of the output", refused)
        // Anything may come of these but a crash.
        for index in 0 ..< vector.count {
            var changed = vector
            changed[index] ^= 0xff
            let _ = try? TGHubSyncOutput(data: changed)
        }
    }

    private func checkRefusals() {
        // Numbers longer than they need to be, one above 32 bits, neither yes nor no, a text that is not UTF-8.
        for hex in ["1800", "190001", "1a00000001", "1b0000000000000001", "1f", "20"] {
            self.check("number \(hex)", (try? TGHubSyncReader(TGHubSyncSelfTest.bytes(hex)).uint()) == nil)
        }
        self.check("number", (try? TGHubSyncReader(TGHubSyncSelfTest.bytes("1b0000000100000000")).uint32()) == nil)
        self.check("bool", (try? TGHubSyncReader(TGHubSyncSelfTest.bytes("02")).bool()) == nil)
        self.check("text", (try? TGHubSyncReader(TGHubSyncSelfTest.bytes("62c328")).text()) == nil)
        self.check("bytes", (try? TGHubSyncReader(TGHubSyncSelfTest.bytes("5bffffffffffffffff00")).byteString()) == nil)
        self.check("array", (try? TGHubSyncReader(TGHubSyncSelfTest.bytes("9bffffffffffffffff00")).array()) == nil)
        for value: UInt64 in [0, 23, 24, 0xff, 0x100, 0xffff, 0x1_0000, 0xffff_ffff, 0x1_0000_0000, UInt64.max] {
            let writer = TGHubSyncWriter()
            writer.uint(value)
            let reader = TGHubSyncReader(writer.data)
            self.check("number \(value)", (try? reader.uint()) == value && (try? reader.finish()) != nil)
        }
    }

    private func checkTranslation() {
        // To the entities of the application and back.
        let text = self.text
        let local = tghubSyncLocalEntities(text)
        self.check("entities", local.count == text.entities.count)
        self.check("entities and back", tghubSyncText(text.text, entities: local).tghubSyncEncoded() == text.tghubSyncEncoded())

        // A date has its flags also where it has no format, and comes back as Telegram gives it.
        let formats: [(MessageTextEntityType.DateTimeFormat?, String)] = [(nil, "0"), (.relative, "1"), (.full(timeFormat: .short, dateFormat: .long, dayOfWeek: true), "50")]
        for (format, flags) in formats {
            let dates = [MessageTextEntity(range: 0 ..< 1, type: .FormattedDate(format: format, date: 1_700_000_000))]
            let sent = tghubSyncText("a", entities: dates)
            self.check("date \(flags)", sent.entities.first?.text == flags)
            self.check("date \(flags) and back", tghubSyncLocalEntities(sent) == dates)
        }

        self.check("topic", tghubSyncTopic(threadId: 12, isForum: true) == 12)
        self.check("topic General", tghubSyncTopic(threadId: 1, isForum: true) == nil)
        self.check("topic no forum", tghubSyncTopic(threadId: 12, isForum: false) == nil && tghubSyncTopic(threadId: nil, isForum: true) == nil)
        let group = PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(1))
        let bot = PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(1))
        self.check("topic of a copy in a group", tghubSyncThreadId(topic: 12, peerId: group, isForum: true) == 12 && tghubSyncThreadId(topic: nil, peerId: group, isForum: true) == 1 && tghubSyncThreadId(topic: 12, peerId: group, isForum: false) == nil)
        self.check("topic of a copy with a bot", tghubSyncThreadId(topic: 12, peerId: bot, isForum: true) == 12 && tghubSyncThreadId(topic: nil, peerId: bot, isForum: true) == nil)

        self.check("version date", tghubVersionDate([], timestamp: 5) == 5)
        self.check("version date edited", tghubVersionDate([EditedMessageAttribute(date: 7, isHidden: false)], timestamp: 5) == 7)
        self.check("version date hidden", tghubVersionDate([EditedMessageAttribute(date: 7, isHidden: true)], timestamp: 5) == 7)

        let accountPeerId = PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(1000))
        if let id = tghubSyncMessageId(self.key, accountPeerId: accountPeerId) {
            self.check("message", tghubSyncMessageKey(id: id, timestamp: 1_700_000_000, accountPeerId: accountPeerId) == self.key)
        } else {
            self.check("message", false)
        }
        // Telegram's service chat, Saved Messages, a secret chat and ids that cannot be.
        let service = TGHubSyncMessageKey(peer: TGHubSyncPeer(kind: .user, id: 777000), date: 1, id: 1)
        self.check("service chat", tghubSyncMessageId(service, accountPeerId: accountPeerId) == nil)
        self.check("own chat", !tghubSyncShares(accountPeerId, accountPeerId: accountPeerId))
        self.check("secret chat", tghubSyncPeer(PeerId(namespace: Namespaces.Peer.SecretChat, id: PeerId.Id._internalFromInt64Value(5))) == nil)
        for id: UInt64 in [0, UInt64.max, 1 << 62] {
            self.check("chat \(id)", tghubSyncPeerId(TGHubSyncPeer(kind: .channel, id: id)) == nil)
        }
        for id: UInt32 in [0, UInt32.max, 1 << 31] {
            self.check("message \(id)", tghubSyncMessageId(TGHubSyncMessageKey(peer: self.peer, date: 1, id: id), accountPeerId: accountPeerId) == nil)
        }
    }

    private func checkGhostMode() {
        let off = TGHubGhostModeSettings()
        let on = off.withGhostMode(true)
        let all: [TGHubSyncGhostItem] = [.read, .stories, .online, .typing, .offline]
        let sent: (TGHubGhostModeSettings, TGHubGhostModeSettings, TGHubGhostModeScope, Bool) -> [TGHubSyncGhostItem: UInt32] = { from, to, scope, repeatsOn in
            var result: [TGHubSyncGhostItem: UInt32] = [:]
            for value in tghubSyncGhostValues(from: from, to: to, turnsOff: scope, repeatsOn: repeatsOn) {
                result[value.item] = value.value
            }
            return result
        }
        let everything: (UInt32) -> [TGHubSyncGhostItem: UInt32] = { value in
            var result: [TGHubSyncGhostItem: UInt32] = [:]
            for item in all {
                result[item] = value
            }
            return result
        }
        // What goes out.
        self.check("ghost on", sent(off, on, .thisDevice, true) == everything(1))
        self.check("ghost on again", sent(on, on, .thisDevice, true) == everything(1))
        self.check("ghost off here", sent(on, off, .thisDevice, false).isEmpty)
        self.check("ghost off everywhere", sent(on, off, .everywhere, false) == everything(0))
        self.check("ghost one off everywhere", sent(on, on.with(.typing, false), .everywhere, false) == [.typing: 0])
        self.check("ghost one on", sent(off, off.with(.online, true), .thisDevice, false) == [.online: 1])
        let locked = on.withLocked(.online, true)
        self.check("ghost locked stays", sent(locked, locked.withGhostMode(false), .everywhere, false)[.online] == nil)
        self.check("ghost locked not repeated", sent(locked, locked, .thisDevice, true)[.online] == nil)
        var delayed = on
        delayed.useScheduledMessages = true
        self.check("ghost others on", sent(on, delayed, .thisDevice, false) == [.scheduled: 1])
        self.check("ghost others off", sent(delayed, on, .everywhere, false).isEmpty)

        // What comes in.
        let change: (UInt32, UInt32?, TGHubGhostModeSettings, Bool, Bool) -> TGHubSyncGhostChange = { value, common, settings, isRepeating, isCatchingUp in
            return tghubSyncGhostChange(.online, value, common: common, settings: settings, isRepeating: isRepeating, isCatchingUp: isCatchingUp)
        }
        self.check("ghost comes on", change(1, 0, off, false, false) == .apply)
        self.check("ghost comes on while catching up", change(1, nil, off, false, true) == .apply)
        self.check("ghost on repeated", change(1, 1, off, true, false) == .apply && change(1, 1, off, false, false) == .apply && change(1, 1, on, false, false) == .forget)
        // In the background as well: it only waits until the application is open.
        self.check("ghost comes off", change(0, 1, on, false, false) == .wait && change(0, nil, on, false, false) == .wait)
        self.check("ghost still off elsewhere", change(0, 0, on, false, false) == .ignore)
        self.check("ghost off while catching up", change(0, 1, on, false, true) == .ignore)
        self.check("ghost off repeated", change(0, 1, on, true, false) == .ignore)
        self.check("ghost off locked", change(0, 1, locked, false, false) == .ignore)
        self.check("ghost off already", change(0, 1, off, false, false) == .ignore)
        self.check("ghost comes on again", change(1, 0, on, false, false) == .forget)
        self.check("ghost others come off", tghubSyncGhostChange(.scheduled, 0, common: 1, settings: delayed, isRepeating: false, isCatchingUp: false) == .ignore)
        self.check("ghost others come on", tghubSyncGhostChange(.scheduled, 1, common: 1, settings: on, isRepeating: false, isCatchingUp: false) == .apply)

        // When the application is open; one has been locked meanwhile.
        var settings = locked
        let options = tghubSyncTurnOff(all, in: &settings)
        let expected: Set<TGHubGhostModeOption> = [.readMessages, .readStories, .typing, .offline]
        self.check("ghost turned off", Set(options) == expected)
        self.check("ghost turned off, the settings", settings.dontSendOnline && !settings.dontReadMessages && !settings.dontSendTyping)
        self.check("ghost turned off twice", tghubSyncTurnOff(all, in: &settings).isEmpty)

        // The ghost in the title is this device's own.
        var hidden = on
        hidden.showGhostInTitle = false
        self.check("ghost in the title", on.isGhostInTitle && !off.isGhostInTitle && !hidden.isGhostInTitle && hidden.isGhostModeActive)
        self.check("ghost in the title not passed", sent(on, hidden, .everywhere, false).isEmpty && sent(hidden, on, .everywhere, false).isEmpty)
        self.check("ghost in the title by default", (try? JSONDecoder().decode(TGHubGhostModeSettings.self, from: Data("{}".utf8)))?.showGhostInTitle == true)

        // A text that differs from the saved one.
        var content = TGHubSyncContent(text: TGHubSyncText(text: "a", entities: []))
        self.check("same text", !tghubSyncIsOtherText(content, than: "a"))
        self.check("other text", tghubSyncIsOtherText(content, than: "ab") && tghubSyncIsOtherText(content, than: ""))
        content.described = "b"
        self.check("described", !tghubSyncIsOtherText(content, than: tghubSyncShownText(content)) && !tghubSyncIsOtherText(content, than: "a\n\nc") && tghubSyncIsOtherText(content, than: "ab"))
    }

    /// The badges of chats whose reads Ghost Mode holds back: of a chat by messages, of a forum by topics.
    private func checkHiddenBadges() {
        let read = PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(1))
        let partly = PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(2))
        let forum = PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(3))
        let other = PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(4))
        let tags = PeerSummaryCounterTags(rawValue: 0)
        let hidden = TGHubHiddenReadState(peers: [
            read: TGHubHiddenReadPeer(mark: 20, maxIncomingReadId: 10, serverCount: 7, hiddenCount: 7, groupId: nil, summaryTags: tags, isRemovedFromTotalUnreadCount: false),
            partly: TGHubHiddenReadPeer(mark: 20, maxIncomingReadId: 10, serverCount: 7, hiddenCount: 5, groupId: nil, summaryTags: tags, isRemovedFromTotalUnreadCount: false),
            forum: TGHubHiddenReadPeer(mark: 20, maxIncomingReadId: 0, serverCount: 1, hiddenCount: 1, groupId: nil, summaryTags: tags, isRemovedFromTotalUnreadCount: false, hiddenTopicCount: 3)
        ])
        let badges = hidden.unreadBadges([read: (7, false), partly: (7, true), forum: (3, false), other: (2, false)])
        self.check("badge of a read chat", badges[read] == nil)
        self.check("badge after the mark", badges[partly]?.0 == 2 && badges[partly]?.1 == true)
        self.check("badge of a read forum", badges[forum] == nil)
        self.check("badge of another chat", badges[other]?.0 == 2)
        self.check("new message after the mark", hidden.unreadBadges([read: (8, false)])[read]?.0 == 1)

        // The row of a topic that was never read on the server (`maxIncomingReadId` 0), by our mark.
        let state: (Int32, Int32) -> CombinedPeerReadState = { read, count in
            return CombinedPeerReadState(states: [(Namespaces.Message.Cloud, .idBased(maxIncomingReadId: read, maxOutgoingReadId: 0, maxKnownId: 1, count: count, markedUnread: false))])
        }
        let seen = TGHubHiddenReadPeer(mark: 20, maxIncomingReadId: 0, serverCount: 4, hiddenCount: 4, groupId: nil, summaryTags: tags, isRemovedFromTotalUnreadCount: false, visibleUnreadCount: 0)
        self.check("never read topic seen to its end", seen.isFullyHidden && seen.apply(state(0, 4))?.isUnread == false)
        self.check("never read topic with the group read up to the mark", seen.apply(state(20, 4))?.isUnread == false)
        self.check("topic read beyond the mark", seen.apply(state(21, 4)) == nil)
        let partlySeen = TGHubHiddenReadPeer(mark: 20, maxIncomingReadId: 0, serverCount: 4, hiddenCount: 3, groupId: nil, summaryTags: tags, isRemovedFromTotalUnreadCount: false, visibleUnreadCount: 1)
        self.check("never read topic seen in part", !partlySeen.isFullyHidden && partlySeen.apply(state(0, 4))?.count == 1)
        // Four unread, one of them deleted since: Telegram's count still holds it, the unseen copy takes its place.
        let withCopy = TGHubHiddenReadPeer(mark: 0, maxIncomingReadId: 0, serverCount: 4, hiddenCount: 1, groupId: nil, summaryTags: tags, isRemovedFromTotalUnreadCount: false, visibleUnreadCount: 3, copyCount: 1)
        self.check("never read topic with a copy", withCopy.apply(state(0, 4))?.count == 4 && withCopy.apply(state(20, 4))?.count == 4)
        self.checkBotTopics()

        // Seen up to the last but one: one message is left, in the topic and in the count of topics of the group.
        let forumTopic = TGHubReadMarkKey(peerId: forum, threadId: 7)
        let topicState: (TGHubHiddenReadPeer) -> TGHubHiddenReadState = { topic in
            return TGHubHiddenReadState(peers: [:], threads: [forumTopic: topic])
        }
        self.check("last message of a never read topic", topicState(partlySeen).unreadCount(peerId: forum, threadId: 7, count: 4) == 1 && !topicState(partlySeen).isFullyHidden(peerId: forum, threadId: 7))
        // All four seen, two came, the last of them was deleted: Telegram's count stays at six, the unseen copy counts.
        let deletedLast = TGHubHiddenReadPeer(mark: 20, maxIncomingReadId: 0, serverCount: 6, hiddenCount: 5, groupId: nil, summaryTags: tags, isRemovedFromTotalUnreadCount: false, visibleUnreadCount: 1, copyCount: 1)
        self.check("new message and a copy in a seen topic", topicState(deletedLast).unreadCount(peerId: forum, threadId: 7, count: 6) == 2 && deletedLast.apply(state(0, 6))?.count == 2)
        // Neither the topic nor its group was ever read: Telegram's count stands still when messages come.
        self.check("messages that are not counted", tghubUncountedUnread(unread: 2, count: 1) == 1 && tghubUncountedUnread(unread: 1, count: 0) == 1)
        self.check("messages that are counted", tghubUncountedUnread(unread: 2, count: 6) == 0 && tghubUncountedUnread(unread: 2, count: 2) == 0 && tghubUncountedUnread(unread: 0, count: 0) == 0)
        let uncounted = TGHubHiddenReadPeer(mark: 20, maxIncomingReadId: 0, serverCount: 0, hiddenCount: 0, groupId: nil, summaryTags: tags, isRemovedFromTotalUnreadCount: false, visibleUnreadCount: 2, uncountedCount: 1)
        self.check("row with messages that are not counted", topicState(uncounted).unreadCount(peerId: forum, threadId: 7, count: 1) == 2 && uncounted.apply(state(0, 1))?.count == 2)
        // Also with a read position, and with a count that the server has given as 0.
        self.check("row of a read topic with messages that are not counted", uncounted.apply(state(15, 1))?.count == 2 && uncounted.apply(state(15, 0))?.isUnread == true)
        // There is a gap after the mark: the messages that are there count at least.
        let afterGap = TGHubHiddenReadPeer(mark: 20, maxIncomingReadId: 0, serverCount: 0, hiddenCount: 0, groupId: nil, summaryTags: tags, isRemovedFromTotalUnreadCount: false, uncountedCount: 1, messageDelta: 1, chatDelta: 1)
        self.check("new message after a gap", topicState(afterGap).unreadCount(peerId: forum, threadId: 7, count: 0) == 1 && afterGap.apply(state(0, 0))?.isUnread == true && !topicState(afterGap).isFullyHidden(peerId: forum, threadId: 7))
        // The copies apart from them: a count that cannot be checked most likely holds them, but no message that is there.
        self.check("copies besides a count", tghubCopiesBesidesCount(1, isChecked: true, unread: 0, count: 4) == 1 && tghubCopiesBesidesCount(1, isChecked: false, unread: 0, count: 4) == 0 && tghubCopiesBesidesCount(3, isChecked: false, unread: 0, count: 1) == 2)
        self.check("copies besides messages after a gap", tghubCopiesBesidesCount(1, isChecked: false, unread: 1, count: 0) == 1 && tghubCopiesBesidesCount(1, isChecked: false, unread: 2, count: 2) == 1 && tghubCopiesBesidesCount(1, isChecked: false, unread: 1, count: 4) == 0)
        // A read of the group on another device reaches the messages that are not counted, not the topic's own count.
        self.check("read position of a topic", tghubTopicReadEdge(count: 0, readId: 0, mark: 20, groupReadId: 5) == 20 && tghubTopicReadEdge(count: 0, readId: 0, mark: 20, groupReadId: 21) == 21 && tghubTopicReadEdge(count: 1, readId: 0, mark: 20, groupReadId: 21) == 20)
        self.check("nothing unread in a topic", tghubTopicReadEdge(count: 0, readId: 10, mark: nil, groupReadId: 5) == nil && tghubTopicReadEdge(count: 1, readId: 10, mark: nil, groupReadId: 5) == 10)
        // "Read" of such a topic, by a menu or by the swipe, never marks it as unread.
        self.check("switch of the unread mark", tghubUnreadMarkValue(nil, hasUncountedUnread: true) == false && tghubUnreadMarkValue(nil, hasUncountedUnread: false) == nil)
        self.check("choice of the unread mark", tghubUnreadMarkValue(false, hasUncountedUnread: true) == false && tghubUnreadMarkValue(true, hasUncountedUnread: false) == true)

        // More was seen than was read for Telegram, and there is a gap after it: not at the read position. A mark that was reached
        // changes nothing.
        self.check("where a topic seen beyond its read position opens", tghubSeenTopicEdge(uncounted: 0, uncountedEdge: 20, count: 3, readId: 10, mark: 20) == 20 && tghubSeenTopicEdge(uncounted: 0, uncountedEdge: 20, count: 3, readId: 0, mark: 20) == 20 && tghubSeenTopicEdge(uncounted: 1, uncountedEdge: 25, count: 0, readId: 25, mark: 20) == 25)
        self.check("where Telegram opens a topic", tghubSeenTopicEdge(uncounted: 0, uncountedEdge: 20, count: 0, readId: 10, mark: 20) == nil && tghubSeenTopicEdge(uncounted: 0, uncountedEdge: 25, count: 3, readId: 25, mark: 20) == nil && tghubSeenTopicEdge(uncounted: 0, uncountedEdge: 1, count: 3, readId: 0, mark: 1) == nil)
        // Read up to 25 on another device, seen up to 20 here, 26 is unread: the mark stays for it, whatever Telegram's count is.
        let keepsMark: (Int32) -> Bool = { count in
            return tghubKeepsReachedTopicMark(visible: nil, hasUnread: true, count: count)
        }
        self.check("reached mark with an unread message", keepsMark(1) && keepsMark(0) && tghubKeepsReachedTopicMark(visible: 2, hasUnread: true, count: 2))
        // The count goes from 1 to 0 with the next list of topics: the row stays at one.
        let countedOnce: (Int32) -> Int32 = { count in
            let topic = TGHubHiddenReadPeer(mark: 25, maxIncomingReadId: 0, serverCount: 0, hiddenCount: 0, groupId: nil, summaryTags: tags, isRemovedFromTotalUnreadCount: false, visibleUnreadCount: 1, uncountedCount: tghubUncountedUnread(unread: 1, count: count))
            return topicState(topic).unreadCount(peerId: forum, threadId: 7, count: count)
        }
        self.check("message that Telegram counts for a moment", countedOnce(0) == 1 && countedOnce(1) == 1)
        // 26 and 27 were counted and have been deleted: the mark hides the 2 until the count is put right.
        self.check("reached mark with a wrong count", tghubKeepsReachedTopicMark(visible: 0, hasUnread: false, count: 2) && !tghubKeepsReachedTopicMark(visible: 2, hasUnread: false, count: 2))
        // 26 has been read as well: nothing holds the mark.
        self.check("reached mark that is done", !tghubKeepsReachedTopicMark(visible: nil, hasUnread: false, count: 0) && !tghubKeepsReachedTopicMark(visible: 0, hasUnread: false, count: 0) && !tghubKeepsReachedTopicMark(visible: nil, hasUnread: false, count: 2))
        // Seen up to 26, which is the newest stored message, and Telegram has told of 30: whether 27 to 30 are there has to be
        // known before its count is hidden.
        self.check("messages Telegram has told of", tghubCountedThreadRange(mark: 26, top: 26, known: 30) == 27 ... 30 && tghubCountedThreadRange(mark: 26, top: 31, known: 30) == 27 ... 31)
        self.check("nothing after the mark", tghubCountedThreadRange(mark: 26, top: 26, known: 26) == nil && tghubCountedThreadRange(mark: 26, top: 20, known: 0) == nil)
        // Seen up to 20, read up to 25 elsewhere, and Telegram has told of 26, which is not stored: the mark stays for it, also
        // when the next list of topics counts nothing.
        let mayMiss: (Int32, Bool, Bool, Int32) -> Bool = { known, hasGap, isKnownOwn, count in
            return tghubMayMissUnread(edge: 25, known: known, hasGap: hasGap, isKnownOwn: isKnownOwn, count: count)
        }
        self.check("reached mark with a message that is still to come", mayMiss(26, true, false, 1) && mayMiss(26, true, false, 0))
        // It was read, or deleted, or it is my own and nothing is counted before it.
        self.check("reached mark with nothing to come", !mayMiss(25, true, false, 1) && !mayMiss(26, false, false, 1) && !mayMiss(26, true, true, 0) && mayMiss(30, true, true, 4))
        // A chat without topics: seen up to 20, 30 was stored after a gap and deleted. The gap up to 30 is what counts.
        self.check("gap in a chat whose newest message was deleted", tghubCountedThreadRange(mark: 20, top: 20, known: 30) == 21 ... 30)
        self.check("where Read reads a topic to", tghubTopicReadId(top: 26, known: 30) == 30 && tghubTopicReadId(top: 31, known: 30) == 31 && tghubTopicReadId(top: nil, known: 30) == 30 && tghubTopicReadId(top: nil, known: 0) == nil)
        let hasMark: (Int32) -> Int32? = { readId in
            return TGHubHiddenReadPeer(mark: max(20, readId), maxIncomingReadId: 0, serverCount: 0, hiddenCount: 0, groupId: nil, summaryTags: tags, isRemovedFromTotalUnreadCount: false, visibleUnreadCount: 1, uncountedCount: 1).apply(state(readId, 0))?.count
        }
        self.check("row of a topic read beyond the mark", hasMark(25) == 1)
        // My own messages do not count, and the look at them goes on until something is found.
        self.check("unread message after an own one", tghubHasUnread([(id: 30, isIncoming: false), (id: 25, isIncoming: true)], after: 20) == true && tghubHasUnread([(id: 30, isIncoming: true)], after: 20) == true)
        self.check("no unread message", tghubHasUnread([(id: 30, isIncoming: false), (id: 20, isIncoming: true)], after: 20) == false && tghubHasUnread([(id: 30, isIncoming: false)], after: 20) == nil && tghubHasUnread([], after: 20) == nil)

        // The only unread topic is muted, and Telegram does not count it: the row shows it, muted, and "Read" has something to do.
        let mutedForum: (Bool?) -> TGHubHiddenReadState = { isRowMuted in
            return TGHubHiddenReadState(peers: [
                forum: TGHubHiddenReadPeer(mark: 20, maxIncomingReadId: 0, serverCount: 0, hiddenCount: 0, groupId: .root, summaryTags: tags, isRemovedFromTotalUnreadCount: false, hiddenTopicCount: 0, addedTopicCount: 1, isRowMuted: isRowMuted, messageDelta: 0, chatDelta: 0)
            ])
        }
        self.check("forum with a muted topic that is not counted", mutedForum(true).hasAddedUnread(peerId: forum) && mutedForum(true).hasAddedUnread(groupId: .root) && mutedForum(true).addedUnreadPeerIds == [forum] && !mutedForum(true).isUnread(peerId: forum, isUnread: false))
        let mutedRow = mutedForum(true).readCounters(peerId: forum, EnginePeerReadCounters(state: state(1, 0), isMuted: false))
        self.check("row of a forum with a muted topic", mutedRow.count == 1 && mutedRow.isMuted)
        let telegramRow = EnginePeerReadCounters(state: state(1, 1), isMuted: true)
        let rowIsMuted: (Bool?) -> Bool = { isRowMuted in
            let hidden = mutedForum(isRowMuted)
            return hidden.readCounters(entry: hidden.peers[forum], telegramRow).isMuted
        }
        self.check("row of a forum with an unmuted topic", !rowIsMuted(false) && rowIsMuted(true) && rowIsMuted(nil))
        // Muted by its own settings, as the screen of a community tells it: an unmuted topic changes nothing.
        self.check("muted forum with an unmuted topic", mutedForum(false).readCounters(peerId: forum, telegramRow).isMuted && mutedForum(false).readCounters(peerId: forum, telegramRow).count == 2)
        let unmutedChat = EnginePeerReadCounters(state: state(1, 1), isMuted: false)
        self.check("forum that is not muted", !mutedForum(false).readCounters(peerId: forum, unmutedChat).isMuted && !mutedForum(nil).readCounters(peerId: forum, unmutedChat).isMuted)
        self.check("nothing besides Telegram's count", !topicState(seen).hasAddedUnread(peerId: forum) && !topicState(seen).hasAddedUnread(groupId: .root) && topicState(seen).addedUnreadPeerIds.isEmpty)
        // Folders without read chats have what is unread by our own count alone, but as Telegram's own not for a muted topic.
        let onlyHere = TGHubHiddenReadState(peers: [
            forum: TGHubHiddenReadPeer(mark: 20, maxIncomingReadId: 0, serverCount: 0, hiddenCount: 0, groupId: .root, summaryTags: tags, isRemovedFromTotalUnreadCount: false, hiddenTopicCount: 0, addedTopicCount: 1, isRowMuted: false, messageDelta: 1, chatDelta: 1)
        ])
        self.check("chat for a folder without read ones", onlyHere.unreadOnlyHerePeerIds == [forum] && mutedForum(true).unreadOnlyHerePeerIds.isEmpty && topicState(seen).unreadOnlyHerePeerIds.isEmpty)

        // A group that counts messages goes out when all its unread topics were seen.
        let otherSeen = TGHubHiddenReadPeer(mark: 30, maxIncomingReadId: 10, serverCount: 2, hiddenCount: 2, groupId: nil, summaryTags: tags, isRemovedFromTotalUnreadCount: false, visibleUnreadCount: 0)
        self.check("all topics seen", tghubAreTopicsSeen([seen, otherSeen], isComplete: true, count: 9))
        self.check("one topic not seen", !tghubAreTopicsSeen([seen, nil], isComplete: true, count: 6) && !tghubAreTopicsSeen([seen, partlySeen], isComplete: true, count: 8))
        self.check("one topic with messages that are not counted", !tghubAreTopicsSeen([seen, uncounted], isComplete: true, count: 5) && !tghubAreTopicsSeen([seen, afterGap], isComplete: true, count: 5))
        self.check("no unread topic", !tghubAreTopicsSeen([], isComplete: true, count: 6))
        self.check("topics that are not known", !tghubAreTopicsSeen([seen, otherSeen], isComplete: false, count: 7) && tghubAreTopicsSeen([seen, otherSeen], isComplete: false, count: 6))
        // An application older than its data leaves them alone, one that is as new or newer opens them.
        self.check("newer data", tghubIsNewerData(userVersion: 26, supported: 25, tghubVersion: 1, tghubSupported: 1) && tghubIsNewerData(userVersion: 25, supported: 25, tghubVersion: 2, tghubSupported: 1))
        self.check("known data", !tghubIsNewerData(userVersion: 25, supported: 25, tghubVersion: 1, tghubSupported: 1) && !tghubIsNewerData(userVersion: 24, supported: 25, tghubVersion: nil, tghubSupported: 1) && !tghubIsNewerData(userVersion: nil, supported: 25, tghubVersion: nil, tghubSupported: 1))
        // Shown as one chat, what is left are the messages after what was seen of their topics, without my own.
        self.check("messages of a group left", tghubUnseenCount([(id: 21, isIncoming: true, seen: 30), (id: 22, isIncoming: true, seen: 0), (id: 23, isIncoming: false, seen: 0), (id: 31, isIncoming: true, seen: 30)]) == 2 && tghubUnseenCount([(id: 30, isIncoming: true, seen: 30)]) == 0)
        // It opens before the first message that was not seen, whatever was seen after it in other topics.
        let opened: [(id: Int32, isIncoming: Bool, seen: Int32)] = [(id: 21, isIncoming: true, seen: 30), (id: 22, isIncoming: false, seen: 0), (id: 23, isIncoming: true, seen: 0), (id: 24, isIncoming: true, seen: 30)]
        self.check("group opens at the unseen", tghubSeenId(opened, edge: 20, last: 24) == 22 && tghubSeenId(Array(opened.prefix(2)), edge: 20, last: 25) == 25 && tghubSeenId([], edge: 20, last: 20) == 20)
        let partlySeenGroup = TGHubHiddenReadPeer(mark: 30, maxIncomingReadId: 10, serverCount: 6, hiddenCount: 4, groupId: nil, summaryTags: tags, isRemovedFromTotalUnreadCount: false)
        self.check("group seen in part", partlySeenGroup.apply(state(10, 6))?.count == 2 && !partlySeenGroup.isFullyHidden)
        // The unseen copy still counts, in its topic and in the group.
        let seenWithCopy = TGHubHiddenReadPeer(mark: 20, maxIncomingReadId: 0, serverCount: 4, hiddenCount: 4, groupId: nil, summaryTags: tags, isRemovedFromTotalUnreadCount: false, visibleUnreadCount: 0, copyCount: 1)
        self.check("all topics seen but a copy", tghubAreTopicsSeen([seenWithCopy, otherSeen], isComplete: true, count: 6) && TGHubHiddenReadPeer(mark: 30, maxIncomingReadId: 10, serverCount: 6, hiddenCount: 6, groupId: nil, summaryTags: tags, isRemovedFromTotalUnreadCount: false, copyCount: 1).apply(state(10, 6))?.count == 1)
    }

    /// A bot with topics: what was seen in "All" was seen in its topics. Its row counts topics, "All" counts messages.
    private func checkBotTopics() {
        let bot = PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(5))
        let other = PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(6))
        var marks = TGHubReadMarks()
        marks.set(TGHubReadMarkKey(peerId: bot, threadId: 7), id: 30)
        marks.raiseTopics(peerId: bot, threadIds: [7, 8])
        self.check("topics without a mark of all", marks.keys.count == 1)
        marks.set(TGHubReadMarkKey(peerId: bot, threadId: nil), id: 20)
        marks.set(TGHubReadMarkKey(peerId: other, threadId: 9), id: 5)
        marks.raiseTopics(peerId: bot, threadIds: [7, 8])
        self.check("topics seen in all", marks.mark(peerId: bot, threadId: 7) == 30 && marks.mark(peerId: bot, threadId: 8) == 20)
        self.check("other marks stay", marks.mark(peerId: bot, threadId: nil) == 20 && marks.mark(peerId: other, threadId: 9) == 5 && marks.keys.count == 4)

        // "All" seen up to 20: a topic gets the mark of its own newest message up to there, if that is news.
        self.check("seen is recorded", tghubIsSeenRecorded(id: 5, mark: 9, mayHaveTopics: false, checked: nil) && tghubIsSeenRecorded(id: 9, mark: 9, mayHaveTopics: true, checked: 9))
        self.check("seen is news", !tghubIsSeenRecorded(id: 5, mark: nil, mayHaveTopics: false, checked: 9) && !tghubIsSeenRecorded(id: 10, mark: 9, mayHaveTopics: false, checked: nil))
        self.check("seen before its topic was known", !tghubIsSeenRecorded(id: 5, mark: 9, mayHaveTopics: true, checked: nil) && !tghubIsSeenRecorded(id: 9, mark: 12, mayHaveTopics: true, checked: 9))
        self.check("topic mark of all", tghubTopicMarkOfAll(seen: 20, newest: 18, own: nil, read: 10) == 18 && tghubTopicMarkOfAll(seen: 20, newest: 20, own: 18, read: 10) == 20)
        self.check("no topic mark of all", tghubTopicMarkOfAll(seen: 20, newest: 18, own: 18, read: 10) == nil && tghubTopicMarkOfAll(seen: 20, newest: 18, own: 19, read: 10) == nil && tghubTopicMarkOfAll(seen: 20, newest: 10, own: nil, read: 10) == nil && tghubTopicMarkOfAll(seen: 20, newest: 21, own: nil, read: 10) == nil)

        // Two topics unread, of five messages three seen in "All": one topic is left, and two messages.
        let tags = PeerSummaryCounterTags(rawValue: 0)
        let hidden = TGHubHiddenReadState(peers: [
            bot: TGHubHiddenReadPeer(mark: 20, maxIncomingReadId: 0, serverCount: 0, hiddenCount: 0, groupId: nil, summaryTags: tags, isRemovedFromTotalUnreadCount: false, hiddenTopicCount: 1, hiddenMessageCount: 3),
            other: TGHubHiddenReadPeer(mark: 20, maxIncomingReadId: 10, serverCount: 5, hiddenCount: 3, groupId: nil, summaryTags: tags, isRemovedFromTotalUnreadCount: false)
        ])
        self.check("row of a bot with topics", hidden.unreadCount(peerId: bot, count: Int32(2)) == 1 && hidden.isUnread(peerId: bot, isUnread: true))
        // Two messages more in a topic that is not counted: the row has one topic more, "All" has them in its own count.
        let topic = TGHubReadMarkKey(peerId: bot, threadId: 7)
        let uncounted = TGHubHiddenReadState(peers: [
            bot: TGHubHiddenReadPeer(mark: 20, maxIncomingReadId: 0, serverCount: 0, hiddenCount: 0, groupId: nil, summaryTags: tags, isRemovedFromTotalUnreadCount: false, hiddenTopicCount: 0, hiddenMessageCount: 3, copyCount: 1, addedTopicCount: 1)
        ], threads: [
            topic: TGHubHiddenReadPeer(mark: 20, maxIncomingReadId: 0, serverCount: 0, hiddenCount: 0, groupId: nil, summaryTags: tags, isRemovedFromTotalUnreadCount: false, visibleUnreadCount: 2, copyCount: 1, uncountedCount: 2)
        ])
        self.check("messages that are not counted in all of a bot", uncounted.messageCount(peerId: bot, count: 5) == 3 && uncounted.unreadCount(peerId: bot, count: Int32(0)) == 1 && uncounted.unreadCount(peerId: bot, threadId: 7, count: 0) == 3)
        self.check("all of a bot with topics", hidden.messageCount(peerId: bot, count: 5) == 2 && hidden.messageCount(peerId: other, count: 5) == 2)
    }

    /// Deleted messages that count as unread until their copies have been seen.
    private func checkUnseenCopies() {
        let chat = PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(1))
        let forum = PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(2))
        let secret = PeerId(namespace: Namespaces.Peer.SecretChat, id: PeerId.Id._internalFromInt64Value(3))
        let other = PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(4))

        // The list.
        let first = TGHubUnseenCopy(peerId: chat, threadId: nil, id: 10, timestamp: 100)
        let second = TGHubUnseenCopy(peerId: forum, threadId: 7, id: 11, timestamp: 90)
        var list = TGHubUnseenCopies()
        list.add([first, second, first])
        list.add([second])
        self.check("copies added once", list.copies == [first, second])
        let saved = (try? JSONEncoder().encode(list)).flatMap { try? JSONDecoder().decode(TGHubUnseenCopies.self, from: $0) }
        self.check("copies saved", saved == list)
        list.remove(Set([first.copyId]))
        self.check("copies removed", list.copies == [second])
        list.add((1 ... Int32(TGHubUnseenCopies.maxCount)).map { TGHubUnseenCopy(peerId: chat, threadId: nil, id: $0, timestamp: $0) })
        self.check("not too many copies", list.copies.count == TGHubUnseenCopies.maxCount && !list.copies.contains(second))

        // Which count as seen in a chat that is open.
        let secretCopy = TGHubUnseenCopy(peerId: secret, threadId: nil, id: 500, timestamp: 100)
        self.check("position of a copy", secretCopy.position == 100 && first.position == 10)
        let copy: (Int32) -> TGHubUnseenCopy = { id in
            return TGHubUnseenCopy(peerId: chat, threadId: nil, id: id, timestamp: id * 10)
        }
        let copyIds: ([Int32]) -> Set<MessageId> = { ids in
            return Set(ids.map { MessageId(peerId: chat, namespace: Namespaces.Message.TGHubDeleted, id: $0) })
        }
        let seen: ([Int32], TGHubShownCopies) -> [Int32] = { ids, shown in
            let copies = ids.map { copy($0) }
            return tghubSeenCopies(copies, counted: copies, shown: shown).map { $0.id }
        }
        self.check("copy on the screen", seen([10], .rows(copyIds([10]))) == [10])
        self.check("copy still to come into the list", seen([10], .rows(copyIds([]))).isEmpty && seen([10, 20], .rows(copyIds([10]))) == [10])
        self.check("copy above the screen", seen([10, 20], .rows(copyIds([20]))).isEmpty)
        self.check("copy above the screen comes on it", seen([10, 20], .rows(copyIds([10, 20]))) == [10, 20])
        self.check("copies between those on the screen", seen([10, 20, 30, 40], .rows(copyIds([10, 20, 40]))) == [10, 20])
        self.check("copy that does not count holds nothing back", tghubSeenCopies([copy(10), copy(20)], counted: [copy(20)], shown: .rows(copyIds([20]))) == [copy(20)])
        self.check("end of a chat", seen([10, 20, 30], .end(loaded: copyIds([10, 20, 30]), first: nil)) == [10, 20, 30])
        self.check("end of a chat with more before", seen([10, 20, 30], .end(loaded: copyIds([20, 30]), first: copy(20).index)) == [10, 20, 30])
        self.check("end of a chat with a copy to come", seen([10, 20, 30], .end(loaded: copyIds([10, 20]), first: nil)) == [10, 20])
        self.check("end of a chat with a copy to come above", seen([10, 20, 30], .end(loaded: copyIds([10, 30]), first: copy(10).index)) == [10])
        self.check("end of a chat with two copies to come", seen([5, 10, 20, 30, 40], .end(loaded: copyIds([10, 30]), first: copy(10).index)) == [5, 10])
        self.check("end of a chat that has no rows yet", seen([10, 20], .end(loaded: copyIds([]), first: nil)).isEmpty)
        let sameSecond = TGHubUnseenCopy(peerId: secret, threadId: nil, id: 7, timestamp: 100)
        self.check("secret copies of one second", tghubSeenCopies([secretCopy, sameSecond], counted: [secretCopy, sameSecond], shown: .rows(Set([secretCopy.copyId]))).isEmpty && tghubSeenCopies([secretCopy, sameSecond], counted: [secretCopy, sameSecond], shown: .rows(Set([secretCopy.copyId, sameSecond.copyId]))).count == 2)

        // The totals.
        let delta: (Int32, Bool, Int32) -> [Int32] = { count, isMarkedUnread, shown in
            let value = tghubTotalsDelta(count: count, isMarkedUnread: isMarkedUnread, shown: shown)
            return [value.messages, value.chats]
        }
        self.check("totals of a read chat", delta(0, false, 2) == [2, 1])
        self.check("totals of an unread chat", delta(3, false, 5) == [2, 0])
        self.check("totals of a hidden chat", delta(3, false, 0) == [-3, -1])
        self.check("totals of a chat marked by hand", delta(0, true, 2) == [1, 0] && delta(0, true, 0) == [0, 0])

        // The counts as shown.
        let tags = PeerSummaryCounterTags(rawValue: 1)
        let topic = TGHubReadMarkKey(peerId: forum, threadId: 7)
        let hidden = TGHubHiddenReadState(peers: [
            chat: TGHubHiddenReadPeer(mark: 20, maxIncomingReadId: 10, serverCount: 3, hiddenCount: 3, groupId: .root, summaryTags: tags, isRemovedFromTotalUnreadCount: false, copyCount: 2, isUnreadOnlyByCopies: true, messageDelta: -1, chatDelta: 0),
            other: TGHubHiddenReadPeer(mark: 0, maxIncomingReadId: 0, serverCount: 0, hiddenCount: 0, groupId: .root, summaryTags: tags, isRemovedFromTotalUnreadCount: true, copyCount: 2, isUnreadOnlyByCopies: true, messageDelta: 2, chatDelta: 1),
            forum: TGHubHiddenReadPeer(mark: 20, maxIncomingReadId: 0, serverCount: 0, hiddenCount: 0, groupId: .root, summaryTags: tags, isRemovedFromTotalUnreadCount: false, hiddenTopicCount: 1, copyCount: 5, addedTopicCount: 2, messageDelta: 0, chatDelta: 0)
        ], threads: [
            topic: TGHubHiddenReadPeer(mark: 20, maxIncomingReadId: 20, serverCount: 4, hiddenCount: 3, groupId: nil, summaryTags: PeerSummaryCounterTags(rawValue: 0), isRemovedFromTotalUnreadCount: false, visibleUnreadCount: 1, copyCount: 2)
        ])
        self.check("count with copies", hidden.unreadCount(peerId: chat, count: Int32(3)) == 2)
        self.check("count with copies and a new message", hidden.unreadCount(peerId: chat, count: Int32(4)) == 3)
        self.check("count with copies alone", hidden.unreadCount(peerId: other, count: Int32(0)) == 2)
        self.check("count of a forum with copies", hidden.unreadCount(peerId: forum, count: Int32(3)) == 4)
        self.check("count of a topic with copies", hidden.unreadCount(peerId: forum, threadId: 7, count: 4) == 3 && hidden.unreadCount(peerId: forum, threadId: 8, count: 4) == 4)
        self.check("unread by copies", hidden.isUnread(peerId: other, isUnread: false) && hidden.isUnread(peerId: chat, isUnread: true) && !hidden.isFullyHidden(peerId: chat))
        let badges = hidden.unreadBadges([chat: (3, false)])
        self.check("badges with copies", badges[chat]?.0 == 2 && badges[other]?.0 == 2 && badges[other]?.1 == true && badges[forum]?.0 == 2)
        let totals = hidden.totalUnreadState(ChatListTotalUnreadState(absoluteCounters: [tags: ChatListTotalUnreadCounters(messageCount: 10, chatCount: 3)], filteredCounters: [:]), groupId: .root)
        self.check("all chats with copies", totals.absoluteCounters[tags]?.messageCount == 11 && totals.absoluteCounters[tags]?.chatCount == 4)
        // The icon: a new message in a muted topic of a bot shows in its row alone, one in a group that was left (in no chat list)
        // nowhere. An archived chat counts in the archive.
        let iconState: (PeerGroupId?, Bool) -> TGHubHiddenReadState = { groupId, isTopicMuted in
            return TGHubHiddenReadState(peers: [
                forum: TGHubHiddenReadPeer(mark: 20, maxIncomingReadId: 0, serverCount: 0, hiddenCount: 0, groupId: groupId, summaryTags: tags, isRemovedFromTotalUnreadCount: false, hiddenTopicCount: 0, addedTopicCount: 1, isRowMuted: isTopicMuted, messageDelta: isTopicMuted ? 0 : 1, chatDelta: isTopicMuted ? 0 : 1)
            ])
        }
        let icon: (TGHubHiddenReadState, PeerGroupId) -> Int32 = { state, groupId in
            return state.totalUnreadState(ChatListTotalUnreadState(absoluteCounters: [:], filteredCounters: [tags: ChatListTotalUnreadCounters(messageCount: 10, chatCount: 3)]), groupId: groupId).filteredCounters[tags]?.messageCount ?? 0
        }
        self.check("icon with a new message in a topic", icon(iconState(.root, false), .root) == 11 && icon(iconState(.root, true), .root) == 10 && iconState(.root, true).unreadCount(peerId: forum, count: Int32(0)) == 1)
        self.check("icon with a group that was left", icon(iconState(nil, false), .root) == 10 && icon(iconState(Namespaces.PeerGroup.archive, false), .root) == 10 && icon(iconState(Namespaces.PeerGroup.archive, false), Namespaces.PeerGroup.archive) == 11)

        // The read states as shown.
        let state: (Int32, Int32) -> CombinedPeerReadState = { read, count in
            return CombinedPeerReadState(states: [(Namespaces.Message.Cloud, .idBased(maxIncomingReadId: read, maxOutgoingReadId: 0, maxKnownId: 30, count: count, markedUnread: false))])
        }
        self.check("state with hidden messages and copies", hidden.peers[chat]?.apply(state(10, 3))?.count == 2)
        self.check("state with copies alone", hidden.peers[other]?.apply(state(30, 0))?.count == 2)
        self.check("state of a topic with a wrong count", hidden.threads[topic]?.apply(state(20, 4))?.count == 3)
        let secretState = CombinedPeerReadState(states: [(Namespaces.Message.SecretIncoming, .indexBased(maxIncomingReadIndex: secretCopy.index, maxOutgoingReadIndex: secretCopy.index, count: 1, markedUnread: false))])
        self.check("secret state with copies", tghubAddingUnread(secretState, count: 2)?.count == 3)
    }

    /// Up to where "Read only for me" goes.
    private func checkReadHere() {
        let id: (Int32?, Int32, Int32, Bool) -> Int32? = { top, known, read, hasGap in
            return tghubReadHereId(top: top, known: known, read: read, edge: 40, hasGap: { _ in hasGap })
        }
        self.check("seen to the newest message", id(30, 30, 10, false) == 30 && id(30, 0, 10, false) == 30)
        // Telegram has told of 35: some up to it may be missing here, or it is one that was deleted.
        self.check("seen past a gap", id(30, 35, 10, true) == 35)
        self.check("seen to the newest message left", id(30, 35, 10, false) == 30)
        self.check("seen where nothing unread is stored", id(10, 35, 10, false) == 35 && id(nil, 35, 0, false) == 35)
        self.check("seen in a channel left", id(30, Int32.max - 1, Int32.max - 1, true) == 30)
        // 45 came after the tap.
        self.check("seen to what was known at the tap", id(30, 45, 10, true) == 40 && id(40, 45, 10, true) == 40)
        self.check("nothing to be seen", id(nil, 0, 0, true) == nil)
        let key: (Int64) -> TGHubReadMarkKey = { TGHubReadMarkKey(peerId: PeerId($0), threadId: nil) }
        var marks = TGHubReadMarks()
        for number in 1 ... 5 {
            marks.set(key(Int64(number)), id: 10)
        }
        // 1 and 2 were there; the newest of the others is 5.
        var limited = marks
        let dropped = limited.limit(to: 3, dropping: [key(3), key(4), key(5)])
        self.check("marks that were there stay", dropped == Set([key(3), key(4)]) && limited.keys == [key(1), key(2), key(5)])
        limited = marks
        self.check("room for all marks", limited.limit(to: 5, dropping: [key(3), key(4), key(5)]).isEmpty && limited == marks)
        self.check("seen without messages", tghubIsSeenWithoutMessages(mark: 35, known: 35) && !tghubIsSeenWithoutMessages(mark: 34, known: 35) && !tghubIsSeenWithoutMessages(mark: 35, known: 0))
    }

    /// The time in "Deletion noticed".
    private func checkDeletionNoticed() {
        let noticed: (Bool, Bool, Bool, Bool, Int32?) -> Int32? = { burnt, isDeleted, selfDestruct, isExpired, earlier in
            let facts = TGHubDeletedMessageAttribute(deletedAt: 500, originalNamespace: Namespaces.Message.Cloud, burnt: burnt, isDeleted: isDeleted, selfDestruct: selfDestruct, isExpired: isExpired)
            return tghubDeletionTime(facts, earlier: earlier)
        }
        self.check("deletion noticed here", noticed(false, true, false, false, nil) == 500)
        self.check("deletion noticed first elsewhere", noticed(false, true, false, false, 400) == 400 && noticed(false, true, false, false, 600) == 500)
        self.check("no deletion time of self-destructing media", noticed(true, false, true, false, nil) == nil && noticed(true, true, true, false, 400) == nil && noticed(true, true, false, false, nil) == nil && noticed(false, true, true, false, nil) == nil)
        self.check("timer that ran out is no deletion", noticed(false, true, false, true, nil) == nil)
        self.check("timer that ran out", tghubIsExpired(countdownBeginTime: 100, timeout: 60, at: 160) && tghubIsExpired(countdownBeginTime: 100, timeout: 60, at: 159) && !tghubIsExpired(countdownBeginTime: 100, timeout: 60, at: 158) && !tghubIsExpired(countdownBeginTime: 0, timeout: 60, at: 160) && !tghubIsExpired(countdownBeginTime: 100, timeout: Int32.max, at: 160))
    }

    /// Which overwrites of a message of mine leave a previous version.
    private func checkOwnEdits() {
        let edited: (Int32) -> [MessageAttribute] = { date in
            return [EditedMessageAttribute(date: date, isHidden: false)]
        }
        self.check("own edit", tghubIsOwnEdit(previousText: "a", previousAttributes: [], text: "b", attributes: edited(5)))
        self.check("own edit again", tghubIsOwnEdit(previousText: "b", previousAttributes: edited(5), text: "c", attributes: edited(9)))
        self.check("own edits in one second", tghubIsOwnEdit(previousText: "b", previousAttributes: edited(5), text: "c", attributes: edited(5)))
        self.check("own edit of the formatting", tghubIsOwnEdit(previousText: "b", previousAttributes: edited(5), text: "b", attributes: edited(9)))
        self.check("own edit told twice", !tghubIsOwnEdit(previousText: "b", previousAttributes: edited(5), text: "b", attributes: edited(5)))
        // As the server has stored what was sent, and a change that it does not call an edit.
        self.check("own message sent", !tghubIsOwnEdit(previousText: "a", previousAttributes: [], text: "a", attributes: []))
        self.check("own message changed quietly", !tghubIsOwnEdit(previousText: "a", previousAttributes: [], text: "b", attributes: [EditedMessageAttribute(date: 5, isHidden: true)]))

        // One that keeps the text and media, of anybody.
        self.check("late edit of the formatting", tghubMayBeEdit(previous: { [] }, attributes: edited(5)) && tghubMayBeEdit(previous: { edited(5) }, attributes: edited(9)))
        self.check("edit already known", !tghubMayBeEdit(previous: { edited(9) }, attributes: edited(9)) && !tghubMayBeEdit(previous: { edited(9) }, attributes: edited(5)))
        self.check("no edit of the formatting", !tghubMayBeEdit(previous: { [] }, attributes: []) && !tghubMayBeEdit(previous: { [] }, attributes: [EditedMessageAttribute(date: 5, isHidden: true)]))
    }

    /// A kept copy whose photo or video is not here, as the chat shows it.
    private func checkShownCopies() {
        let peerId = PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(1))
        let copy: (MessageId.Namespace, String, [MessageAttribute], [Media]) -> Message = { namespace, text, attributes, media in
            return Message(stableId: 1, stableVersion: 0, id: MessageId(peerId: peerId, namespace: namespace, id: 1), globallyUniqueId: nil, groupingKey: 7, groupInfo: nil, threadId: nil, timestamp: 1, flags: [.Incoming], tags: [], globalTags: [], localTags: [], customTags: [], forwardInfo: nil, author: nil, text: text, attributes: attributes, media: media, peers: SimpleDictionary(), associatedMessages: SimpleDictionary(), associatedMessageIds: [], associatedMedia: [:], associatedThreadInfo: nil, associatedStories: [:])
        }
        let facts = TGHubDeletedMessageAttribute(deletedAt: 5, originalNamespace: Namespaces.Message.Cloud)
        let bold = TextEntitiesMessageAttribute(entities: [MessageTextEntity(range: 1 ..< 3, type: .Bold)])
        let absent = TelegramMediaExpiredContent(data: .image)
        let deleted = Namespaces.Message.TGHubDeleted
        let stored = copy(deleted, "text", [facts, bold], [absent])
        let shown = stored.tghubShownCopy(languageCode: "en")
        // The note's sign takes two units.
        let note = TGHubStrings(languageCode: "en").absentMedia(.removed)
        let length = note.utf16.count + 1
        self.check("shown copy", shown.text == note + "\ntext" && shown.media.isEmpty && shown.tghubDeleted != nil && shown.id == stored.id && shown.groupingKey == nil)
        self.check("shown copy, the formatting", shown.textEntitiesAttribute?.entities == [MessageTextEntity(range: 0 ..< length - 1, type: .Italic), MessageTextEntity(range: length + 1 ..< length + 3, type: .Bold)])
        self.check("shown copy, as it is stored", shown.tghubStoredCopy === stored && stored.tghubStoredCopy === stored)
        self.check("shown copy without a text", copy(deleted, "", [facts], [absent]).tghubShownCopy(languageCode: "en").text == note)
        let whole = copy(deleted, "text", [facts], [])
        let live = copy(Namespaces.Message.Cloud, "text", [], [absent])
        self.check("shown as it is", whole.tghubShownCopy(languageCode: "en") === whole && live.tghubShownCopy(languageCode: "en") === live)
        self.check("absent media", stored.tghubAbsentMedia == .removed && copy(deleted, "", [TGHubDeletedMessageAttribute(deletedAt: 5, originalNamespace: Namespaces.Message.Cloud, mediaInfo: Data([1]))], [absent]).tghubAbsentMedia == .notHere && live.tghubAbsentMedia == nil)
    }

    /// A rich message: kept whole, compared, and told in words.
    private func checkRichMessages() {
        let photo = MediaId(namespace: Namespaces.Media.CloudImage, id: 1)
        let lost = MediaId(namespace: Namespaces.Media.CloudFile, id: 2)
        let none = InstantPageCaption(text: .empty, credit: .empty)
        let blocks: [InstantPageBlock] = [
            .heading(text: .plain("Title"), level: 1),
            .paragraph(.concat([.plain("See "), .bold(.url(text: .plain("here"), url: "https://example.org/", webpageId: nil)), .textCustomEmoji(fileId: 5, alt: "!")])),
            .list(items: [.text(.plain("one"), nil, nil), .blocks([.paragraph(.plain("two")), .paragraph(.plain("more"))], nil, true)], ordered: true),
            .image(id: photo, caption: InstantPageCaption(text: .plain("Caption"), credit: .empty), url: nil, webpageId: nil, spoiler: false),
            .divider,
            .document(id: lost, caption: none)
        ]
        let words = "Title\nSee here (https://example.org/)!\n1. one\n\u{2611} two\nmore\n\u{1F5BC}\nCaption\n\u{1F4CE}"
        let image = TelegramMediaImage(imageId: photo, representations: [], immediateThumbnailData: nil, reference: nil, partialReference: nil, flags: [])
        let page: ([InstantPageBlock], Bool) -> RichTextMessageAttribute = { blocks, isComplete in
            return RichTextMessageAttribute(instantPage: InstantPage(blocks: blocks, rawMedia: [photo: image], isComplete: isComplete, rtl: false, url: "", views: nil), fullInstantPage: nil)
        }
        let rich = page(blocks, true)
        self.check("rich message in words", rich.tghubPage.tghubText == words && tghubSyncDescription(rich) == words)
        self.check("rich message, the beginning", tghubSyncDescription(page(blocks, false)) == words + "\n\u{2026}" && tghubSyncDescription(page([], true)) == "\u{2026}")
        self.check("long description", tghubSyncShortened("abcdef", maxSize: 6) == "abcdef" && tghubSyncShortened("abcdefg", maxSize: 6) == "abc\u{2026}" && tghubSyncShortened("\u{1F4CE}\u{1F4CE}\u{1F4CE}", maxSize: 9) == "\u{1F4CE}\u{2026}")
        self.check("same rich message", tghubIsSamePage(rich, page(blocks, true)) && tghubIsSamePage(nil, nil))
        self.check("other rich message", !tghubIsSamePage(rich, page([.paragraph(.plain("Title"))], true)) && !tghubIsSamePage(rich, nil))
        let loaded = RichTextMessageAttribute(instantPage: page([.divider], false).instantPage, fullInstantPage: rich.instantPage)
        self.check("rich message loaded since", tghubIsSamePage(loaded, page([.divider], false)) && loaded.tghubKept({ $0 }).instantPage.blocks == blocks && loaded.tghubKept({ $0 }).fullInstantPage == nil)
        let without = rich.tghubKept(tghubUnkeptMedia)
        self.check("rich message without its files", without.instantPage.rawMedia.isEmpty && without.instantPage.blocks == blocks && without.instantPage.tghubLacksMedia)
        self.check("clearing the photos of a rich message", rich.tghubRemoving([.photos])?.removed.count == 1 && rich.tghubRemoving([.videos]) == nil)
        let whole = page([.image(id: photo, caption: none, url: nil, webpageId: nil, spoiler: false)], true)
        self.check("rich message shown as it is", tghubShownPage(whole, languageCode: "en") == nil)
        let shown = tghubShownPage(rich, languageCode: "en")
        self.check("rich message shown with a note", shown?.instantPage.blocks.count == blocks.count + 1 && shown === tghubShownPage(rich, languageCode: "en"))
    }

    /// A read mark of another device against the one here.
    private func checkSeenMarks() {
        self.check("mark where there is none", !tghubSyncKeepsOwnMark(nil, told: nil, received: 10))
        self.check("mark above mine", !tghubSyncKeepsOwnMark(5, told: nil, received: 10))
        self.check("mark below mine that they know", !tghubSyncKeepsOwnMark(20, told: 20, received: 10))
        self.check("mark below mine that is not passed on yet", tghubSyncKeepsOwnMark(20, told: 15, received: 17) && tghubSyncKeepsOwnMark(20, told: nil, received: 10))
        let outbox = [TGHubSyncOutboxItem.command(.listen(true)), TGHubSyncOutboxItem.command(.record(TGHubSyncMerged(.seen(TGHubSyncSeen(peer: self.peer, root: 12, last: self.ids[1])))))]
        let waiting = tghubSyncWaitingMarks(outbox)
        self.check("marks waiting to be passed on", waiting.count == 1 && waiting.first?.root == 12 && waiting.first?.last.id == self.ids[1].id)
        self.check("mark waiting stays", tghubSyncMark(own: 20, told: 20, received: 15, waiting: 20) == 20 && tghubSyncMark(own: 20, told: 20, received: 0, waiting: 20) == 20)
        self.check("mark waiting comes back", tghubSyncMark(own: 25, told: 25, received: 17, waiting: 20) == 20 && tghubSyncMark(own: 25, told: 25, received: 0, waiting: 20) == 20)
        self.check("mark goes down", tghubSyncMark(own: 25, told: 25, received: 17, waiting: nil) == 17 && tghubSyncMark(own: 25, told: 25, received: 0, waiting: nil) == nil)
        self.check("mark goes up", tghubSyncMark(own: 5, told: nil, received: 10, waiting: nil) == 10 && tghubSyncMark(own: nil, told: nil, received: 10, waiting: nil) == 10)
        self.check("mark like mine", !tghubSyncKeepsOwnMark(10, told: 5, received: 10))
        self.check("mark has moved", tghubSyncMarksDelay(sinceFirstMove: 0.0) == 0.5 && tghubSyncMarksDelay(sinceFirstMove: 1.5) == 0.5)
        self.check("mark goes on moving", tghubSyncMarksDelay(sinceFirstMove: 1.75) == 0.25 && tghubSyncMarksDelay(sinceFirstMove: 2.0) == 0.0 && tghubSyncMarksDelay(sinceFirstMove: 5.0) == 0.0)
    }

    /// The order of the downloads.
    private func checkShownFirst() {
        let items: [Int64] = [1, 2, 3, 4]
        let sorted = tghubSyncShownFirst(items, fileId: { $0 }, shown: Set([4, 2, 9]))
        self.check("shown first", sorted.first == [2, 4] && sorted.others == [1, 3])
        let same = tghubSyncShownFirst(items, fileId: { $0 }, shown: Set())
        self.check("nothing shown", same.first.isEmpty && same.others == items)
    }

    /// Not a part of Sync: the order of the accounts, checked here as this is the only self-test.
    private func checkAccountOrder() {
        let official: [Int64] = [10, 20, 30, 40]
        let sorted: ([Int64]) -> [Int64] = { order in
            return tghubAccountsInOrder(official, order: order, id: { $0 })
        }
        self.check("accounts without an order", sorted([]) == official)
        self.check("accounts in order", sorted([40, 10, 30, 20]) == [40, 10, 30, 20])
        self.check("new accounts last", sorted([30, 10]) == [30, 10, 20, 40])
        self.check("gone accounts", sorted([50, 30, 60, 10]) == [30, 10, 20, 40])
        self.check("one user twice", tghubAccountsInOrder(["b1", "a", "b2"], order: [2, 1], id: { $0.hasPrefix("a") ? 1 : 2 }) == ["b1", "b2", "a"])
        self.check("no accounts", tghubAccountsInOrder([], order: [1], id: { (id: Int64) in id }).isEmpty)

        self.check("forgetting accounts", tghubAccountOrder([40, 50, 10], keeping: Set(official)) == [40, 10])
        self.check("forgetting nothing", tghubAccountOrder([], keeping: Set(official)).isEmpty)

        self.check("moving down", tghubAccountOrder(official, movingFrom: 0, to: 2) == [20, 30, 10, 40])
        self.check("moving to the end", tghubAccountOrder(official, movingFrom: 1, to: 3) == [10, 30, 40, 20])
        self.check("moving up", tghubAccountOrder(official, movingFrom: 3, to: 0) == [40, 10, 20, 30])
        self.check("moving nowhere", tghubAccountOrder(official, movingFrom: 2, to: 2) == official && tghubAccountOrder(official, movingFrom: 0, to: 4) == official && tghubAccountOrder(official, movingFrom: -1, to: 0) == official)
    }

    private func checkLinks() {
        let id = String(repeating: "A", count: 43)
        let token = String(repeating: "A", count: 22)
        let join = "tghub-sync://join?h=sync.example.org&id=\(id)&t=\(token)"
        self.check("link", TGHubSyncInvitation(join)?.token == Data(count: 16))
        self.check("link of a server", TGHubSyncInvitation("tghub-sync://server?h=sync.example.org:8443&id=\(id)")?.serverKey == Data(count: 32))
        for wrong in [
            "https://sync.example.org/?id=\(id)&t=\(token)",
            "tghub-sync://join?h=sync.example.org&id=\(id)",
            "tghub-sync://join?h=sync.example.org&id=\(id)A&t=\(token)",
            "tghub-sync://join?h=a@sync.example.org&id=\(id)&t=\(token)",
            "tghub-sync://join?h=sync.example.org/x&id=\(id)&t=\(token)",
            "tghub-sync://join?h=a.org&h=b.org&id=\(id)&t=\(token)",
            "tghub-sync://join?h=&id=\(id)&t=\(token)"
        ] {
            self.check("wrong link", TGHubSyncInvitation(wrong) == nil)
        }
        let found = tghubSyncLinkEntities("(\(join)).", entities: nil)
        let expectedRange: Range<Int> = 1 ..< (1 + join.utf16.count)
        self.check("link in a text", found?.count == 1)
        self.check("range of a link in a text", found?.first?.range == expectedRange)
    }

    /// Where a server may say that it has moved to.
    private func checkMoving() {
        for host in ["localhost", "127.0.0.1:8443", "10.0.0.5", "172.16.0.1", "172.31.255.1:443", "192.168.1.2", "169.254.1.1", "100.64.0.1", "127.1", "nas", "nas.local", "sync.home.arpa:8443", "[::1]:8443", "[fd12::1]", "[fe80::1]", "[::ffff:192.168.1.2]"] {
            self.check("local \(host)", tghubSyncIsLocal(host: host))
        }
        for host in ["sync.example.org", "sync.example.org:8443", "8.8.8.8", "172.32.0.1", "192.169.1.1", "100.128.0.1", "[2001:db8::1]:443", "[::ffff:8.8.8.8]", "10.example.org", "local.example.org"] {
            self.check("not local \(host)", !tghubSyncIsLocal(host: host))
        }
        self.check("moves", tghubSyncMovedHost(from: "sync.example.org", to: "New.example.org:8443") == "new.example.org:8443")
        self.check("moves at home", tghubSyncMovedHost(from: "192.168.1.2:8443", to: "nas.local:8443") == "nas.local:8443")
        self.check("moves inwards", tghubSyncMovedHost(from: "sync.example.org", to: "192.168.1.2") == nil)
        self.check("moves outwards", tghubSyncMovedHost(from: "nas.local", to: "sync.example.org") == nil)
        self.check("moves without encryption", tghubSyncMovedHost(from: "nas.local", to: "localhost:8080") == nil)
        self.check("moves nowhere", tghubSyncMovedHost(from: "sync.example.org", to: "example.org/x") == nil && tghubSyncMovedHost(from: "sync.example.org", to: "") == nil)
    }

    /// The end of a connection, or of an attempt to make one, takes nothing that was saved.
    private func checkEnds() {
        let serverKey = Data(repeating: 1, count: 32)
        let otherKey = Data(repeating: 2, count: 32)
        self.check("first attempt", TGHubSyncMeta(host: "a.example.org", serverKey: serverKey).afterAttempt == nil)
        var ended = TGHubSyncMeta(host: "a.example.org", serverKey: serverKey)
        ended.stop = .removed
        var attempt = TGHubSyncMeta(host: "b.example.org", serverKey: otherKey)
        attempt.before = ended.ended
        let after = attempt.afterAttempt
        self.check("after an attempt", after?.stop == .removed && after?.host == "a.example.org" && after?.serverKey == serverKey)
        self.check("after an attempt, as it was", after?.stopWasShown == true && after?.isConnected == false)
        attempt.since = 5
        let saved = (try? JSONEncoder().encode(attempt)).flatMap { try? JSONDecoder().decode(TGHubSyncMeta.self, from: $0) }
        self.check("an attempt saved", saved == attempt)
        var forked = TGHubSyncMeta(host: "a.example.org", serverKey: serverKey)
        forked.stop = .fork
        self.check("not ended", forked.ended == nil)

        self.check("terms", [TGHubSyncStopReason.removed, .lost, .damaged].allSatisfy { $0.holdsTerms } && !TGHubSyncStopReason.fork.holdsTerms)
        self.check("errors", tghubSyncEndsConnection(.damaged) && ![TGHubSyncEngineError.version, .random, .output, .broken, .state].contains(where: tghubSyncEndsConnection))

        self.check("protected copies", tghubIsProtected(stored: nil, peer: nil) && tghubIsProtected(stored: true, peer: nil) && !tghubIsProtected(stored: false, peer: nil))

        let other = TGHubSyncMessageKey(peer: self.peer, date: 1_700_000_000, id: 70001)
        let version = TGHubSyncTarget.version(TGHubSyncVersionKey(message: self.key, date: 1_700_000_001, text: tghubSyncTextHash("a")))
        self.check("erased count", tghubSyncErasedCount(copies: [], others: []) == 0 && tghubSyncErasedCount(copies: [self.key], others: [version, .copy(self.key), .copy(other)]) == 2 && tghubSyncErasedCount(copies: [], others: [version]) == 1)

        // Media erased at 100: what was saved before or in that second goes, what was saved later stays, in whatever order
        // several erasures come.
        self.check("media erased up to a moment", tghubSyncErases(until: 100, captured: 99) && tghubSyncErases(until: 100, captured: 100) && !tghubSyncErases(until: 100, captured: 101))
        let untils: [UInt32] = [100, 200, 100]
        self.check("media erased twice", untils.map({ tghubSyncErases(until: $0, captured: 150) }) == [false, true, false])
        self.check("media erased without a time", tghubSyncErases(until: nil, captured: UInt32.max) && tghubSyncErases(until: nil, captured: nil) && tghubSyncErases(until: 100, captured: nil))
    }

    /// Which messages are named when media of some kinds is erased everywhere.
    private func checkErasedKinds() {
        let first = MessageId(peerId: PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(1)), namespace: Namespaces.Message.Cloud, id: 7)
        let second = MessageId(peerId: first.peerId, namespace: first.namespace, id: 300)
        let names = self.ids
        let held: (MessageId, [TGHubSyncMediaKind?]) -> TGHubSyncHeldMedia = { id, kinds in
            return TGHubSyncHeldMedia(id: id, name: id == first ? names[0] : names[1], kinds: kinds)
        }
        self.check("erased photos", tghubSyncNamedForErasing([held(second, [.photo]), held(first, [.photo]), held(first, [])], kinds: [.photo]) == names)
        // A film in another version or in the copy, whichever comes first.
        self.check("erased photos beside a film", tghubSyncNamedForErasing([held(first, [.photo]), held(first, [.video]), held(second, [.photo])], kinds: [.photo]) == [names[1]])
        self.check("erased films beside a photo", tghubSyncNamedForErasing([held(first, [.photo]), held(first, [.video])], kinds: [.video]).isEmpty)
        self.check("erased photos and films", tghubSyncNamedForErasing([held(first, [.photo]), held(first, [.video])], kinds: [.photo, .video]) == [names[0]])
        self.check("erased beside an unknown one", tghubSyncNamedForErasing([held(first, [.photo]), held(first, [nil])], kinds: [.photo]).isEmpty)
        let hidden = TGHubSyncHeldMedia(id: first, name: nil, kinds: [.video])
        self.check("erased beside a hidden one", tghubSyncNamedForErasing([held(first, [.photo]), hidden], kinds: [.photo]).isEmpty && tghubSyncNamedForErasing([hidden], kinds: [.video]).isEmpty)
        self.check("erased nothing", tghubSyncNamedForErasing([], kinds: [.photo]).isEmpty)

        let info = TGHubSyncMedia(kind: .video, size: 1).tghubSyncEncoded()
        self.check("kind of a photo's placeholder", tghubSyncHeldKinds([TelegramMediaExpiredContent(data: .image)], info: nil) == [.photo])
        self.check("kind of a round video's placeholder", tghubSyncHeldKinds([TelegramMediaExpiredContent(data: .videoMessage)], info: nil) == [.round])
        self.check("kind of a voice message's placeholder", tghubSyncHeldKinds([TelegramMediaExpiredContent(data: .voiceMessage)], info: nil) == [.voice])
        self.check("kind of a file that is not here", tghubSyncHeldKinds([TelegramMediaExpiredContent(data: .file)], info: nil) == [nil] && tghubSyncHeldKinds([TelegramMediaExpiredContent(data: .file)], info: info) == [.video])
        self.check("kinds of a text", tghubSyncHeldKinds([], info: nil).isEmpty)
    }

    /// A file of this device's own against one another device has passed on.
    private func checkOwnFiles() {
        self.check("own file beside a smaller one", tghubSyncTakesPlace(own: 100, shown: 40, isShownHere: true) && tghubSyncTakesPlace(own: 100, shown: 40, isShownHere: false))
        self.check("own file beside a larger one", !tghubSyncTakesPlace(own: 40, shown: 100, isShownHere: true) && !tghubSyncTakesPlace(own: 40, shown: 100, isShownHere: false))
        self.check("own file beside the same one", !tghubSyncTakesPlace(own: 100, shown: 100, isShownHere: true) && tghubSyncTakesPlace(own: 100, shown: 100, isShownHere: false))
        self.check("own file beside one of no size", tghubSyncTakesPlace(own: 100, shown: nil, isShownHere: true))
        self.check("own file passed", tghubSyncPasses(own: 100, server: nil, isNew: true) && tghubSyncPasses(own: 100, server: nil, isNew: false))
        self.check("own file passed instead of a smaller one", tghubSyncPasses(own: 100, server: 40, isNew: true) && !tghubSyncPasses(own: 100, server: 100, isNew: true) && !tghubSyncPasses(own: 40, server: 100, isNew: true))
        // It was on the server and was taken off: a smaller one of another device does not bring it back.
        self.check("own file not passed again", !tghubSyncPasses(own: 100, server: 40, isNew: false))
    }

    /// The server has another file than the one that is shown.
    private func checkReplacedFiles() {
        self.check("another file for one not here", tghubSyncFileChange(shown: 40, isShownHere: false, isOther: true, size: 100) == .now && tghubSyncFileChange(shown: 100, isShownHere: false, isOther: true, size: 100) == .now)
        self.check("the same file for one not here", tghubSyncFileChange(shown: 100, isShownHere: false, isOther: false, size: 100) == .nothing && tghubSyncFileChange(shown: 40, isShownHere: false, isOther: false, size: 100) == .now)
        self.check("a larger file for one that is here", tghubSyncFileChange(shown: 40, isShownHere: true, isOther: true, size: 100) == .whenLoaded && tghubSyncFileChange(shown: 40, isShownHere: true, isOther: false, size: 100) == .whenLoaded)
        self.check("no larger file for one that is here", tghubSyncFileChange(shown: 100, isShownHere: true, isOther: true, size: 100) == .nothing && tghubSyncFileChange(shown: 100, isShownHere: true, isOther: true, size: 40) == .nothing)
        let first = Data(repeating: 1, count: 16)
        let second = Data(repeating: 2, count: 16)
        self.check("the file asked for is gone", tghubSyncIsPresentFileGone(asked: first, present: first))
        self.check("another file is gone", !tghubSyncIsPresentFileGone(asked: first, present: second) && !tghubSyncIsPresentFileGone(asked: nil, present: first) && !tghubSyncIsPresentFileGone(asked: nil, present: nil) && !tghubSyncIsPresentFileGone(asked: first, present: nil))
        var parts = TGHubSyncParts()
        parts.note(first, isWritten: true)
        self.check("pieces in order", parts.takes(first, offset: 40) && parts.isWhole(first))
        parts.note(first, isWritten: false)
        self.check("no piece after a hole", !parts.takes(first, offset: 40) && !parts.isWhole(first))
        self.check("another file has no hole", parts.takes(second, offset: 40) && parts.isWhole(second))
        self.check("from the beginning after a hole", parts.takes(first, offset: 0))
        parts.note(first, isWritten: true)
        self.check("whole again", parts.takes(first, offset: 40) && parts.isWhole(first))
        self.check("what has failed", !TGHubSyncFileFailure.unreadable.mayBeOfDownload && !TGHubSyncFileFailure.gone.mayBeOfUpload && TGHubSyncFileFailure.wrong.mayBeOfDownload && TGHubSyncFileFailure.wrong.mayBeOfUpload)
        let replacement = TGHubSyncReplacement(fileId: Int64.max - 5, blob: first)
        self.check("a replacement is read again", TGHubSyncReplacement(replacement.data) == replacement && TGHubSyncReplacement(Data(replacement.data.prefix(8))) == nil)
    }

    /// Where a copy stands among the messages of the server, for the read marks.
    private func checkCopyIds() {
        let peerId = PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(1))
        let sent = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 77)
        let secret = MessageId(peerId: peerId, namespace: Namespaces.Message.Local, id: 77)
        self.check("the id of a copy", tghubCloudId(ofCopy: tghubCopyId(sent)) == 77)
        self.check("the id of a secret copy", tghubCloudId(ofCopy: tghubCopyId(secret)) == nil && tghubCloudId(ofCopy: sent) == nil)
        self.check("no copies among what goes for everyone", tghubLiveMessageIds([tghubCopyId(sent), sent, tghubCopyId(secret), secret]) == [sent, secret] && tghubLiveMessageIds([tghubCopyId(sent)]).isEmpty)
        let service = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 78)
        let unknown = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 79)
        let kept = tghubKeepingDeletion([tghubCopyId(unknown), sent, service, unknown, secret], needsNoCopy: { $0 == service }, isSaved: { $0 == sent || $0 == secret })
        self.check("only what is saved goes for everyone", kept.deleted == [sent, service, secret] && kept.left == [unknown])
        let lost = tghubKeepingDeletion([sent, secret], needsNoCopy: { _ in false }, isSaved: { _ in false })
        self.check("nothing goes without a copy", lost.deleted.isEmpty && lost.left == [sent, secret])
        self.check("without a connection the question comes first", tghubAsksBeforeDeleting(isConnected: false, withoutMedia: false, ready: 1, left: 1) && !tghubAsksBeforeDeleting(isConnected: true, withoutMedia: false, ready: 1, left: 1) && !tghubAsksBeforeDeleting(isConnected: false, withoutMedia: true, ready: 1, left: 1))
        self.check("no question without need", !tghubAsksBeforeDeleting(isConnected: false, withoutMedia: false, ready: 2, left: 0) && !tghubAsksBeforeDeleting(isConnected: false, withoutMedia: false, ready: 0, left: 1))
        let cloud = Namespaces.Message.Cloud
        let local = Namespaces.Message.Local
        self.check("what is kept", tghubKeepingWay(namespace: cloud, isService: false, isSent: false) == .copy && tghubKeepingWay(namespace: local, isService: false, isSent: true) == .copy)
        self.check("what goes without a copy", tghubKeepingWay(namespace: cloud, isService: true, isSent: false) == .withoutCopy && tghubKeepingWay(namespace: local, isService: false, isSent: false) == .withoutCopy)
        self.check("what stays", tghubKeepingWay(namespace: Namespaces.Message.ScheduledCloud, isService: false, isSent: false) == .stays)
        self.check("a file was copied whole", tghubIsWholeCopy(5, of: 5) && !tghubIsWholeCopy(3, of: 5) && !tghubIsWholeCopy(nil, of: 5) && !tghubIsWholeCopy(nil, of: nil))
        let placeholder = TelegramMediaExpiredContent(data: .file)
        self.check("a copy lacks the file", tghubLacksFile([placeholder], of: []) && !tghubLacksFile([placeholder], of: [placeholder]) && !tghubLacksFile([], of: [placeholder]))
        self.check("room for a copy", tghubHasRoomForKeeping(freeSpace: nil) && tghubHasRoomForKeeping(freeSpace: 1 << 30) && !tghubHasRoomForKeeping(freeSpace: 1 << 20))
        self.check("a copy is complete enough", tghubIsCompleteEnough([], withoutMedia: false) && tghubIsCompleteEnough([.copied], withoutMedia: false) && !tghubIsCompleteEnough([.copied, .notHere], withoutMedia: false) && !tghubIsCompleteEnough([.copied, .failed], withoutMedia: false))
        let edit: (Int32) -> [MessageAttribute] = { [EditedMessageAttribute(date: $0, isHidden: false)] }
        self.check("the rest of a page is of this edit", tghubHasSameEditDate([], []) && tghubHasSameEditDate(edit(5), edit(5)) && !tghubHasSameEditDate([], edit(5)) && !tghubHasSameEditDate(edit(4), edit(5)))
        self.check("an answer from before the edit", tghubIsEarlierEdit([], than: edit(5)) && tghubIsEarlierEdit(edit(4), than: edit(5)) && !tghubIsEarlierEdit(edit(5), than: edit(5)) && !tghubIsEarlierEdit(edit(6), than: edit(5)) && !tghubIsEarlierEdit([], than: []))
        self.check("the user does without the media", tghubIsCompleteEnough([.copied, .notHere, .failed], withoutMedia: true))
        let link: (String) -> [MessageAttribute] = { url in
            return [TextEntitiesMessageAttribute(entities: [MessageTextEntity(range: 0 ..< 2, type: .Bold), MessageTextEntity(range: 0 ..< 2, type: .TextUrl(url: url))])]
        }
        self.check("a hidden link was changed", tghubHiddenLinks(link("a")) == tghubHiddenLinks(link("a")) && tghubHiddenLinks(link("a")) != tghubHiddenLinks(link("b")) && tghubHiddenLinks([]).isEmpty)
        let a = tghubHiddenLinks(link("a"))
        let b = tghubHiddenLinks(link("b"))
        self.check("a copy takes over the links it lacks", tghubLinksCompletion(kept: [], now: a, made: a) == .links && tghubLinksCompletion(kept: a, now: a, made: a) == [] && tghubLinksCompletion(kept: a, now: a, made: []) == [] && tghubLinksCompletion(kept: [], now: a, made: []) == [])
        self.check("a copy of before the edit", tghubLinksCompletion(kept: a, now: b, made: b) == nil && tghubLinksCompletion(kept: a, now: [], made: []) == nil)
        let megabyte: Int64 = 1 << 20
        self.check("room for the downloads", tghubFittingDownloads([30 * megabyte, 50 * megabyte, 10 * megabyte], freeSpace: 65 * megabyte) == [true, false, true] && tghubFittingDownloads([5], freeSpace: nil) == [true] && tghubFittingDownloads([0], freeSpace: megabyte) == [false])
        let large = TelegramMediaFile(fileId: MediaId(namespace: Namespaces.Media.CloudFile, id: 7), partialReference: nil, resource: LocalFileMediaResource(fileId: 7), previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil, mimeType: "application/zip", size: nil, attributes: [], alternativeRepresentations: [])
        self.check("files earlier versions did not pass on", TGHubSyncFiles.wasTooLarge(.video, size: 1025 * megabyte) && !TGHubSyncFiles.wasTooLarge(.file, size: 1024 * megabyte) && TGHubSyncFiles.wasTooLarge(.photo, size: 101 * megabyte) && !TGHubSyncFiles.wasTooLarge(.voice, size: megabyte) && !TGHubSyncFiles.wasTooLarge(.sticker, size: 2048 * megabyte))
        self.check("all but stickers are passed on", TGHubSyncMediaKind.allCases.allSatisfy { TGHubSyncFiles.isPassedOn($0) == ($0 != .sticker) })
        self.check("what a copy can hold", tghubIsKnown(large) && tghubIsKnown(placeholder) && !tghubIsKnown(TelegramMediaUnsupported()) && !tghubIsKnown(TelegramMediaStory(storyId: StoryId(peerId: peerId, id: 1), isMention: false)))
        let page: ([InstantPageBlock]) -> InstantPage = { InstantPage(blocks: $0, rawMedia: [:], isComplete: true, rtl: false, url: "", views: nil) }
        self.check("a page with an unknown part", page([.details(title: .empty, blocks: [.unsupported], expanded: true)]).tghubHasUnknownParts && !page([.divider]).tghubHasUnknownParts)
        let paid = TelegramMediaPaidContent(amount: 1, extendedMedia: [.full(media: large), .preview(dimensions: nil, immediateThumbnailData: nil, videoDuration: nil)])
        let video = TelegramMediaFile(fileId: MediaId(namespace: Namespaces.Media.CloudFile, id: 8), partialReference: nil, resource: LocalFileMediaResource(fileId: 8), previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil, mimeType: "video/mp4", size: nil, attributes: [.Video(duration: 1.0, size: PixelDimensions(width: 1, height: 1), flags: [], preloadSize: nil, coverTime: nil, videoCodec: nil)], alternativeRepresentations: [])
        let bought = TelegramMediaPaidContent(amount: 1, extendedMedia: [.full(media: large), .full(media: video)])
        self.check("paid media cleared by kind", tghubCleared(bought, kinds: [.videos]).map { tghubLocalResources($0).map(\.fileId) == [7] } ?? false)
        self.check("paid media cleared whole", tghubCleared(bought, kinds: [.videos, .files]) is TelegramMediaExpiredContent && tghubCleared(bought, kinds: [.photos]) == nil)
        self.check("only Telegram's server is asked", !tghubIsFromServer(LocalFileReferenceMediaResource(localFilePath: "", randomId: 1)) && !tghubIsFromServer(LocalFileMediaResource(fileId: 1)) && tghubIsFromServer(CloudDocumentMediaResource(datacenterId: 1, fileId: 1, accessHash: 1, size: 1, fileReference: nil, fileName: nil)))
        let stored = NSTemporaryDirectory() + "tghub-self-test-\(Int64.random(in: 0 ... Int64.max))"
        if FileManager.default.createFile(atPath: stored, contents: Data(count: 100_000)) {
            self.check("the room a file takes up is not overrated", tghubStoredSize(path: stored) < 300_000)
            let _ = try? FileManager.default.removeItem(atPath: stored)
        }
        self.check("no file takes no room", tghubStoredSize(path: stored) == 0)
        self.check("what is still to come of a file", tghubMissingSize(10, stored: 4) == 6 && tghubMissingSize(10, stored: 0) == 10 && tghubMissingSize(10, stored: 16) == 0)
        self.check("the files of paid media", tghubPaidMedia(paid).count == 1 && tghubLocalResources(paid).count == 1 && tghubPaidMedia(large).isEmpty)

        // The messages of one second stand by their ids, deleted or not, in whichever order the copies came.
        let index: (Int32, Bool, Int32) -> MessageIndex = { id, isCopy, timestamp in
            let live = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: id)
            return MessageIndex(id: isCopy ? tghubCopyId(live) : live, timestamp: timestamp)
        }
        let ids: ([MessageIndex]) -> [Int32] = { $0.sorted().map { $0.id.id } }
        self.check("copies of one second", ids([index(7, true, 100), index(5, false, 100), index(8, false, 100), index(6, true, 100)]) == [5, 6, 7, 8] && ids([index(6, true, 100), index(8, true, 100), index(7, false, 100), index(5, true, 100)]) == [5, 6, 7, 8])
        self.check("copies of other seconds", ids([index(9, true, 100), index(7, false, 101), index(8, true, 99)]) == [8, 9, 7])
        self.check("a message and its copy", index(6, false, 100) < index(6, true, 100) && !(index(6, true, 100) < index(6, false, 100)) && index(6, true, 100) < index(7, false, 100))
        let secretPeerId = PeerId(namespace: Namespaces.Peer.SecretChat, id: PeerId.Id._internalFromInt64Value(1))
        let received: (Int32) -> MessageIndex = { MessageIndex(id: MessageId(peerId: secretPeerId, namespace: Namespaces.Message.SecretIncoming, id: $0), timestamp: 100) }
        self.check("a secret copy of one second", received(5) < MessageIndex(id: tghubCopyId(received(6).id), timestamp: 100) && MessageIndex(id: tghubCopyId(received(6).id), timestamp: 100) < received(7))
    }

    /// An engine of nobody, with nothing saved: it must do nothing by itself and refuse what it cannot do.
    private func checkEngine() {
        guard let engine = try? TGHubSyncEngine(userId: 1, serverKey: Data(repeating: 1, count: 32)) else {
            self.check("engine", false)
            return
        }
        do {
            let output = try engine.call(nowMs: 1_700_000_000_000, command: TGHubSyncCommand.tick.encoded())
            self.check("engine at rest", output.tasks.isEmpty && output.queued == 0)
        } catch let error as TGHubSyncEngineError where error == .state {
            // Not started: refused, as well as nothing done.
        } catch {
            self.check("engine \(error)", false)
        }
        self.check("no command", (try? engine.call(nowMs: 1_700_000_000_000, command: Data([0]))) == nil)
    }
}

/// Written by the core itself from the values above; `eraseMediaUntil` is `eraseMedia` with other `kinds` and `until`.
private let tghubSyncTestEventCount = 58

private let tghubSyncTestVectors: [String: String] = [
    "tick": "820080",
    "answerNone": "8201821903e8f6",
    "answer": "82018201420102",
    "listen": "820201",
    "resume": "820380",
    "create": """
    820a8350010101010101010101010101010101015820020202020202020202020202020202020202020202020202020202020202020285
    1bfedcba98765432101a6553f10019303963694f53716950686f6e652031352050726f204d6178
    """,
    "join": """
    820b82673132332d343536851bfedcba98765432101a6553f10019303963694f53716950686f6e652031352050726f204d6178
    """,
    "held": "82168283f6051903e88307011b0000000200000000",
    "showNone": "8217f6",
    "show": "821743050505",
    "invite": "82181e00",
    "approve": "82181f01",
    "stopPairing": "82182080",
    "revoke": "821821835003030303030303030303030303030303001b0000018bcfe5687b",
    "leave": "82182280",
    "upload": """
    821828850082008382021a499602d21a6553f1001a000111701a0010000058200909090909090909090909090909090909090909090909
    09090909090909090901
    """,
    "download": """
    8218298200848201838382021a499602d21a6553f1001a000111701a6553f1325069148f0f27e6cf34d67aa1ff42b9d683500707070707
    07070707070707070707071a0010000058200909090909090909090909090909090909090909090909090909090909090909
    """,
    "cancel": "82182a82008382021a499602d21a6553f1001a00011170",
    "uploads": "82182b01",
    "cleanup": "82182c80",
    "rewrap": "82182d80",
    "usage": "82182e80",
    "setSaving": "821582820017820019016d",
    "setMark": "821582820013820164f09fa7b9",
    "setGhost": "82158282010d820001",
    "setException": "8215828202828200182a02820002",
    "copy": """
    821482008200848382021a499602d21a6553f1001a000111701a6553f1c818ff8d8200182a1a6553f164051b0000010000000000614118
    2b827818d09fd180d0b8d0b2d0b5d1822c20f09f99822024544f4e218485000606f6f68500060af67468747470733a2f2f6578616d706c
    652e6f72672f850802121bfffffffffffffffbf6850b0415f6f666f09f938a203f8c041b000000012a05f20065612e6f67676961756469
    6f2f6f67671902801901e01a000100006154615001430102035818ffffffffffffffffffffffffffffffffffffffffffffffff8382021a
    499602d2181882617180858200182a614e1a5f5e100018ff61531901008382820064f09f918d0382820109018282020119ffff
    """,
    "copyEmpty": "82148200820084838201011a6553f100171a6553f1c8018df6f6f6f6f6f6826080f6f6f6f6f680",
    "version": """
    821482008201858382021a499602d21a6553f1001a000111701a6553f1321a6553f164827818d09fd180d0b8d0b2d0b5d1822c20f09f99
    822024544f4e218485000606f6f68500060af67468747470733a2f2f6578616d706c652e6f72672f850802121bfffffffffffffffbf685
    0b0415f6f6f6
    """,
    "eraseMessages": "821482008202838202182a82821a6553f10007821a6553f10019012cf6",
    "eraseVersions": """
    8214820082038382021a499602d281838382021a499602d21a6553f1001a000111701a6553f1325069148f0f27e6cf34d67aa1ff42b9d6
    831a6553f22c
    """,
    "eraseMedia": "8214820082048482021a499602d282821a6553f10007821a6553f10019012c820007f6",
    "eraseMediaUntil": "8214820082048482021a499602d282821a6553f10007821a6553f10019012c801a6553f164",
    "ownClear": "8214820082058382021a499602d2821a6553f10019012c1a6553f290",
    "seen": "8214820082068382021a499602d20c821a6553f10007",
    "file": """
    821482008209848201838382021a499602d21a6553f1001a000111701a6553f1325069148f0f27e6cf34d67aa1ff42b9d6835007070707
    0707070707070707070707071a0010000058200909090909090909090909090909090909090909090909090909090909090909
    """,
    "evict": "82148200820a818250070707070707070707070707070707075008080808080808080808080808080808",
    "output": """
    85983a8200820082068382021a499602d2f6821a6553f100078206820082028382021a499602d282821a6553f10007821a6553f1001901
    2cf68207820082028382021a499602d282821a6553f10007821a6553f10019012cf68201828203018200181e82028382021a499602d21a
    6553f1001a000111708203825003030303030303030303030303030303841a6553f1000181835003030303030303030303030303030303
    05582006060606060606060606060606060606060606060606060606060606060606068183f6010282058300820082008382021a499602
    d21a6553f1001a000111708250050505050505050505050505050505055006060606060606060606060606060606820583008201820183
    8382021a499602d21a6553f1001a000111701a6553f1325069148f0f27e6cf34d67aa1ff42b9d683825005050505050505050505050505
    05050550060606060606060606060606060606068205830082028282021a499602d20c8250050505050505050505050505050505055006
    06060606060606060606060606060682058300820382010082500505050505050505050505050505050550060606060606060606060606
    06060606820443010203820a80820b82820358200404040404040404040404040404040404040404040404040404040404040404818650
    03030303030303030303030303030303851bfedcba98765432101a6553f10019303963694f53716950686f6e652031352050726f204d61
    781b0000018bcfe56800010001820c83500303030303030303030303030303030381500505050505050505050505050505050501820f82
    50030303030303030303030303030303038150050505050505050505050505050505058210820081500505050505050505050505050505
    05058210820180821082028082108203815005050505050505050505050505050505820d58200202020202020202020202020202020202
    020202020202020202020202020202820e0e82148269313233342d353637381b0000018bcfee8fc08215851bfedcba98765432101a6553
    f10019303963694f53716950686f6e652031352050726f204d617882168082170382181e848201838382021a499602d21a6553f1001a00
    0111701a6553f1325069148f0f27e6cf34d67aa1ff42b9d68350070707070707070707070707070707071a001000005820090909090909
    090909090909090909090909090909090909090909090909090982181f8350070707070707070707070707070707071a00011170581e01
    0101010101010101010101010101010101010101010101010101010101821820848201838382021a499602d21a6553f1001a000111701a
    6553f1325069148f0f27e6cf34d67aa1ff42b9d68350070707070707070707070707070707071a00100000582009090909090909090909
    090909090909090909090909090909090909090909098218218282008382021a499602d21a6553f1001a00011170028218228200820984
    8201838382021a499602d21a6553f1001a000111701a6553f1325069148f0f27e6cf34d67aa1ff42b9d683500707070707070707070707
    07070707071a00100000582009090909090909090909090909090909090909090909090909090909090909098218238401020304821828
    82008082182882011b0000018bcfe5680082182882027073796e632e6578616d706c652e6f726782182882030182182882040482182882
    05808218288206500303030303030303030303030303030382182882075003030303030303030303030303030303821828820850030303
    0303030303030303030303030382182882095003030303030303030303030303030303821828820a00821828820b80821828820c500303
    0303030303030303030303030303821828820d5003030303030303030303030303030303821828820e8250030303030303030303030303
    030303035005050505050505050505050505050505821828820f8250030303030303030303030303030303035005050505050505050505
    050505050505821828821019012c8218288211808218288212825003030303030303030303030303030303500505050505050505050505
    05050505058218288213500303030303030303030303030303030382182982008082182982018082182982028302815003030303030303
    03030303030303030380821829820350030303030303030303030303030303038218298204808218298205808218298207808383420102
    58280303030303030303030303030303030303030303030303030303030303030303030303030303030300834104f60183410540028383
    09088200824401010101183c830af682018241014102830bf682028482008382021a499602d21a6553f1001a0001117050070707070707
    070707070707070707071b00000001000000001a000100001b0000018bcfe56be811
    """
]

#endif
