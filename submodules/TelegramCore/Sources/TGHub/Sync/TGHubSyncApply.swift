import Foundation
import Postbox
import SwiftSignalKit

// TGHub Sync: what comes from the other devices, put into the deleted message history of this one. Everything here
// runs in the transaction that also saves the engine's rows, may be applied twice, and only changes what is on this
// device: nothing starts a request to Telegram, counts as unread or notifies.

/// `TGHubMessageVersion.hiding`: another device has erased the message, or this version of it.
enum TGHubSyncHiding {
    static let message: Int32 = 1
    static let version: Int32 = 2
}

/// The numbers beside the media kinds in the rows of `TGHubSyncRow.hiddenChat`.
private enum TGHubSyncHiddenPart {
    static let versions: UInt64 = 14
    static let copies: UInt64 = 15
}

/// What of a target was removed on this device only (`TGHubSyncRow.hidden`).
enum TGHubSyncHiddenTarget {
    static let all = Data([1])
    static let media = Data([2])
}

// MARK: - A copy put aside

/// A kept copy as bytes, for as long as it is erased elsewhere and may still come back.
func tghubSyncStash(_ message: Message) -> Data {
    let encoder = PostboxEncoder()
    encoder.encodeInt32(message.timestamp, forKey: "d")
    encoder.encodeInt32(Int32(bitPattern: StoreMessageFlags(message.flags).rawValue), forKey: "f")
    if let author = message.author {
        encoder.encodeInt64(author.id.toInt64(), forKey: "a")
    }
    if let groupingKey = message.groupingKey {
        encoder.encodeInt64(groupingKey, forKey: "g")
    }
    if let threadId = message.threadId {
        encoder.encodeInt64(threadId, forKey: "th")
    }
    encoder.encodeString(message.text, forKey: "t")
    encoder.encodeGenericObjectArray(message.attributes.map { $0 as PostboxCoding }, forKey: "at")
    encoder.encodeGenericObjectArray(message.media.map { $0 as PostboxCoding }, forKey: "m")
    if let info = message.forwardInfo {
        encoder.encodeInt32(info.date, forKey: "fd")
        if let author = info.author {
            encoder.encodeInt64(author.id.toInt64(), forKey: "fa")
        }
        if let source = info.source {
            encoder.encodeInt64(source.id.toInt64(), forKey: "fs")
        }
        if let id = info.sourceMessageId {
            encoder.encodeInt64(id.peerId.toInt64(), forKey: "fp")
            encoder.encodeInt32(id.namespace, forKey: "fn")
            encoder.encodeInt32(id.id, forKey: "fi")
        }
        if let signature = info.authorSignature {
            encoder.encodeString(signature, forKey: "fg")
        }
    }
    return encoder.makeData()
}

func tghubSyncUnstash(_ data: Data, copyId: MessageId) -> StoreMessage {
    let decoder = PostboxDecoder(buffer: MemoryBuffer(data: data))
    var forwardInfo: StoreMessageForwardInfo?
    if let date = decoder.decodeOptionalInt32ForKey("fd") {
        var sourceMessageId: MessageId?
        if let peerId = decoder.decodeOptionalInt64ForKey("fp") {
            sourceMessageId = MessageId(peerId: PeerId(peerId), namespace: decoder.decodeInt32ForKey("fn", orElse: 0), id: decoder.decodeInt32ForKey("fi", orElse: 0))
        }
        forwardInfo = StoreMessageForwardInfo(authorId: decoder.decodeOptionalInt64ForKey("fa").flatMap { PeerId($0) }, sourceId: decoder.decodeOptionalInt64ForKey("fs").flatMap { PeerId($0) }, sourceMessageId: sourceMessageId, date: date, authorSignature: decoder.decodeOptionalStringForKey("fg"), psaType: nil, flags: [])
    }
    return StoreMessage(
        id: copyId,
        customStableId: nil,
        globallyUniqueId: nil,
        groupingKey: decoder.decodeOptionalInt64ForKey("g"),
        threadId: decoder.decodeOptionalInt64ForKey("th"),
        timestamp: decoder.decodeInt32ForKey("d", orElse: 0),
        flags: StoreMessageFlags(rawValue: UInt32(bitPattern: decoder.decodeInt32ForKey("f", orElse: 0))),
        tags: [],
        globalTags: [],
        localTags: [],
        forwardInfo: forwardInfo,
        authorId: decoder.decodeOptionalInt64ForKey("a").flatMap { PeerId($0) },
        text: decoder.decodeStringForKey("t", orElse: ""),
        attributes: decoder.decodeObjectArrayForKey("at").compactMap { $0 as? MessageAttribute },
        media: tghubSyncDecodedStashedMedia(decoder)
    )
}

private func tghubSyncDecodedStashedMedia(_ decoder: PostboxDecoder) -> [Media] {
    return decoder.decodeObjectArrayForKey("m").compactMap { $0 as? Media }
}

private func tghubSyncStashMedia(_ media: [Media]) -> Data {
    let encoder = PostboxEncoder()
    encoder.encodeGenericObjectArray(media.map { $0 as PostboxCoding }, forKey: "m")
    return encoder.makeData()
}

private func tghubSyncUnstashMedia(_ data: Data) -> [Media] {
    return tghubSyncDecodedStashedMedia(PostboxDecoder(buffer: MemoryBuffer(data: data)))
}

/// Whether a read mark of this device stays when another device's comes. `told`: the last one the two have had in common.
/// One set here since that is above both has not been passed on yet, and would be lost.
func tghubSyncKeepsOwnMark(_ own: Int32?, told: Int32?, received: Int32) -> Bool {
    guard let own else {
        return false
    }
    return own > received && own > (told ?? 0)
}

/// The read mark after another device's has come, or with 0 after the others' have gone: nil then if none is left.
/// `waiting`: the highest one made here that is still in the outbox. The engine does not know it yet, and will not tell it.
func tghubSyncMark(own: Int32?, told: Int32?, received: Int32, waiting: Int32?) -> Int32? {
    if tghubSyncKeepsOwnMark(own, told: told, received: received) {
        return own
    }
    let result = max(received, waiting ?? 0)
    return result > 0 ? result : nil
}

/// The read marks of this device that wait among `items` for their turn.
func tghubSyncWaitingMarks(_ items: [TGHubSyncOutboxItem]) -> [TGHubSyncSeen] {
    return items.compactMap { item in
        if case .command = item.kind {
            return item.data.flatMap { TGHubSyncCommand.seen($0) }
        }
        return nil
    }
}

/// Whether one of these media was replaced by a placeholder: a photo or file that is not here.
private func tghubSyncIsPlaceholder(_ media: [Media]) -> Bool {
    return media.contains(where: { $0 is TelegramMediaExpiredContent })
}

private func tghubSyncKind(_ kind: TGHubSyncMediaKind) -> TGHubSavedKind? {
    switch kind {
    case .photo:
        return .photos
    case .video:
        return .videos
    case .round, .voice:
        return .voice
    case .file:
        return .files
    case .music:
        return .music
    case .gif:
        return .gifs
    case .sticker:
        return nil
    }
}

private func tghubSyncKinds(_ kind: TGHubSavedKind) -> [TGHubSyncMediaKind] {
    return TGHubSyncMediaKind.allCases.filter { tghubSyncKind($0) == kind }
}

/// How many records are erased: the versions and files of a message that is erased itself are not counted beside it.
func tghubSyncErasedCount(copies: Set<TGHubSyncMessageKey>, others: Set<TGHubSyncTarget>) -> Int {
    return copies.count + others.filter { !copies.contains($0.message) }.count
}

/// Whether media saved at `captured` is erased with what was saved up to `until`; in the same second it is. Without
/// `until` all is meant, whenever it is saved. Without `captured` there is nothing here that could stay.
func tghubSyncErases(until: UInt32?, captured: UInt32?) -> Bool {
    guard let until, let captured else {
        return true
    }
    return captured <= until
}

/// What is held of a copy or version with media, also if it is hidden or not here any more.
struct TGHubSyncHeldMedia {
    let id: MessageId
    /// Nil: its media is not shown, so the message is not named for it.
    let name: TGHubSyncMessageId?
    /// Nil among them: of what kind it was is not known.
    let kinds: [TGHubSyncMediaKind?]
}

/// The kinds of these media. A placeholder tells its own only in part, `info` tells the rest.
func tghubSyncHeldKinds(_ media: [Media], info: Data?) -> [TGHubSyncMediaKind?] {
    var result: [TGHubSyncMediaKind?] = []
    let known: TGHubSyncMediaKind? = tghubSyncDecodedMedia(info)?.kind
    for item in media {
        if let shown = tghubSyncMedia([item], spoiler: false) {
            result.append(shown.kind)
        } else if let placeholder = item as? TelegramMediaExpiredContent {
            if let known {
                result.append(known)
                continue
            }
            switch placeholder.data {
            case .image:
                result.append(.photo)
            case .voiceMessage:
                result.append(.voice)
            case .videoMessage:
                result.append(.round)
            case .file:
                result.append(nil)
            }
        }
    }
    if result.isEmpty, let known {
        result.append(known)
    }
    return result
}

/// The messages to name when media of these kinds is erased everywhere. A message that is named loses all its media, of the
/// copy and of each version: so none that has media of another kind too, or of a kind that is not known. What it has of the
/// chosen kinds goes by the kinds, which are erased for the whole chat.
func tghubSyncNamedForErasing(_ held: [TGHubSyncHeldMedia], kinds: Set<TGHubSyncMediaKind>) -> [TGHubSyncMessageId] {
    var named: [TGHubSyncMessageId: MessageId] = [:]
    var mixed = Set<MessageId>()
    for item in held {
        for kind in item.kinds {
            if let kind, kinds.contains(kind) {
                if let name = item.name {
                    named[name] = item.id
                }
            } else {
                mixed.insert(item.id)
            }
        }
    }
    return named.filter({ !mixed.contains($0.value) }).map({ $0.key }).sorted()
}

/// Whether a finished file of this device takes the place of the server's one that is shown: the larger one is the whole.
/// Of two that are alike the one counts that is here.
func tghubSyncTakesPlace(own: Int64, shown: Int64?, isShownHere: Bool) -> Bool {
    guard let shown else {
        return true
    }
    return own > shown || (own == shown && !isShownHere)
}

/// Whether a file of this device goes to the server: if there is none, or a smaller one and this one has never been there.
func tghubSyncPasses(own: UInt64, server: UInt64?, isNew: Bool) -> Bool {
    guard let server else {
        return true
    }
    return isNew && own > server
}

/// What becomes of the server's file that is shown when another one is there.
enum TGHubSyncFileChange {
    case nothing
    /// Shown at once, as something that is not here yet.
    case now
    /// Shown when it is here; until then the loaded one is.
    case whenLoaded
}

func tghubSyncFileChange(shown: UInt64?, isShownHere: Bool, isOther: Bool, size: UInt64) -> TGHubSyncFileChange {
    if !isShownHere {
        return isOther || shown != size ? .now : .nothing
    }
    return size > (shown ?? 0) ? .whenLoaded : .nothing
}

/// Whether the server says of the present file that it is gone: a failure names no file, only the one asked for counts.
func tghubSyncIsPresentFileGone(asked: Data?, present: Data?) -> Bool {
    guard let asked, let present else {
        return false
    }
    return asked == present
}

// MARK: - The rows beside the history

/// One transaction's view of the history and of Sync's rows.
struct TGHubSyncApplier {
    let history: TGHubMessageHistoryContext
    let transaction: Transaction
    let rows: TGHubSyncRows
    let accountPeerId: PeerId
    /// By Telegram's clock.
    let now: Int32
    let settings: TGHubMessageHistorySettings
    let exceptions: TGHubChatExceptions
    /// The switch for photos and voice messages.
    let downloadsMedia: Bool
    /// The engine repeats all it has: nothing in it is a change somebody has just made.
    var isRepeating: Bool
    /// This device has just been connected and has not read everything yet.
    var isCatchingUp = false
    /// The devices of the account, for their names.
    var devices: [TGHubSyncDevice] = []
    /// The setting being told is the answer to this device's own change.
    var isOwnSetting = false
    /// Settings changed here that the engine has not been told of yet: the change made here counts.
    var waitingSettings: Set<TGHubSyncSettingKey> = []
    /// The files the engine has been asked for.
    var askedBlobs: [TGHubSyncTarget: Data] = [:]
    /// `TGHubSyncMeta.since`, once it is needed.
    private var since: Int32??

    /// Files to load without being asked.
    private(set) var downloads: [LocalFileMediaResource] = []
    /// Files of what is hidden: the server keeps them for a week only.
    private(set) var rescues: [LocalFileMediaResource] = []
    private(set) var ghostChanged = false
    /// The highest read marks in the outbox, once they are needed.
    private var waitingMarks: [TGHubReadMarkKey: Int32]?
    /// The stored read marks, once they are needed.
    private var loadedMarks: TGHubReadMarks?
    /// The read marks that have come, until `writeReadMarks`: nil for one that goes. `date`: of the message.
    private var receivedMarks: [TGHubReadMarkKey: (id: Int32?, date: UInt32)] = [:]

    init(history: TGHubMessageHistoryContext, transaction: Transaction, rows: TGHubSyncRows, downloadsMedia: Bool, isRepeating: Bool) {
        self.history = history
        self.transaction = transaction
        self.rows = rows
        self.accountPeerId = history.accountPeerId
        self.now = history.serverTime
        self.settings = transaction.getPreferencesEntry(key: TGHubMessageHistoryKeys.account)?.get(TGHubMessageHistorySettings.self) ?? .default
        self.exceptions = tghubChatExceptions(transaction.getPreferencesEntry(key: TGHubChatExceptionsKeys.account))
        self.downloadsMedia = downloadsMedia
        self.isRepeating = isRepeating
    }

    mutating func apply(_ event: TGHubSyncEvent) {
        switch event {
        case let .merged(merged):
            self.applyMerged(merged.body)
        case let .erased(merged):
            self.applyErased(merged.body)
        case let .returned(merged):
            self.applyReturned(merged.body)
        case let .setting(setting):
            self.applySetting(setting)
        case let .hidden(key):
            self.hide(TGHubSyncMessageId(date: key.date, id: key.id), peer: key.peer)
        case let .gone(lost, by):
            self.applyGone(lost, by: by)
        case let .missing(merged):
            if case let .file(file) = merged.body {
                self.rows.remove(TGHubSyncRow.key(TGHubSyncRow.file, file.target))
                if self.localResource(file.target) != nil {
                    tghubSyncEnqueue([.upload(file.target, again: true)], transaction: self.transaction)
                }
            }
        case let .uploaded(file):
            self.rows.set(TGHubSyncRow.key(TGHubSyncRow.file, file.target), file.tghubSyncEncoded())
            self.rows.remove(TGHubSyncRow.key(TGHubSyncRow.own, file.target))
        case let .fileFailed(target, failure):
            if failure.mayBeOfDownload && self.askedBlobs[target] != nil {
                // The user sees that it has failed.
                self.rows.remove(TGHubSyncRow.key(TGHubSyncRow.wanted, target))
            }
            if case .gone = failure, tghubSyncIsPresentFileGone(asked: self.askedBlobs[target], present: self.file(target)?.blob), self.ownResource(target) == nil {
                self.forgetFile(target)
            }
        default:
            break
        }
    }

    // MARK: Whether something is taken

    /// The settings as they apply to this chat, and its kinds; nil for a chat that is not known here.
    private func chat(_ peerId: PeerId) -> (settings: TGHubMessageHistorySettings, kind: TGHubChatKind, mediaKind: TGHubMediaChatKind, isForum: Bool)? {
        guard let peer = self.transaction.getPeer(peerId), let kinds = self.history.chatKinds(peer: peer) else {
            return nil
        }
        var settings = self.settings.forChat(self.exceptions.exception(peerId).save)
        if kinds.isBot && !settings.saveInBots {
            settings.saveDeleted = false
            settings.saveEdits = false
        }
        return (settings, kinds.kind, kinds.mediaKind, peer.isForum)
    }

    private func isWithinTerm(_ captured: UInt32, _ settings: TGHubMessageHistorySettings, _ kind: TGHubChatKind) -> Bool {
        let days = settings.retention(kind).rawValue
        // Terms that are not confirmed must not keep anything out either.
        return days <= 0 || self.rows.get(TGHubSyncRow.termsHeld) != nil || Int64(captured) >= Int64(self.now) - Int64(days) * 24 * 60 * 60
    }

    private func hiddenChatKey(_ peer: TGHubSyncPeer, _ part: UInt64) -> Data {
        return TGHubSyncRow.key(TGHubSyncRow.key(TGHubSyncRow.hiddenChat, peer), number: Int64(part))
    }

    private func isHiddenChat(_ peer: TGHubSyncPeer, _ part: UInt64, captured: UInt32) -> Bool {
        guard let until = self.rows.get(self.hiddenChatKey(peer, part)).flatMap(TGHubSyncRow.number) else {
            return false
        }
        return Int64(captured) <= until
    }

    private func isHiddenHere(_ target: TGHubSyncTarget, captured: UInt32) -> Bool {
        if self.rows.get(TGHubSyncRow.key(TGHubSyncRow.hidden, target)) == TGHubSyncHiddenTarget.all {
            return true
        }
        switch target {
        case .copy:
            return self.isHiddenChat(target.message.peer, TGHubSyncHiddenPart.copies, captured: captured)
        case .version:
            return self.isHiddenChat(target.message.peer, TGHubSyncHiddenPart.versions, captured: captured)
        }
    }

    private func isMediaHiddenHere(_ target: TGHubSyncTarget, _ kind: TGHubSyncMediaKind, captured: UInt32) -> Bool {
        return self.rows.get(TGHubSyncRow.key(TGHubSyncRow.hidden, target)) != nil || self.isHiddenChat(target.message.peer, kind.rawValue, captured: captured)
    }

    // MARK: Files

    func file(_ target: TGHubSyncTarget) -> TGHubSyncFile? {
        return self.rows.get(TGHubSyncRow.key(TGHubSyncRow.file, target)).flatMap { try? TGHubSyncFile.tghubSyncDecoded($0) }
    }

    /// The target a resource made by `remoteMedia` belongs to.
    static func target(of resource: LocalFileMediaResource, rows: TGHubSyncRows) -> TGHubSyncTarget? {
        guard let value = rows.get(TGHubSyncRow.key(TGHubSyncRow.resource, number: resource.fileId)) else {
            return nil
        }
        return try? TGHubSyncTarget.tghubSyncDecoded(value)
    }

    func media(_ target: TGHubSyncTarget) -> [Media] {
        guard let id = tghubSyncMessageId(target.message, accountPeerId: self.accountPeerId) else {
            return []
        }
        switch target {
        case .copy:
            return self.transaction.getMessage(tghubCopyId(id))?.media ?? []
        case let .version(key):
            return self.versions(id).first(where: { self.key(of: $0, id: id) == key })?.media ?? []
        }
    }

    /// The file this device has saved itself.
    func ownResource(_ target: TGHubSyncTarget) -> LocalFileMediaResource? {
        guard let resource = tghubSyncOwnResource(self.media(target)), self.isLocal(resource) else {
            return nil
        }
        return resource
    }

    /// The file of a target if it is here, saved or loaded.
    private func localResource(_ target: TGHubSyncTarget) -> LocalFileMediaResource? {
        if let resource = self.ownResource(target) {
            return resource
        }
        guard let resource = self.remoteResource(target), self.isLocal(resource) else {
            return nil
        }
        return resource
    }

    private func isLocal(_ resource: LocalFileMediaResource) -> Bool {
        return self.history.postbox.mediaBox.completedResourceStoragePath(id: resource.id) != nil
    }

    // MARK: Files of this device's own

    /// Whether the media of this target is hidden because another device has erased it, and not with a disconnected device.
    func isMediaErased(_ target: TGHubSyncTarget) -> Bool {
        return self.rows.get(TGHubSyncRow.key(TGHubSyncRow.stashedMedia, target)) != nil && !(self.gone(target)?.isFile ?? false)
    }

    /// This device has just saved a file of its own for the target.
    func noteOwnFile(_ target: TGHubSyncTarget) {
        if tghubSyncActiveAccount(self.transaction) != nil {
            self.rows.set(TGHubSyncRow.key(TGHubSyncRow.own, target), Data([1]))
        }
    }

    /// The same for a kept copy, if it has one.
    func noteOwnFile(of copy: Message) {
        if tghubSyncOwnResource(copy.media) != nil, let key = tghubSyncMessageKey(id: copy.tghubOriginalId, timestamp: copy.timestamp, accountPeerId: self.accountPeerId) {
            self.noteOwnFile(.copy(key))
        }
    }

    /// A file of this device's own has taken the place of `shown`, a placeholder or the server's medium.
    func ownFileCame(_ target: TGHubSyncTarget, insteadOf shown: Media) {
        if self.gone(target)?.isFile ?? false {
            // The file of a disconnected device: nobody has to decide about it any more, and it is not on the server.
            let stashed = TGHubSyncRow.key(TGHubSyncRow.stashedMedia, target)
            if let data = self.rows.get(stashed) {
                self.deleteFiles(tghubSyncUnstashMedia(data))
                self.rows.remove(stashed)
            }
            self.rows.remove(TGHubSyncRow.key(TGHubSyncRow.file, target))
            self.forgetGone(target, file: true)
        }
        if shown.id?.namespace == Namespaces.Media.TGHubSync {
            self.deleteFiles([shown])
        }
        self.dropReplacement(target)
        self.rows.remove(TGHubSyncRow.key(TGHubSyncRow.cleared, target))
        self.noteOwnFile(target)
    }

    private func isOwnFileNew(_ target: TGHubSyncTarget) -> Bool {
        return self.rows.get(TGHubSyncRow.key(TGHubSyncRow.own, target)) != nil
    }

    /// Whether this device's file, of this size, is to take the place of the one on the server. Asked right before it is
    /// passed on.
    func replacesFile(_ target: TGHubSyncTarget, size: UInt64) -> Bool {
        guard let server = self.file(target), self.ownResource(target) != nil else {
            return false
        }
        return tghubSyncPasses(own: size, server: server.size, isNew: self.isOwnFileNew(target))
    }

    /// Another file has become known on the server. It may be smaller than the one that still waits here, perhaps for Wi-Fi.
    private func compareOwnFile(_ target: TGHubSyncTarget) {
        guard self.isOwnFileNew(target), self.ownResource(target) != nil else {
            return
        }
        let items = self.upload(target, media: self.media(target))
        if items.isEmpty {
            self.rows.remove(TGHubSyncRow.key(TGHubSyncRow.own, target))
        } else {
            tghubSyncEnqueue(items, transaction: self.transaction)
        }
    }

    /// Files may be passed on now: those that are to take the place of a smaller one have waited for it
    /// (`TGHubSyncHost.prepareUpload`).
    func passOwnFiles() {
        for row in self.rows.rows(prefix: TGHubSyncRow.own) {
            if let target = try? TGHubSyncTarget.tghubSyncDecoded(Data(row.key.dropFirst(TGHubSyncRow.own.count))), self.file(target) != nil {
                self.compareOwnFile(target)
            }
        }
    }

    private func remoteMedia(_ target: TGHubSyncTarget, info: TGHubSyncMedia, file: TGHubSyncFile) -> (media: Media, resource: LocalFileMediaResource)? {
        let fileId = Int64.random(in: 1 ... Int64.max)
        let media = tghubSyncRemoteMedia(info, size: file.size, fileId: fileId)
        guard let resource = tghubLocalResources(media).first else {
            return nil
        }
        self.rows.set(TGHubSyncRow.key(TGHubSyncRow.resource, number: fileId), target.tghubSyncEncoded())
        return (media, resource)
    }

    /// The media to show for what a record says: a file on the server if there is one, or a placeholder.
    private mutating func shownMedia(_ target: TGHubSyncTarget, info: TGHubSyncMedia?, captured: UInt32, peerId: PeerId) -> [Media] {
        guard let info else {
            return []
        }
        if case .sticker = info.kind {
            return [tghubSyncPlaceholder(info)]
        }
        guard let file = self.file(target), self.rows.get(TGHubSyncRow.key(TGHubSyncRow.stashedMedia, target)) == nil, !self.isMediaHiddenHere(target, info.kind, captured: captured), let remote = self.remoteMedia(target, info: info, file: file) else {
            return [tghubSyncPlaceholder(info)]
        }
        if self.downloadsMedia, !self.isClearedHere(target), let chat = self.chat(peerId), chat.settings.downloadsSynced(info.kind, in: chat.mediaKind) {
            self.downloads.append(remote.resource)
        }
        return [remote.media]
    }

    /// Puts the file of the server in place of the placeholder.
    private mutating func applyFile(_ target: TGHubSyncTarget) {
        guard let id = tghubSyncMessageId(target.message, accountPeerId: self.accountPeerId) else {
            return
        }
        switch target {
        case .copy:
            guard let message = self.transaction.getMessage(tghubCopyId(id)), let facts = message.tghubDeleted, tghubSyncIsPlaceholder(message.media), let info = tghubSyncDecodedMedia(facts.mediaInfo) else {
                return
            }
            let media = self.shownMedia(target, info: info, captured: tghubSyncTimestamp(facts.deletedAt), peerId: id.peerId)
            self.setMedia(message.id, media)
        case let .version(key):
            guard let version = self.versions(id).first(where: { self.key(of: $0, id: id) == key }), tghubSyncIsPlaceholder(version.media), let info = tghubSyncDecodedMedia(version.mediaInfo) else {
                return
            }
            let media = self.shownMedia(target, info: info, captured: tghubSyncTimestamp(version.replacedAt), peerId: id.peerId)
            self.updateVersions(id, { self.key(of: $0, id: id) == key ? $0.with(media: media, mediaInfo: $0.mediaInfo) : $0 })
        }
    }

    // MARK: Files that take the place of others

    private func replacement(_ target: TGHubSyncTarget) -> TGHubSyncReplacement? {
        return self.rows.get(TGHubSyncRow.key(TGHubSyncRow.replacement, target)).flatMap { TGHubSyncReplacement($0) }
    }

    private func dropReplacement(_ target: TGHubSyncTarget) {
        guard let waiting = self.replacement(target) else {
            return
        }
        self.rows.remove(TGHubSyncRow.key(TGHubSyncRow.replacement, target))
        self.rows.remove(TGHubSyncRow.key(TGHubSyncRow.resource, number: waiting.fileId))
        self.history.removeResources([LocalFileMediaResource(fileId: waiting.fileId).id])
    }

    /// The resource the server's present file is to be loaded into; nil if it is here or not shown.
    func awaitedResource(_ target: TGHubSyncTarget) -> LocalFileMediaResource? {
        guard let file = self.file(target) else {
            return nil
        }
        if let waiting = self.replacement(target) {
            let resource = LocalFileMediaResource(fileId: waiting.fileId, size: Int64(clamping: file.size))
            return waiting.blob == file.blob && !self.isLocal(resource) ? resource : nil
        }
        guard let resource = self.remoteResource(target), !self.isLocal(resource) else {
            return nil
        }
        return resource
    }

    /// Whether a resource still belongs to something: not if its message was erased, or another file has taken its place.
    func isAwaited(_ fileId: Int64) -> Bool {
        return self.rows.get(TGHubSyncRow.key(TGHubSyncRow.resource, number: fileId)) != nil
    }

    /// The server has another file than before. What is not here is replaced at once: a resource made for the former one
    /// has its size, and what was loaded of it is not a part of this one. What is here is shown until the larger one is
    /// here too.
    private mutating func replaceShown(by file: TGHubSyncFile, previous: TGHubSyncFile?) {
        let target = file.target
        if let waiting = self.replacement(target) {
            if waiting.blob == file.blob {
                return
            }
            self.dropReplacement(target)
        }
        let media = self.media(target)
        guard let id = tghubSyncMessageId(target.message, accountPeerId: self.accountPeerId), let shown = self.remoteResource(media), let info = tghubSyncMedia(media, spoiler: false) else {
            return
        }
        let path = self.history.postbox.mediaBox.completedResourceStoragePath(id: shown.id)
        var size = shown.size
        if let path, size != Int64(clamping: file.size) {
            size = MediaBoxContent.contentSize(path: path) ?? size
        }
        let resource: LocalFileMediaResource
        switch tghubSyncFileChange(shown: size.map { UInt64(clamping: $0) }, isShownHere: path != nil, isOther: previous.map { $0.blob != file.blob } ?? false, size: file.size) {
        case .nothing:
            return
        case .now:
            guard let remote = self.remoteMedia(target, info: info, file: file) else {
                return
            }
            self.replaceMedia(target, media.map { item -> Media in
                return item.id?.namespace == Namespaces.Media.TGHubSync ? remote.media : item
            }, info: nil)
            self.deleteFiles(media.filter { $0.id?.namespace == Namespaces.Media.TGHubSync })
            resource = remote.resource
        case .whenLoaded:
            resource = LocalFileMediaResource(fileId: Int64.random(in: 1 ... Int64.max), size: Int64(clamping: file.size))
            self.rows.set(TGHubSyncRow.key(TGHubSyncRow.resource, number: resource.fileId), target.tghubSyncEncoded())
            self.rows.set(TGHubSyncRow.key(TGHubSyncRow.replacement, target), TGHubSyncReplacement(fileId: resource.fileId, blob: file.blob).data)
        }
        if self.downloadsMedia, !self.isClearedHere(target), let chat = self.chat(id.peerId), chat.settings.downloadsSynced(info.kind, in: chat.mediaKind) {
            self.downloads.append(resource)
        }
    }

    /// Shows the larger files that are here by now in place of the ones loaded before.
    func settleReplacements() {
        for row in self.rows.rows(prefix: TGHubSyncRow.replacement) {
            guard let target = try? TGHubSyncTarget.tghubSyncDecoded(Data(row.key.dropFirst(TGHubSyncRow.replacement.count))), let waiting = TGHubSyncReplacement(row.value) else {
                self.rows.remove(row.key)
                continue
            }
            if self.isStashed(target) {
                // Hidden for now: it is looked at again when it is shown.
                continue
            }
            let media = self.media(target)
            guard self.remoteResource(media) != nil, let info = tghubSyncMedia(media, spoiler: false) else {
                self.dropReplacement(target)
                continue
            }
            guard let path = self.history.postbox.mediaBox.completedResourceStoragePath(id: LocalFileMediaResource(fileId: waiting.fileId).id), let size = MediaBoxContent.contentSize(path: path) else {
                if self.file(target)?.blob != waiting.blob {
                    self.dropReplacement(target)
                }
                continue
            }
            let loaded = tghubSyncRemoteMedia(info, size: UInt64(clamping: size), fileId: waiting.fileId)
            self.rows.remove(row.key)
            self.replaceMedia(target, media.map { item -> Media in
                return item.id?.namespace == Namespaces.Media.TGHubSync ? loaded : item
            }, info: nil)
            self.deleteFiles(media.filter { $0.id?.namespace == Namespaces.Media.TGHubSync })
        }
    }

    /// Whether the message or its media is put aside.
    private func isStashed(_ target: TGHubSyncTarget) -> Bool {
        if case let .copy(key) = target, self.rows.get(TGHubSyncRow.key(TGHubSyncRow.stash, key)) != nil {
            return true
        }
        return self.rows.get(TGHubSyncRow.key(TGHubSyncRow.stashedMedia, target)) != nil
    }

    /// The server has the file no more: what was not loaded becomes a placeholder again.
    private func forgetFile(_ target: TGHubSyncTarget) {
        self.rows.remove(TGHubSyncRow.key(TGHubSyncRow.file, target))
        guard let id = tghubSyncMessageId(target.message, accountPeerId: self.accountPeerId) else {
            return
        }
        let media = self.media(target)
        guard let item = media.first(where: { $0.id?.namespace == Namespaces.Media.TGHubSync }), let resource = tghubLocalResources(item).first, !self.isLocal(resource) else {
            return
        }
        self.rows.remove(TGHubSyncRow.key(TGHubSyncRow.resource, number: resource.fileId))
        let placeholders = media.map { item -> Media in
            return item.id?.namespace == Namespaces.Media.TGHubSync ? tghubExpiredPlaceholder(item) : item
        }
        switch target {
        case .copy:
            self.setMedia(tghubCopyId(id), placeholders)
        case let .version(key):
            self.updateVersions(id, { self.key(of: $0, id: id) == key ? $0.with(media: placeholders, mediaInfo: $0.mediaInfo) : $0 })
        }
    }

    private func setMedia(_ copyId: MessageId, _ media: [Media]) {
        self.transaction.updateMessage(copyId, update: { current in
            return .update(tghubStoreMessage(current, media: media))
        })
    }

    /// Deletes the files of these media, with what is remembered of them.
    private func deleteFiles(_ media: [Media]) {
        let resources = media.flatMap(tghubLocalResources)
        for resource in resources {
            self.rows.remove(TGHubSyncRow.key(TGHubSyncRow.resource, number: resource.fileId))
        }
        self.history.removeResources(resources.map(\.id))
    }

    // MARK: Versions

    private func versions(_ id: MessageId) -> [TGHubMessageVersion] {
        return tghubDecodeVersions(self.transaction.retrieveItemCacheEntry(id: tghubVersionsEntryId(id)))
    }

    /// The date of the message, which old versions were saved without: from the message or its copy, if one is here.
    func messageDate(_ version: TGHubMessageVersion, id: MessageId) -> Int32? {
        if version.messageDate > 0 {
            return version.messageDate
        }
        return (self.transaction.getMessage(id) ?? self.transaction.getMessage(tghubCopyId(id)))?.timestamp
    }

    /// Whether the version is of the message a record names: the date is part of the name. True if it is not known.
    private func isVersion(_ version: TGHubMessageVersion, id: MessageId, of name: TGHubSyncMessageId) -> Bool {
        guard let date = self.messageDate(version, id: id) else {
            return true
        }
        return tghubSyncTimestamp(date) == name.date
    }

    func key(of version: TGHubMessageVersion, id: MessageId) -> TGHubSyncVersionKey? {
        guard let date = self.messageDate(version, id: id), let message = tghubSyncMessageKey(id: id, timestamp: date, accountPeerId: self.accountPeerId) else {
            return nil
        }
        return tghubSyncVersionKey(message: message, date: version.date, text: version.text)
    }

    /// Changes versions without removing any.
    private func updateVersions(_ id: MessageId, _ f: (TGHubMessageVersion) -> TGHubMessageVersion) {
        let versions = self.versions(id)
        if versions.isEmpty {
            return
        }
        self.transaction.putItemCacheEntry(id: tghubVersionsEntryId(id), entry: tghubEncodeVersions(versions.map(f)))
        self.history.refreshShownVersions(of: id, transaction: self.transaction)
    }

    private func removeVersions(_ id: MessageId, where matches: (TGHubMessageVersion) -> Bool) {
        var media: [Media] = []
        let resourceIds = self.history.rewriteVersions(peerId: id.peerId, transaction: self.transaction, { versionId, version in
            if versionId == id && matches(version) {
                media.append(contentsOf: version.files)
                return nil
            }
            return version
        })
        for resource in media.flatMap(tghubLocalResources) {
            self.rows.remove(TGHubSyncRow.key(TGHubSyncRow.resource, number: resource.fileId))
        }
        self.history.removeResources(resourceIds)
    }

    // MARK: Merged

    private mutating func applyMerged(_ body: TGHubSyncBody) {
        switch body {
        case let .copy(copy):
            self.applyCopy(copy)
        case let .version(version):
            self.applyVersion(version)
        case let .eraseMessages(erase):
            for id in erase.ids {
                self.eraseMessage(id, peer: erase.peer)
            }
            self.forgetWaiting(where: { $0.message.peer == erase.peer && erase.ids.contains($0.message.within) })
        case let .eraseVersions(erase):
            for key in erase.keys {
                self.eraseVersion(key)
            }
        case let .eraseMedia(erase):
            // `until` is about these messages alone: the engine tells what else is erased by naming it.
            for id in erase.ids {
                self.eraseMedia(id, peer: erase.peer, until: erase.until)
            }
        case let .seen(seen):
            self.applySeen(seen)
        case let .file(file):
            let previous = self.file(file.target)
            self.rows.set(TGHubSyncRow.key(TGHubSyncRow.file, file.target), file.tghubSyncEncoded())
            if let gone = self.gone(file.target), gone.isFile, !gone.isMessage {
                // Another device has brought it back.
                self.forgetGone(file.target, file: true)
                self.showStashedMedia(file.target)
            }
            self.applyFile(file.target)
            let wasHidden = self.takeOut(file.target)
            self.replaceShown(by: file, previous: previous)
            if wasHidden {
                self.stash(file.target.message)
            }
            self.compareOwnFile(file.target)
        case let .evict(blobs):
            let evicted = Set(blobs)
            for row in self.rows.rows(prefix: TGHubSyncRow.file) {
                if let file = try? TGHubSyncFile.tghubSyncDecoded(row.value), evicted.contains(file.blob) {
                    self.forgetFile(file.target)
                }
            }
        case .ownClear, .other:
            break
        }
    }

    private func wait(_ target: TGHubSyncTarget, _ body: TGHubSyncBody) {
        self.rows.remove(TGHubSyncRow.key(TGHubSyncRow.waitingAside, target))
        self.forgetGone(target, message: true)
        self.rows.set(TGHubSyncRow.key(TGHubSyncRow.waiting, target), TGHubSyncMerged(body).tghubSyncEncoded())
    }

    private func waitingTarget(_ value: Data) -> TGHubSyncTarget? {
        guard let merged = try? TGHubSyncMerged.tghubSyncDecoded(value) else {
            return nil
        }
        switch merged.body {
        case let .copy(copy):
            return .copy(copy.key)
        case let .version(version):
            return .version(TGHubSyncVersionKey(message: version.message, date: version.date, text: tghubSyncTextHash(version.text.text)))
        default:
            return nil
        }
    }

    /// Waiting records that another device has erased are put aside, or, with `back`, wait for their chat again.
    private func setWaitingAside(back: Bool, where matches: (TGHubSyncTarget) -> Bool) {
        let from = back ? TGHubSyncRow.waitingAside : TGHubSyncRow.waiting
        let to = back ? TGHubSyncRow.waiting : TGHubSyncRow.waitingAside
        for row in self.rows.rows(prefix: from) {
            if let target = self.waitingTarget(row.value), matches(target) {
                self.rows.remove(row.key)
                self.rows.set(TGHubSyncRow.key(to, target), row.value)
            }
        }
    }

    private func forgetWaiting(where matches: (TGHubSyncTarget) -> Bool) {
        for prefix in [TGHubSyncRow.waiting, TGHubSyncRow.waitingAside] {
            for row in self.rows.rows(prefix: prefix) {
                if let target = self.waitingTarget(row.value), matches(target) {
                    self.forgetTarget(target)
                }
            }
        }
    }

    /// Records whose chat has become known since.
    mutating func applyWaiting() {
        for row in self.rows.rows(prefix: TGHubSyncRow.waiting) {
            guard let merged = try? TGHubSyncMerged.tghubSyncDecoded(row.value) else {
                self.rows.remove(row.key)
                continue
            }
            let peer: TGHubSyncPeer
            switch merged.body {
            case let .copy(copy):
                peer = copy.key.peer
            case let .version(version):
                peer = version.message.peer
            default:
                self.rows.remove(row.key)
                continue
            }
            if let peerId = tghubSyncPeerId(peer), self.transaction.getPeer(peerId) != nil {
                self.rows.remove(row.key)
                self.applyMerged(merged.body)
            }
        }
    }

    private mutating func applyCopy(_ copy: TGHubSyncCopy) {
        let target = TGHubSyncTarget.copy(copy.key)
        guard let id = tghubSyncMessageId(copy.key, accountPeerId: self.accountPeerId), copy.key.date > 0, !self.isHiddenHere(target, captured: copy.captured) else {
            return
        }
        guard let chat = self.chat(id.peerId) else {
            self.wait(target, .copy(copy))
            return
        }
        self.unstash(copy.key)
        self.rows.remove(TGHubSyncRow.key(TGHubSyncRow.captured, target))
        let copyId = tghubCopyId(id)
        var facts = tghubSyncFacts(copy, now: self.now)
        if let current = self.transaction.getMessage(copyId), let currentFacts = current.tghubDeleted {
            let isOtherText = tghubSyncIsOtherText(copy.content, than: current.text)
            if !currentFacts.isForeign || (isOtherText && !current.text.isEmpty) {
                // This device's own copy stays as it is, and only learns what it does not know. So does any other whose
                // text would change: nobody replaces what is saved already without a word.
                let isDeletionNew = facts.isDeleted && !currentFacts.isDeleted
                let updated = TGHubDeletedMessageAttribute(
                    deletedAt: isDeletionNew ? facts.deletedAt : currentFacts.deletedAt,
                    originalNamespace: currentFacts.originalNamespace,
                    burnt: currentFacts.burnt || facts.burnt,
                    viewed: currentFacts.viewed || facts.viewed,
                    isDeleted: currentFacts.isDeleted || facts.isDeleted,
                    isForeign: currentFacts.isForeign,
                    noForwards: current.tghubIsProtectedCopy || (facts.noForwards ?? false),
                    selfDestruct: currentFacts.selfDestruct || facts.selfDestruct,
                    keptByMe: currentFacts.keptByMe || facts.keptByMe,
                    mediaInfo: currentFacts.mediaInfo ?? (tghubSyncIsPlaceholder(current.media) ? facts.mediaInfo : nil),
                    isExpired: currentFacts.isExpired
                )
                self.history.updateFacts(copyId: copyId, transaction: self.transaction, { _ in updated })
                if isDeletionNew {
                    self.countUnseen(copyId, captured: copy.captured)
                }
                self.noteCaptured(target, copy.captured, own: updated.deletedAt)
                if isOtherText {
                    self.keepOtherText(copy, id: id)
                }
                self.applyFile(target)
                return
            }
            // Loaded media stay; a record's description may have become fuller.
            var media = current.media
            if media.isEmpty || tghubSyncIsPlaceholder(media) {
                media = self.shownMedia(target, info: copy.content.media, captured: copy.captured, peerId: id.peerId)
            }
            if copy.content.media == nil {
                facts = facts.with(mediaInfo: currentFacts.mediaInfo)
            }
            let updated = tghubSyncStoreMessage(copy, copyId: copyId, isForum: chat.isForum, media: media, facts: facts)
            self.transaction.updateMessage(copyId, update: { _ in
                return .update(updated)
            })
            if facts.isDeleted && !currentFacts.isDeleted {
                self.countUnseen(copyId, captured: copy.captured)
            }
            return
        }
        guard chat.settings.saveDeleted, chat.settings.deletedIn.contains(chat.kind.rawValue), self.isWithinTerm(copy.captured, chat.settings, chat.kind) else {
            return
        }
        let media = self.shownMedia(target, info: copy.content.media, captured: copy.captured, peerId: id.peerId)
        self.insert(tghubSyncStoreMessage(copy, copyId: copyId, isForum: chat.isForum, media: media, facts: facts), peerId: id.peerId)
        self.countUnseen(copyId, captured: copy.captured)
    }

    /// A copy another device has saved counts as unread like this device's own, but not one from before this device was
    /// connected.
    private mutating func countUnseen(_ copyId: MessageId, captured: UInt32) {
        let connectedAt: Int32?
        if let known = self.since {
            connectedAt = known
        } else {
            connectedAt = TGHubSyncMeta.read(self.rows)?.since
            self.since = .some(connectedAt)
        }
        guard let since = connectedAt, tghubSyncLocalTimestamp(captured) >= since else {
            return
        }
        let applier = self
        self.history.readMarks.addUnseenCopies([copyId], transaction: self.transaction, seenElsewhere: { applier.seenCopies($0) })
    }

    /// The text of a record that differs from the saved one is shown beside it, in the edit history of the message.
    private func keepOtherText(_ copy: TGHubSyncCopy, id: MessageId) {
        let text = tghubSyncShownText(copy.content)
        let date = copy.content.edited ?? copy.key.date
        let key = tghubSyncVersionKey(message: copy.key, date: tghubSyncLocalTimestamp(date), text: text)
        var versions = self.versions(id)
        if text.isEmpty || versions.contains(where: { $0.text == text }) || self.isHiddenHere(.version(key), captured: copy.captured) {
            return
        }
        let entities = tghubSyncLocalEntities(copy.content.text)
        let version = TGHubMessageVersion(
            text: text,
            entities: entities.isEmpty ? nil : TextEntitiesMessageAttribute(entities: entities),
            media: [],
            date: tghubSyncLocalTimestamp(date),
            replacedAt: min(tghubSyncLocalTimestamp(copy.captured), self.now),
            messageDate: tghubSyncLocalTimestamp(copy.key.date),
            isForeign: true
        )
        let index = versions.firstIndex(where: { $0.date > version.date }) ?? versions.count
        versions.insert(version, at: index)
        self.transaction.putItemCacheEntry(id: tghubVersionsEntryId(id), entry: tghubEncodeVersions(versions))
        self.history.indexVersions(of: id, transaction: self.transaction)
        self.history.refreshShownVersions(of: id, transaction: self.transaction)
    }

    private func insert(_ message: StoreMessage, peerId: PeerId) {
        let _ = self.transaction.addMessages([message], location: .Random)
        self.history.addKeptPeer(peerId, transaction: self.transaction)
    }

    private mutating func applyVersion(_ record: TGHubSyncVersion) {
        let key = TGHubSyncVersionKey(message: record.message, date: record.date, text: tghubSyncTextHash(record.text.text))
        let target = TGHubSyncTarget.version(key)
        guard let id = tghubSyncMessageId(record.message, accountPeerId: self.accountPeerId), record.message.date > 0, !self.isHiddenHere(target, captured: record.captured) else {
            return
        }
        guard let chat = self.chat(id.peerId) else {
            self.wait(target, .version(record))
            return
        }
        self.forgetGone(target, message: true)
        self.rows.remove(TGHubSyncRow.key(TGHubSyncRow.captured, target))
        var versions = self.versions(id)
        if let index = versions.firstIndex(where: { self.key(of: $0, id: id) == key }) {
            let current = versions[index]
            if !current.isForeign {
                let info = current.mediaInfo ?? (tghubSyncIsPlaceholder(current.media) ? record.media?.tghubSyncEncoded() : nil)
                versions[index] = current.with(media: current.media, mediaInfo: info).with(hiding: 0)
                self.noteCaptured(target, record.captured, own: current.replacedAt)
            } else {
                var media = current.media
                if media.isEmpty || tghubSyncIsPlaceholder(media) {
                    media = self.shownMedia(target, info: record.media, captured: record.captured, peerId: id.peerId)
                }
                versions[index] = tghubSyncLocalVersion(record, media: media, now: self.now)
            }
            self.transaction.putItemCacheEntry(id: tghubVersionsEntryId(id), entry: tghubEncodeVersions(versions))
            self.history.refreshShownVersions(of: id, transaction: self.transaction)
            self.applyFile(target)
            return
        }
        guard chat.settings.saveEdits, chat.settings.editsIn.contains(chat.kind.rawValue), self.isWithinTerm(record.captured, chat.settings, chat.kind) else {
            return
        }
        let media = self.shownMedia(target, info: record.media, captured: record.captured, peerId: id.peerId)
        let version = tghubSyncLocalVersion(record, media: media, now: self.now)
        let index = versions.firstIndex(where: { $0.date > version.date }) ?? versions.count
        versions.insert(version, at: index)
        self.transaction.putItemCacheEntry(id: tghubVersionsEntryId(id), entry: tghubEncodeVersions(versions))
        self.history.indexVersions(of: id, transaction: self.transaction)
        self.history.refreshShownVersions(of: id, transaction: self.transaction)
    }

    // MARK: When it was saved

    private func noteCaptured(_ target: TGHubSyncTarget, _ captured: UInt32, own: Int32) {
        if captured < tghubSyncTimestamp(own) {
            self.rows.set(TGHubSyncRow.key(TGHubSyncRow.captured, target), TGHubSyncRow.key(Data([0]), number: Int64(captured)))
        }
    }

    /// When this copy or version was saved first on any device; nil if it is not here. A hidden copy has to be taken out
    /// before.
    private func captured(_ target: TGHubSyncTarget) -> UInt32? {
        for prefix in [TGHubSyncRow.waiting, TGHubSyncRow.waitingAside] {
            if let merged = self.rows.get(TGHubSyncRow.key(prefix, target)).flatMap({ try? TGHubSyncMerged.tghubSyncDecoded($0) }) {
                switch merged.body {
                case let .copy(copy):
                    return copy.captured
                case let .version(version):
                    return version.captured
                default:
                    break
                }
            }
        }
        guard let id = tghubSyncMessageId(target.message, accountPeerId: self.accountPeerId) else {
            return nil
        }
        let own: Int32
        switch target {
        case let .copy(key):
            guard let message = self.transaction.getMessage(tghubCopyId(id)), message.timestamp == tghubSyncLocalTimestamp(key.date), let facts = message.tghubDeleted else {
                return nil
            }
            own = facts.deletedAt
        case let .version(key):
            guard let version = self.versions(id).first(where: { self.key(of: $0, id: id) == key }) else {
                return nil
            }
            // As in the record (`tghubSyncVersionRecord`).
            own = version.replacedAt > 0 ? version.replacedAt : version.date
        }
        let earlier = self.rows.get(TGHubSyncRow.key(TGHubSyncRow.captured, target)).flatMap(TGHubSyncRow.number).flatMap { UInt32(exactly: $0) }
        return min(tghubSyncTimestamp(own), earlier ?? UInt32.max)
    }

    /// The copy, the versions and the waiting records of a message whose media is erased with what was saved up to
    /// `until`. Found anew each time: several erasures of one message may come, and `captured` may have changed since.
    private func erasedTargets(_ key: TGHubSyncMessageKey, until: UInt32?) -> [TGHubSyncTarget] {
        var targets: [TGHubSyncTarget] = [.copy(key)]
        for target in self.waitingTargets(of: key) where !targets.contains(target) {
            targets.append(target)
        }
        if let id = tghubSyncMessageId(key, accountPeerId: self.accountPeerId) {
            for version in self.versions(id) {
                if let versionKey = self.key(of: version, id: id), versionKey.message == key {
                    targets.append(.version(versionKey))
                }
            }
        }
        return targets.filter { tghubSyncErases(until: until, captured: self.captured($0)) }
    }

    // MARK: Erased here for good

    private func key(_ id: TGHubSyncMessageId, peer: TGHubSyncPeer) -> TGHubSyncMessageKey {
        return TGHubSyncMessageKey(peer: peer, date: id.date, id: id.id)
    }

    private func forgetTarget(_ target: TGHubSyncTarget) {
        for prefix in [TGHubSyncRow.file, TGHubSyncRow.hidden, TGHubSyncRow.waiting, TGHubSyncRow.waitingAside, TGHubSyncRow.gone, TGHubSyncRow.captured, TGHubSyncRow.own, TGHubSyncRow.cleared] {
            self.rows.remove(TGHubSyncRow.key(prefix, target))
        }
        self.dropReplacement(target)
        let stashed = TGHubSyncRow.key(TGHubSyncRow.stashedMedia, target)
        if let data = self.rows.get(stashed) {
            self.deleteFiles(tghubSyncUnstashMedia(data))
            self.rows.remove(stashed)
        }
    }

    private func eraseMessage(_ id: TGHubSyncMessageId, peer: TGHubSyncPeer) {
        let key = self.key(id, peer: peer)
        guard let messageId = tghubSyncMessageId(key, accountPeerId: self.accountPeerId) else {
            return
        }
        let stash = TGHubSyncRow.key(TGHubSyncRow.stash, key)
        if let data = self.rows.get(stash) {
            self.deleteFiles(tghubSyncUnstash(data, copyId: tghubCopyId(messageId)).tghubFiles)
            self.rows.remove(stash)
        }
        for version in self.versions(messageId) {
            if let versionKey = self.key(of: version, id: messageId), versionKey.message == key {
                self.forgetTarget(.version(versionKey))
            }
        }
        self.forgetTarget(.copy(key))
        if let message = self.transaction.getMessage(tghubCopyId(messageId)), message.timestamp == tghubSyncLocalTimestamp(id.date) {
            self.deleteFiles(message.tghubFiles)
            self.transaction.deleteMessages([message.id], forEachMedia: nil)
            tghubForgetUnseenCopies(transaction: self.transaction, ids: [message.id])
        }
        self.removeVersions(messageId, where: { self.isVersion($0, id: messageId, of: id) })
        self.history.pruneKeptPeers([messageId.peerId], transaction: self.transaction)
    }

    private func eraseVersion(_ key: TGHubSyncVersionKey) {
        self.forgetTarget(.version(key))
        guard let id = tghubSyncMessageId(key.message, accountPeerId: self.accountPeerId) else {
            return
        }
        self.removeVersions(id, where: { self.key(of: $0, id: id) == key })
        self.history.pruneKeptPeers([id.peerId], transaction: self.transaction)
    }

    /// The copy and the versions of a message that have media.
    private func mediaTargets(_ id: TGHubSyncMessageId, peer: TGHubSyncPeer) -> [(target: TGHubSyncTarget, media: [Media])] {
        let key = self.key(id, peer: peer)
        guard let messageId = tghubSyncMessageId(key, accountPeerId: self.accountPeerId) else {
            return []
        }
        var result: [(target: TGHubSyncTarget, media: [Media])] = []
        if let message = self.transaction.getMessage(tghubCopyId(messageId)), message.timestamp == tghubSyncLocalTimestamp(id.date), tghubSyncMedia(message.media, spoiler: false) != nil {
            result.append((target: TGHubSyncTarget.copy(key), media: message.media))
        }
        for version in self.versions(messageId) {
            if tghubSyncMedia(version.media, spoiler: false) != nil, let versionKey = self.key(of: version, id: messageId), versionKey.message == key {
                result.append((target: TGHubSyncTarget.version(versionKey), media: version.media))
            }
        }
        return result
    }

    private func replaceMedia(_ target: TGHubSyncTarget, _ media: [Media], info: Data?) {
        guard let id = tghubSyncMessageId(target.message, accountPeerId: self.accountPeerId) else {
            return
        }
        switch target {
        case .copy:
            let copyId = tghubCopyId(id)
            self.setMedia(copyId, media)
            if let info {
                self.history.updateFacts(copyId: copyId, transaction: self.transaction, { $0.with(mediaInfo: info) })
            }
        case let .version(key):
            self.updateVersions(id, { self.key(of: $0, id: id) == key ? $0.with(media: media, mediaInfo: info ?? $0.mediaInfo) : $0 })
        }
    }

    private func placeholders(_ media: [Media]) -> [Media] {
        return media.map { item -> Media in
            return tghubSavedKind(item) == nil ? item : tghubExpiredPlaceholder(item)
        }
    }

    /// The records of this message that wait for its chat.
    private func waitingTargets(of key: TGHubSyncMessageKey) -> [TGHubSyncTarget] {
        let rows = self.rows.rows(prefix: TGHubSyncRow.waiting) + self.rows.rows(prefix: TGHubSyncRow.waitingAside)
        return rows.compactMap { self.waitingTarget($0.value) }.filter { $0.message == key }
    }

    private func eraseMedia(_ id: TGHubSyncMessageId, peer: TGHubSyncPeer, until: UInt32?) {
        let key = self.key(id, peer: peer)
        let wasHidden = self.takeOut(key)
        let targets = Set(self.erasedTargets(key, until: until))
        if let messageId = tghubSyncMessageId(key, accountPeerId: self.accountPeerId) {
            self.history.mediaCompletion?.cancel(where: { item in
                switch item.target {
                case let .copy(id):
                    return id == tghubCopyId(messageId) && targets.contains(.copy(key))
                case let .version(id, date, text):
                    return id == messageId && targets.contains(.version(tghubSyncVersionKey(message: key, date: date, text: text)))
                }
            })
        }
        for target in targets {
            let stashed = TGHubSyncRow.key(TGHubSyncRow.stashedMedia, target)
            if let data = self.rows.get(stashed) {
                self.deleteFiles(tghubSyncUnstashMedia(data))
                self.rows.remove(stashed)
            }
            self.rows.remove(TGHubSyncRow.key(TGHubSyncRow.file, target))
            self.rows.remove(TGHubSyncRow.key(TGHubSyncRow.own, target))
            self.rows.remove(TGHubSyncRow.key(TGHubSyncRow.cleared, target))
            self.dropReplacement(target)
            self.forgetGone(target, file: true)
        }
        for item in self.mediaTargets(id, peer: peer) where targets.contains(item.target) {
            self.deleteFiles(item.media)
            self.replaceMedia(item.target, self.placeholders(item.media), info: tghubSyncMedia(item.media, spoiler: false)?.tghubSyncEncoded())
        }
        if wasHidden {
            self.stash(key)
        }
    }

    // MARK: Erased elsewhere: hidden until it is certain

    private mutating func applyErased(_ body: TGHubSyncBody) {
        switch body {
        case let .eraseMessages(erase):
            for id in erase.ids {
                self.hide(id, peer: erase.peer)
            }
            self.setWaitingAside(back: false, where: { $0.message.peer == erase.peer && erase.ids.contains($0.message.within) })
        case let .eraseVersions(erase):
            for key in erase.keys {
                if let id = tghubSyncMessageId(key.message, accountPeerId: self.accountPeerId) {
                    self.updateVersions(id, { self.key(of: $0, id: id) == key ? $0.with(hiding: $0.hiding | TGHubSyncHiding.version) : $0 })
                }
            }
            let targets = Set(erase.keys.map { TGHubSyncTarget.version($0) })
            self.setWaitingAside(back: false, where: { targets.contains($0) })
            for target in targets {
                self.forgetGone(target, message: true)
            }
        case let .eraseMedia(erase):
            for id in erase.ids {
                let key = self.key(id, peer: erase.peer)
                let wasHidden = self.takeOut(key)
                let targets = Set(self.erasedTargets(key, until: erase.until))
                // Nothing is here of these yet: an empty row keeps their files from being shown.
                for target in self.waitingTargets(of: key) where targets.contains(target) {
                    let row = TGHubSyncRow.key(TGHubSyncRow.stashedMedia, target)
                    if self.rows.get(row) == nil {
                        self.rows.set(row, tghubSyncStashMedia([]))
                    }
                }
                for item in self.mediaTargets(id, peer: erase.peer) where targets.contains(item.target) {
                    self.rows.set(TGHubSyncRow.key(TGHubSyncRow.stashedMedia, item.target), tghubSyncStashMedia(item.media))
                    self.replaceMedia(item.target, self.placeholders(item.media), info: tghubSyncMedia(item.media, spoiler: false)?.tghubSyncEncoded())
                }
                // From now on the engine counts the days.
                for target in targets {
                    self.forgetGone(target, file: true)
                }
                if wasHidden {
                    self.stash(key)
                }
            }
        default:
            break
        }
    }

    private func hide(_ id: TGHubSyncMessageId, peer: TGHubSyncPeer) {
        let key = self.key(id, peer: peer)
        guard let messageId = tghubSyncMessageId(key, accountPeerId: self.accountPeerId) else {
            return
        }
        self.stash(key)
        // From now on the engine counts the days.
        self.forgetGone(.copy(key), message: true)
        self.updateVersions(messageId, { self.isVersion($0, id: messageId, of: id) ? $0.with(hiding: $0.hiding | TGHubSyncHiding.message) : $0 })
    }

    /// Takes a kept copy out of the chat, but keeps all of it.
    private func stash(_ key: TGHubSyncMessageKey) {
        guard let id = tghubSyncMessageId(key, accountPeerId: self.accountPeerId), let message = self.transaction.getMessage(tghubCopyId(id)), message.timestamp == tghubSyncLocalTimestamp(key.date) else {
            return
        }
        self.rows.set(TGHubSyncRow.key(TGHubSyncRow.stash, key), tghubSyncStash(message))
        self.transaction.deleteMessages([message.id], forEachMedia: nil)
        tghubForgetUnseenCopies(transaction: self.transaction, ids: [message.id])
    }

    /// Puts a hidden copy back into the chat, to be hidden again in the same transaction. False if there is none.
    private func takeOut(_ key: TGHubSyncMessageKey) -> Bool {
        guard let data = self.rows.get(TGHubSyncRow.key(TGHubSyncRow.stash, key)), let id = tghubSyncMessageId(key, accountPeerId: self.accountPeerId) else {
            return false
        }
        let copyId = tghubCopyId(id)
        if self.transaction.getMessage(copyId) != nil {
            return false
        }
        self.insert(tghubSyncUnstash(data, copyId: copyId), peerId: id.peerId)
        return true
    }

    private func unstash(_ key: TGHubSyncMessageKey) {
        self.forgetGone(.copy(key), message: true)
        let row = TGHubSyncRow.key(TGHubSyncRow.stash, key)
        guard let data = self.rows.get(row), let id = tghubSyncMessageId(key, accountPeerId: self.accountPeerId) else {
            return
        }
        self.rows.remove(row)
        let copyId = tghubCopyId(id)
        if self.transaction.getMessage(copyId) != nil {
            return
        }
        let message = tghubSyncUnstash(data, copyId: copyId)
        let facts = message.attributes.compactMap { $0 as? TGHubDeletedMessageAttribute }.first
        if let facts, self.isHiddenHere(.copy(key), captured: tghubSyncTimestamp(facts.deletedAt)) {
            // The user has cleared the chat on this device meanwhile.
            self.deleteFiles(message.tghubFiles)
            return
        }
        self.insert(message, peerId: id.peerId)
    }

    /// Versions the user has removed on this device while they were hidden.
    private func removeVersionsHiddenHere(_ id: MessageId) {
        self.removeVersions(id, where: { version in
            guard version.hiding == 0, let key = self.key(of: version, id: id) else {
                return false
            }
            return self.isHiddenHere(.version(key), captured: tghubSyncTimestamp(version.replacedAt))
        })
    }

    /// Shows a file alone again. Its message may be hidden itself.
    private mutating func showStashedMedia(_ target: TGHubSyncTarget) {
        guard let id = tghubSyncMessageId(target.message, accountPeerId: self.accountPeerId) else {
            return
        }
        let wasHidden = self.takeOut(target)
        self.returnMedia(target, id: id)
        if wasHidden {
            self.stash(target.message)
        }
    }

    private func takeOut(_ target: TGHubSyncTarget) -> Bool {
        if case let .copy(key) = target {
            return self.takeOut(key)
        }
        return false
    }

    /// Shows the media of a target again that another device had erased.
    private mutating func returnMedia(_ target: TGHubSyncTarget, id: MessageId) {
        let row = TGHubSyncRow.key(TGHubSyncRow.stashedMedia, target)
        guard let data = self.rows.get(row) else {
            return
        }
        let media = tghubSyncUnstashMedia(data)
        guard let info = tghubSyncMedia(media, spoiler: false) else {
            self.rows.remove(row)
            self.applyFile(target)
            return
        }
        let captured: Int32?
        switch target {
        case .copy:
            captured = self.transaction.getMessage(tghubCopyId(id))?.tghubDeleted?.deletedAt
        case let .version(key):
            captured = self.versions(id).first(where: { self.key(of: $0, id: id) == key })?.replacedAt
        }
        guard let captured else {
            // The message itself is still hidden.
            return
        }
        self.rows.remove(row)
        if !self.isMediaHiddenHere(target, info.kind, captured: tghubSyncTimestamp(captured)) {
            self.replaceMedia(target, media, info: nil)
        } else {
            self.deleteFiles(media)
        }
    }

    private mutating func applyReturned(_ body: TGHubSyncBody) {
        switch body {
        case let .eraseMessages(erase):
            for id in erase.ids {
                let key = self.key(id, peer: erase.peer)
                guard let messageId = tghubSyncMessageId(key, accountPeerId: self.accountPeerId) else {
                    continue
                }
                self.unstash(key)
                self.updateVersions(messageId, { $0.with(hiding: $0.hiding & ~TGHubSyncHiding.message) })
                self.removeVersionsHiddenHere(messageId)
                self.passAgain(messageId)
            }
            self.setWaitingAside(back: true, where: { $0.message.peer == erase.peer && erase.ids.contains($0.message.within) })
        case let .eraseVersions(erase):
            for key in erase.keys {
                if let id = tghubSyncMessageId(key.message, accountPeerId: self.accountPeerId) {
                    self.updateVersions(id, { self.key(of: $0, id: id) == key ? $0.with(hiding: $0.hiding & ~TGHubSyncHiding.version) : $0 })
                    self.removeVersionsHiddenHere(id)
                    self.passAgain(id)
                }
            }
            let targets = Set(erase.keys.map { TGHubSyncTarget.version($0) })
            self.setWaitingAside(back: true, where: { targets.contains($0) })
            for target in targets {
                self.forgetGone(target, message: true)
            }
        case let .eraseMedia(erase):
            for id in erase.ids {
                let key = self.key(id, peer: erase.peer)
                guard let messageId = tghubSyncMessageId(key, accountPeerId: self.accountPeerId) else {
                    continue
                }
                let wasHidden = self.takeOut(key)
                // What is gone with a disconnected device stays hidden until the user decides. If an earlier erasure still
                // counts, it comes next.
                for target in self.erasedTargets(key, until: erase.until) where !(self.gone(target)?.isFile ?? false) {
                    self.returnMedia(target, id: messageId)
                    // The server may have deleted the file since. If it has not, the engine tells of it again.
                    self.forgetFile(target)
                }
                if wasHidden {
                    self.stash(key)
                }
                self.passAgain(messageId)
            }
        default:
            break
        }
    }

    /// What this device has saved itself of a message goes to the engine once more, files too.
    private func passAgain(_ id: MessageId) {
        var items: [TGHubSyncOutboxItem] = []
        let copyId = tghubCopyId(id)
        // The files are named here, since `upload` leaves out what was on the server before; the engine ignores those it
        // still has.
        if let message = self.transaction.getMessage(copyId), let facts = message.tghubDeleted, !facts.isForeign {
            items.append(contentsOf: tghubSyncCopyItems([copyId]))
            if let key = tghubSyncMessageKey(id: id, timestamp: message.timestamp, accountPeerId: self.accountPeerId), self.localResource(.copy(key)) != nil {
                items.append(.upload(.copy(key), again: false))
            }
        }
        let versions = self.versions(id).filter { !$0.isForeign }
        if !versions.isEmpty {
            items.append(tghubSyncVersionItem(id))
            for version in versions {
                if let key = self.key(of: version, id: id), self.localResource(.version(key)) != nil {
                    items.append(.upload(.version(key), again: false))
                }
            }
        }
        tghubSyncEnqueue(items, transaction: self.transaction)
    }

    private mutating func applyGone(_ lost: TGHubSyncLost, by: [Data]) {
        switch lost {
        case let .message(target):
            guard let id = tghubSyncMessageId(target.message, accountPeerId: self.accountPeerId) else {
                return
            }
            switch target {
            case let .copy(key):
                self.setWaitingAside(back: false, where: { $0 == target })
                self.unstash(key)
                if self.rows.get(TGHubSyncRow.key(TGHubSyncRow.waitingAside, target)) != nil {
                    self.noteGone(target, isFile: false, by: by)
                }
                guard let facts = self.transaction.getMessage(tghubCopyId(id))?.tghubDeleted else {
                    return
                }
                if facts.isForeign {
                    // Not deleted: the disconnection may itself have been the work of a stolen device.
                    self.rescue(target, self.media(target))
                    self.stash(key)
                    self.noteGone(target, isFile: false, by: by)
                } else {
                    self.passAgain(id)
                }
            case let .version(key):
                self.setWaitingAside(back: false, where: { $0 == target })
                if self.rows.get(TGHubSyncRow.key(TGHubSyncRow.waitingAside, target)) != nil {
                    self.noteGone(target, isFile: false, by: by)
                }
                guard let version = self.versions(id).first(where: { self.key(of: $0, id: id) == key }) else {
                    return
                }
                if version.isForeign {
                    self.rescue(target, version.media)
                    self.updateVersions(id, { self.key(of: $0, id: id) == key ? $0.with(hiding: $0.hiding | TGHubSyncHiding.version) : $0 })
                    self.noteGone(target, isFile: false, by: by)
                } else {
                    self.updateVersions(id, { self.key(of: $0, id: id) == key ? $0.with(hiding: 0) : $0 })
                    self.passAgain(id)
                }
            }
        case let .file(target):
            if self.gone(target)?.isMessage ?? false {
                // Its message is gone too: the file stays with it.
                return
            }
            let wasHidden = self.takeOut(target)
            defer {
                if wasHidden {
                    self.stash(target.message)
                }
            }
            if self.ownResource(target) != nil {
                self.rows.remove(TGHubSyncRow.key(TGHubSyncRow.file, target))
                tghubSyncEnqueue([.upload(target, again: false)], transaction: self.transaction)
                return
            }
            let media = self.media(target)
            let stashed = TGHubSyncRow.key(TGHubSyncRow.stashedMedia, target)
            if media.isEmpty && self.rows.get(TGHubSyncRow.key(TGHubSyncRow.waiting, target)) == nil {
                // There is no such message here.
                self.rows.remove(TGHubSyncRow.key(TGHubSyncRow.file, target))
            } else if self.rows.get(stashed) == nil {
                // What came with the message stays, but is not shown.
                self.rescue(target, media)
                self.rows.set(stashed, tghubSyncStashMedia(media))
                if let info = tghubSyncMedia(media, spoiler: false) {
                    self.replaceMedia(target, self.placeholders(media), info: info.tghubSyncEncoded())
                }
                self.noteGone(target, isFile: true, by: by)
            }
        case let .seen(peer, root):
            guard let key = self.readMarkKey(peer: peer, root: root) else {
                return
            }
            // One set here since does not go with those of the others.
            let mark = self.mark(key, peer: peer, root: root, received: 0)
            self.rows.remove(TGHubSyncApplier.seenRow(peer: peer, root: root))
            self.rows.remove(TGHubSyncApplier.seenRow(TGHubSyncRow.seenCopies, peer: peer, root: root))
            self.receivedMarks[key] = (id: mark, date: 0)
        case let .setting(key):
            // Ghost Mode's defaults are its least private ones: they are not taken from elsewhere.
            self.rows.remove(TGHubSyncRow.key(TGHubSyncRow.common, key))
            switch key {
            case let .saving(item):
                if let value = TGHubMessageHistorySettings.default.tghubSyncValues.first(where: { $0.item == item })?.value {
                    self.applySetting(TGHubSyncSetting(key: key, value: .number(value)))
                }
            case .exception(_, .save):
                self.applySetting(TGHubSyncSetting(key: key, value: .number(0)))
            case let .ghost(item):
                // Whoever had turned it off does not count any more.
                self.rows.remove(tghubSyncGhostOffRow(item))
            default:
                break
            }
        }
    }

    // MARK: Gone with a disconnected device: hidden until the user decides

    private func gone(_ target: TGHubSyncTarget) -> TGHubSyncGone? {
        return self.rows.get(TGHubSyncRow.key(TGHubSyncRow.gone, target)).flatMap { try? JSONDecoder().decode(TGHubSyncGone.self, from: $0) }
    }

    private func setGone(_ target: TGHubSyncTarget, _ gone: TGHubSyncGone) {
        let row = TGHubSyncRow.key(TGHubSyncRow.gone, target)
        if gone.isMessage || gone.isFile, let data = try? JSONEncoder().encode(gone) {
            self.rows.set(row, data)
        } else {
            self.rows.remove(row)
        }
    }

    /// `by`: the devices it may have come from. The engine tells it once.
    private func noteGone(_ target: TGHubSyncTarget, isFile: Bool, by: [Data]) {
        var gone = self.gone(target) ?? TGHubSyncGone(date: self.now)
        if isFile {
            gone.isFile = true
        } else {
            gone.isMessage = true
        }
        for id in by {
            if let name = self.devices.first(where: { $0.id == id })?.name, !name.isEmpty, !gone.devices.contains(name) {
                gone.devices.append(name)
            }
        }
        self.setGone(target, gone)
    }

    /// The message or the file is not hidden for this reason any more.
    private func forgetGone(_ target: TGHubSyncTarget, message: Bool = false, file: Bool = false) {
        guard var gone = self.gone(target) else {
            return
        }
        if message {
            gone.isMessage = false
        }
        if file {
            gone.isFile = false
        }
        self.setGone(target, gone)
    }

    /// The file of something hidden is loaded while the server still has it.
    private mutating func rescue(_ target: TGHubSyncTarget, _ media: [Media]) {
        if self.file(target) != nil, let resource = self.remoteResource(media), !self.isLocal(resource) {
            self.rescues.append(resource)
        }
    }

    /// The media of a hidden target.
    private func goneMedia(_ target: TGHubSyncTarget, _ gone: TGHubSyncGone) -> [Media] {
        if gone.isFile, let data = self.rows.get(TGHubSyncRow.key(TGHubSyncRow.stashedMedia, target)) {
            return tghubSyncUnstashMedia(data)
        }
        if case let .copy(key) = target, let data = self.rows.get(TGHubSyncRow.key(TGHubSyncRow.stash, key)), let id = tghubSyncMessageId(key, accountPeerId: self.accountPeerId) {
            return tghubSyncUnstash(data, copyId: tghubCopyId(id)).media
        }
        return self.media(target)
    }

    private func goneTargets(_ keys: Set<Data>? = nil) -> [(target: TGHubSyncTarget, gone: TGHubSyncGone)] {
        return self.rows.rows(prefix: TGHubSyncRow.gone).compactMap { row -> (target: TGHubSyncTarget, gone: TGHubSyncGone)? in
            let key = Data(row.key.dropFirst(TGHubSyncRow.gone.count))
            if let keys, !keys.contains(key) {
                return nil
            }
            guard let target = try? TGHubSyncTarget.tghubSyncDecoded(key), let gone = try? JSONDecoder().decode(TGHubSyncGone.self, from: row.value) else {
                return nil
            }
            return (target: target, gone: gone)
        }
    }

    /// Whether there is anything here to bring back.
    private func isHeld(_ target: TGHubSyncTarget, _ gone: TGHubSyncGone) -> Bool {
        if self.rows.get(TGHubSyncRow.key(TGHubSyncRow.waitingAside, target)) != nil || self.rows.get(TGHubSyncRow.key(TGHubSyncRow.waiting, target)) != nil {
            return true
        }
        guard let id = tghubSyncMessageId(target.message, accountPeerId: self.accountPeerId) else {
            return false
        }
        switch target {
        case let .copy(key):
            if gone.isMessage {
                return self.rows.get(TGHubSyncRow.key(TGHubSyncRow.stash, key)) != nil
            }
            return self.transaction.getMessage(tghubCopyId(id)) != nil
        case let .version(key):
            return self.versions(id).contains(where: { self.key(of: $0, id: id) == key })
        }
    }

    /// Files of hidden messages that are not here yet.
    func missingRescues() -> [LocalFileMediaResource] {
        return self.goneTargets().compactMap { item -> LocalFileMediaResource? in
            guard self.file(item.target) != nil, let resource = self.remoteResource(self.goneMedia(item.target, item.gone)), !self.isLocal(resource) else {
                return nil
            }
            return resource
        }
    }

    /// How much is hidden that `bringBack` would show, and the devices it came from.
    var goneSummary: TGHubSyncGoneSummary {
        var result = TGHubSyncGoneSummary()
        for item in self.goneTargets() {
            result.count += 1
            for device in item.gone.devices where !result.devices.contains(device) {
                result.devices.append(device)
            }
        }
        return result
    }

    /// What is hidden, for the user to look at, the newest first.
    func goneItems() -> [TGHubSyncHiddenItem] {
        var result: [TGHubSyncHiddenItem] = []
        for item in self.goneTargets() {
            let id = tghubSyncMessageId(item.target.message, accountPeerId: self.accountPeerId)
            var text: String?
            if let data = self.rows.get(TGHubSyncRow.key(TGHubSyncRow.waitingAside, item.target)) ?? self.rows.get(TGHubSyncRow.key(TGHubSyncRow.waiting, item.target)), let merged = try? TGHubSyncMerged.tghubSyncDecoded(data) {
                switch merged.body {
                case let .copy(copy):
                    text = tghubSyncShownText(copy.content)
                case let .version(version):
                    text = version.text.text
                default:
                    break
                }
            } else if let id {
                switch item.target {
                case let .copy(key):
                    if let data = self.rows.get(TGHubSyncRow.key(TGHubSyncRow.stash, key)) {
                        text = tghubSyncUnstash(data, copyId: tghubCopyId(id)).tghubWords
                    } else {
                        text = self.transaction.getMessage(tghubCopyId(id))?.tghubWords
                    }
                case let .version(key):
                    text = self.versions(id).first(where: { self.key(of: $0, id: id) == key })?.words
                }
            }
            result.append(TGHubSyncHiddenItem(
                id: item.target.tghubSyncEncoded(),
                peer: id.flatMap { self.transaction.getPeer($0.peerId) }.map { EnginePeer($0) },
                date: tghubSyncLocalTimestamp(item.target.message.date),
                text: text ?? "",
                hasMedia: item.gone.isFile || tghubSyncMedia(self.goneMedia(item.target, item.gone), spoiler: false) != nil,
                devices: item.gone.devices
            ))
        }
        return result.sorted(by: { $0.date > $1.date })
    }

    /// The user does not want it. `keys`: the `id` of the chosen ones; nil: all.
    func deleteGone(_ keys: Set<Data>?) {
        for (target, gone) in self.goneTargets(keys) {
            if !gone.isMessage {
                // The message stays, without its file.
                self.deleteFiles(self.goneMedia(target, gone))
                for prefix in [TGHubSyncRow.gone, TGHubSyncRow.stashedMedia, TGHubSyncRow.file] {
                    self.rows.remove(TGHubSyncRow.key(prefix, target))
                }
                continue
            }
            self.rows.remove(TGHubSyncRow.key(TGHubSyncRow.gone, target))
            switch target {
            case let .copy(key):
                let stash = TGHubSyncRow.key(TGHubSyncRow.stash, key)
                if let data = self.rows.get(stash), let id = tghubSyncMessageId(key, accountPeerId: self.accountPeerId) {
                    self.deleteFiles(tghubSyncUnstash(data, copyId: tghubCopyId(id)).tghubFiles)
                    self.rows.remove(stash)
                    self.history.pruneKeptPeers([id.peerId], transaction: self.transaction)
                }
                self.forgetTarget(target)
            case let .version(key):
                self.eraseVersion(key)
            }
        }
    }

    /// The user wants to see it again. From now on it counts as saved by this device, which passes it to the others.
    /// `keys`: the `id` of the chosen ones; nil: all.
    mutating func bringBack(_ keys: Set<Data>?) {
        let isConnected = tghubSyncActiveAccount(self.transaction) != nil
        for (target, gone) in self.goneTargets(keys) {
            self.rows.remove(TGHubSyncRow.key(TGHubSyncRow.gone, target))
            let aside = TGHubSyncRow.key(TGHubSyncRow.waitingAside, target)
            let waiting = TGHubSyncRow.key(TGHubSyncRow.waiting, target)
            if let value = self.rows.get(aside) ?? self.rows.get(waiting) {
                // Its chat is still not known here.
                self.rows.remove(aside)
                self.rows.set(waiting, value)
                if gone.isFile {
                    self.rows.remove(TGHubSyncRow.key(TGHubSyncRow.stashedMedia, target))
                }
                if isConnected {
                    if gone.isMessage, let merged = try? TGHubSyncMerged.tghubSyncDecoded(value) {
                        tghubSyncEnqueue([.command(.record(merged))], transaction: self.transaction)
                    }
                    self.passFileBack(target)
                }
                continue
            }
            guard let id = tghubSyncMessageId(target.message, accountPeerId: self.accountPeerId) else {
                continue
            }
            if gone.isMessage {
                switch target {
                case let .copy(key):
                    self.unstash(key)
                    self.history.updateFacts(copyId: tghubCopyId(id), transaction: self.transaction, { $0.savedHere(keptByMe: false) })
                case let .version(key):
                    self.updateVersions(id, { version in
                        if self.key(of: version, id: id) != key {
                            return version
                        }
                        return version.savedHere().with(hiding: version.hiding & ~TGHubSyncHiding.version)
                    })
                    self.removeVersionsHiddenHere(id)
                }
            }
            if gone.isFile {
                self.showStashedMedia(target)
            }
            if self.file(target) == nil {
                // What was never loaded cannot be any more.
                self.forgetFile(target)
            }
            if isConnected {
                if gone.isMessage {
                    self.passAgain(id)
                }
                self.passFileBack(target)
            }
        }
    }

    /// The file of something the user has brought back: from here, or else as the record that had come with it, for as
    /// long as the server keeps it.
    private func passFileBack(_ target: TGHubSyncTarget) {
        if self.localResource(target) != nil {
            tghubSyncEnqueue([.upload(target, again: true)], transaction: self.transaction)
        } else if let file = self.file(target) {
            tghubSyncEnqueue([.command(.record(TGHubSyncMerged(.file(file))))], transaction: self.transaction)
        }
    }

    // MARK: Seen marks

    static func seenRow(_ prefix: Data = TGHubSyncRow.seen, peer: TGHubSyncPeer, root: UInt32?) -> Data {
        return TGHubSyncRow.key(TGHubSyncRow.key(prefix, peer), number: Int64(root ?? 0))
    }

    /// Up to where another device has seen the kept copies of this chat or topic.
    func seenCopies(_ key: TGHubReadMarkKey) -> Int32? {
        guard let peer = tghubSyncPeer(key.peerId) else {
            return nil
        }
        let row = TGHubSyncApplier.seenRow(TGHubSyncRow.seenCopies, peer: peer, root: key.threadId.flatMap { UInt32(exactly: $0) })
        return self.rows.get(row).flatMap({ try? TGHubSyncSeen.tghubSyncDecoded($0) }).flatMap { Int32(exactly: $0.last.id) }
    }

    private func readMarkKey(peer: TGHubSyncPeer, root: UInt32?) -> TGHubReadMarkKey? {
        guard let peerId = tghubSyncPeerId(peer), tghubSyncShares(peerId, accountPeerId: self.accountPeerId) else {
            return nil
        }
        return TGHubReadMarkKey(peerId: peerId, threadId: root.flatMap { Int64($0) })
    }

    /// Writes the marks that have come, all at once: after the last event of an answer. Where there is no room for all, those
    /// of this device that nobody else knows yet stay: they would be lost. The others are on the server and on the other
    /// devices, whoever set them; of these the ones of the oldest messages go.
    mutating func writeReadMarks() {
        if self.receivedMarks.isEmpty {
            return
        }
        let received = self.receivedMarks.sorted(by: { $0.value.date < $1.value.date })
        self.receivedMarks = [:]
        self.loadedMarks = nil
        var marks = tghubStoredReadMarks(transaction: self.transaction)
        let previous = marks
        /// Marks of topics that came as one mark for all of them, by the date of that one.
        var raisedDates: [TGHubReadMarkKey: UInt32] = [:]
        for (key, value) in received {
            guard let id = value.id else {
                continue
            }
            var raised: [(key: TGHubReadMarkKey, id: Int32)] = []
            if key.threadId == nil, key.peerId.namespace == Namespaces.Peer.CloudChannel, let peer = self.transaction.getPeer(key.peerId), tghubReadsByTopic(transaction: self.transaction, peer: peer) {
                // Seen there with all topics in one list: a channel's direct messages.
                raised = tghubTopicMarksOfAll(transaction: self.transaction, marks: marks, peerId: key.peerId, seen: id, limit: 100)
            }
            for (key, id) in raised {
                if marks.marks[key] == nil {
                    raisedDates[key] = value.date
                }
                marks.set(key, id: id)
            }
            marks.set(key, id: id)
        }
        let gone = Set(received.filter({ $0.value.id == nil }).map { $0.key })
        if !gone.isEmpty {
            marks.remove(where: { key, _ in gone.contains(key) })
        }
        if marks.keys.count > TGHubReadMarks.maxCount {
            tghubRemoveReachedMarks(transaction: self.transaction, &marks)
            var known: [(key: TGHubReadMarkKey, date: UInt32)] = []
            for key in marks.keys {
                if let date = raisedDates[key] ?? self.commonMarkDate(key, id: marks.marks[key]) {
                    known.append((key: key, date: date))
                }
            }
            let dropped = marks.limit(to: TGHubReadMarks.maxCount, dropping: known.sorted(by: { $0.date < $1.date }).map { $0.key })
            if !dropped.isEmpty {
                Logger.shared.log("TGHubSync", "No room for \(dropped.count) read marks that other devices have too")
            }
        }
        if marks != previous {
            self.transaction.setPreferencesEntry(key: TGHubReadMarksKeys.account, value: PreferencesEntry(marks))
        }
    }

    /// The date of the message of a mark the other devices have as well. Nil for one that is only here, or still waits to be
    /// passed on.
    private mutating func commonMarkDate(_ key: TGHubReadMarkKey, id: Int32?) -> UInt32? {
        guard let id, let peer = tghubSyncPeer(key.peerId) else {
            return nil
        }
        var root: UInt32?
        if let threadId = key.threadId {
            guard let value = UInt32(exactly: threadId) else {
                return nil
            }
            root = value
        }
        guard let data = self.rows.get(TGHubSyncApplier.seenRow(peer: peer, root: root)), let last = (try? TGHubSyncSeen.tghubSyncDecoded(data))?.last, Int32(exactly: last.id) == id, self.waitingMark(key) == nil else {
            return nil
        }
        return last.date
    }

    /// The last mark this device and the others have had in common. One that is still in the outbox is there already.
    private func toldMark(peer: TGHubSyncPeer, root: UInt32?) -> Int32? {
        return self.rows.get(TGHubSyncApplier.seenRow(peer: peer, root: root)).flatMap({ try? TGHubSyncSeen.tghubSyncDecoded($0) }).flatMap { Int32(exactly: $0.last.id) }
    }

    /// `tghubSyncMark` for a chat or topic.
    private mutating func mark(_ key: TGHubReadMarkKey, peer: TGHubSyncPeer, root: UInt32?, received: Int32) -> Int32? {
        let own: Int32?
        if let received = self.receivedMarks[key] {
            own = received.id
        } else {
            own = self.storedMarks.marks[key]
        }
        // Only one that would go down needs what waits.
        let waiting = (own ?? 0) > received ? self.waitingMark(key) : nil
        return tghubSyncMark(own: own, told: self.toldMark(peer: peer, root: root), received: received, waiting: waiting)
    }

    /// The marks of this device before those that have come are written.
    private var storedMarks: TGHubReadMarks {
        mutating get {
            if let marks = self.loadedMarks {
                return marks
            }
            let marks = tghubStoredReadMarks(transaction: self.transaction)
            self.loadedMarks = marks
            return marks
        }
    }

    private mutating func waitingMark(_ key: TGHubReadMarkKey) -> Int32? {
        if let marks = self.waitingMarks {
            return marks[key]
        }
        let items = self.rows.rows(prefix: TGHubSyncRow.outbox).compactMap { try? JSONDecoder().decode(TGHubSyncOutboxItem.self, from: $0.value) }
        var marks: [TGHubReadMarkKey: Int32] = [:]
        for seen in tghubSyncWaitingMarks(items) {
            if let key = self.readMarkKey(peer: seen.peer, root: seen.root), let id = Int32(exactly: seen.last.id) {
                marks[key] = max(marks[key] ?? 0, id)
            }
        }
        self.waitingMarks = marks
        return marks[key]
    }

    /// Only what this device shows. The live messages only where Ghost Mode holds the reads back here as well; the kept
    /// copies always, as Telegram knows nothing of them.
    private mutating func applySeen(_ seen: TGHubSyncSeen) {
        guard let key = self.readMarkKey(peer: seen.peer, root: seen.root), let id = Int32(exactly: seen.last.id), id > 0 else {
            return
        }
        if let peer = self.transaction.getPeer(key.peerId), peer.isForum != (key.threadId != nil) {
            return
        }
        if (self.seenCopies(key) ?? 0) < id {
            self.rows.set(TGHubSyncApplier.seenRow(TGHubSyncRow.seenCopies, peer: seen.peer, root: seen.root), seen.tghubSyncEncoded())
            tghubForgetUnseenCopies(transaction: self.transaction, key: key, upTo: id)
        }
        let dontReadMessages = self.transaction.getPreferencesEntry(key: TGHubGhostModeKeys.account)?.get(TGHubGhostModeSettings.self)?.dontReadMessages ?? false
        if !self.exceptions.holdsReads(peerId: key.peerId, dontReadMessages: dontReadMessages) {
            return
        }
        let mark = self.mark(key, peer: seen.peer, root: seen.root, received: id) ?? id
        self.rows.set(TGHubSyncApplier.seenRow(peer: seen.peer, root: seen.root), seen.tghubSyncEncoded())
        self.receivedMarks[key] = (id: mark, date: seen.last.date)
    }

    /// What was seen in "All" of a bot with topics gets the marks of these topics, which the other devices understand. The mark
    /// of "All" is one of this device; the others may have it only from before the bot had topics.
    private func markTopicsOfAll() {
        guard let held = tghubCurrentHeldReadMarks(transaction: self.transaction) else {
            return
        }
        // All these marks have to find room together, or each would take the place of another at every turn.
        var left = TGHubReadMarks.maxCount / 2
        var found: [(key: TGHubReadMarkKey, id: Int32)] = []
        for peerId in held.chatPeerIds where left > 0 && peerId.namespace == Namespaces.Peer.CloudUser && tghubSyncShares(peerId, accountPeerId: self.accountPeerId) {
            guard let peer = self.transaction.getPeer(peerId), tghubIsBotWithTopics(peer), let syncPeer = tghubSyncPeer(peerId), let seen = held.mark(peerId: peerId, threadId: nil), self.toldMark(peer: syncPeer, root: nil) != seen else {
                continue
            }
            let marks = tghubTopicMarksOfAll(transaction: self.transaction, marks: held, peerId: peerId, seen: seen, limit: left)
            found.append(contentsOf: marks)
            left -= marks.filter({ held.marks[$0.key] == nil }).count + held.keys.filter({ $0.peerId == peerId && $0.threadId != nil }).count
        }
        if found.isEmpty {
            return
        }
        tghubRecordReadMarks(transaction: self.transaction, found)
    }

    /// The marks set here since the last time, for the other devices: all where Ghost Mode holds the reads back, elsewhere
    /// those of kept copies, which Telegram does not pass on.
    func newSeenMarks() -> [TGHubSyncOutboxItem] {
        self.markTopicsOfAll()
        let marks = tghubStoredReadMarks(transaction: self.transaction)
        let held = tghubCurrentHeldReadMarks(transaction: self.transaction)
        var result: [TGHubSyncOutboxItem] = []
        for key in marks.keys {
            guard let id = marks.marks[key], id > 0, tghubSyncShares(key.peerId, accountPeerId: self.accountPeerId), let peer = tghubSyncPeer(key.peerId) else {
                continue
            }
            let isForum = self.transaction.getPeer(key.peerId)?.isForum ?? false
            if isForum != (key.threadId != nil) {
                continue
            }
            var root: UInt32?
            if let threadId = key.threadId {
                guard let value = UInt32(exactly: threadId), value > 0 else {
                    continue
                }
                root = value
            }
            let row = TGHubSyncApplier.seenRow(peer: peer, root: root)
            let last = self.rows.get(row).flatMap({ try? TGHubSyncSeen.tghubSyncDecoded($0) })
            if let last, last.last.id == UInt32(id) {
                continue
            }
            let messageId = MessageId(peerId: key.peerId, namespace: Namespaces.Message.Cloud, id: id)
            var live = self.transaction.getMessage(messageId)
            var marked = live ?? self.transaction.getMessage(tghubCopyId(messageId))
            if marked == nil && held?.marks[key] != nil {
                // The date is part of the mark, and without the message or its copy here it is not known: the newest one here
                // before it goes instead ("Read only for me" marks up to the newest message Telegram has told of). The mark
                // itself follows if its message comes.
                live = tghubLastStoredMessage(transaction: self.transaction, peerId: key.peerId, threadId: key.threadId, upTo: id)
                marked = live
            }
            if live != nil && held?.marks[key] == nil {
                continue
            }
            guard let message = marked, message.timestamp > 0, let messageNumber = UInt32(exactly: message.id.id) else {
                continue
            }
            if messageNumber < UInt32(id), let last, last.last.id >= messageNumber {
                continue
            }
            let seen = TGHubSyncSeen(peer: peer, root: root, last: TGHubSyncMessageId(date: UInt32(message.timestamp), id: messageNumber))
            self.rows.set(row, seen.tghubSyncEncoded())
            result.append(.command(.record(TGHubSyncMerged(.seen(seen)))))
        }
        return result
    }

    // MARK: Settings

    /// Whether another device has turned something of Ghost Mode off that is still on here.
    var ghostOffWaits: Bool {
        return !self.rows.rows(prefix: TGHubSyncRow.ghostOff, limit: 1).isEmpty
    }

    /// The engine tells a setting whenever it is set, and all of them now and then: it is not always news.
    private mutating func applySetting(_ setting: TGHubSyncSetting) {
        guard case let .number(value) = setting.value else {
            return
        }
        // The user may have changed it here since: then that is still to be passed, and counts.
        let isWaiting = self.waitingSettings.contains(setting.key)
        let commonRow = TGHubSyncRow.key(TGHubSyncRow.common, setting.key)
        let common = self.rows.get(commonRow).flatMap(TGHubSyncRow.number).flatMap { UInt32(exactly: $0) }
        switch setting.key {
        case let .saving(item):
            if isWaiting {
                return
            }
            let current = self.transaction.getPreferencesEntry(key: TGHubMessageHistoryKeys.account)?.get(TGHubMessageHistorySettings.self) ?? .default
            var settings = current
            settings.tghubSyncApply(item, value)
            if settings != current {
                self.transaction.setPreferencesEntry(key: TGHubMessageHistoryKeys.account, value: PreferencesEntry(settings))
            }
        case let .ghost(item):
            self.rows.set(commonRow, TGHubSyncRow.key(Data([0]), number: Int64(value)))
            if isWaiting || self.isOwnSetting {
                return
            }
            var settings = self.transaction.getPreferencesEntry(key: TGHubGhostModeKeys.account)?.get(TGHubGhostModeSettings.self) ?? .default
            switch tghubSyncGhostChange(item, value, common: common, settings: settings, isRepeating: self.isRepeating, isCatchingUp: self.isCatchingUp) {
            case .ignore:
                break
            case .forget:
                self.rows.remove(tghubSyncGhostOffRow(item))
            case .wait:
                self.rows.set(tghubSyncGhostOffRow(item), Data([1]))
            case .apply:
                self.rows.remove(tghubSyncGhostOffRow(item))
                settings.tghubSyncApply(item, value)
                self.transaction.setPreferencesEntry(key: TGHubGhostModeKeys.account, value: PreferencesEntry(settings))
                self.ghostChanged = true
            }
        case let .exception(peer, item):
            if item != .save {
                self.rows.set(commonRow, TGHubSyncRow.key(Data([0]), number: Int64(value)))
            }
            guard !isWaiting, let peerId = tghubSyncPeerId(peer), tghubSyncShares(peerId, accountPeerId: self.accountPeerId), let mode = Int32(exactly: value).flatMap(TGHubExceptionMode.init(rawValue:)) else {
                return
            }
            var exceptions = tghubChatExceptions(self.transaction.getPreferencesEntry(key: TGHubChatExceptionsKeys.account))
            let current = exceptions.exception(peerId)
            var exception = current
            // The other two only ever become more private.
            switch item {
            case .save:
                exception.save = mode
            case .read:
                if !self.isOwnSetting && mode.tghubSyncPrivacy > exception.read.tghubSyncPrivacy {
                    exception.read = mode
                }
            case .typing:
                if !self.isOwnSetting && mode.tghubSyncPrivacy > exception.typing.tghubSyncPrivacy {
                    exception.typing = mode
                }
            }
            if exception == current {
                return
            }
            exceptions.set(peerId, exception)
            self.transaction.setPreferencesEntry(key: TGHubChatExceptionsKeys.account, value: PreferencesEntry(exceptions))
            if item != .save {
                self.ghostChanged = true
            }
        case .server:
            break
        }
    }

    /// The settings in the outbox but for these rows of it.
    func settingsInOutbox(except keys: [Data]) -> Set<TGHubSyncSettingKey> {
        let known = Set(keys)
        var result = Set<TGHubSyncSettingKey>()
        for row in self.rows.rows(prefix: TGHubSyncRow.outbox) where !known.contains(row.key) {
            if let item = try? JSONDecoder().decode(TGHubSyncOutboxItem.self, from: row.value), case .command = item.kind, let key = item.data.flatMap({ TGHubSyncCommand.settingKey($0) }) {
                result.insert(key)
            }
        }
        return result
    }

    // MARK: - For the host

    /// Everything saved here before this device was connected.
    func enqueueAll() {
        var items: [TGHubSyncOutboxItem] = []
        for peerId in self.history.keptPeerIds(self.transaction) where tghubSyncShares(peerId, accountPeerId: self.accountPeerId) {
            let copies = self.history.keptCopies(peerId: peerId, transaction: self.transaction)
            items.append(contentsOf: tghubSyncCopyItems(copies.filter { !($0.tghubDeleted?.isForeign ?? true) }.map(\.id)))
            for copy in copies {
                self.noteOwnFile(of: copy)
            }
            for (id, versions) in self.history.keptVersions(peerId: peerId, transaction: self.transaction) where id.namespace == Namespaces.Message.Cloud {
                if versions.contains(where: { !$0.isForeign }) {
                    items.append(tghubSyncVersionItem(id))
                }
                for version in versions where tghubSyncOwnResource(version.media) != nil {
                    if let key = self.key(of: version, id: id) {
                        self.noteOwnFile(.version(key))
                    }
                }
            }
        }
        tghubSyncEnqueue(items, transaction: self.transaction)
    }

    /// The commands for something waiting in the outbox. The files that go with it are put into the outbox.
    func commands(for item: TGHubSyncOutboxItem) -> [Data] {
        let peerId = PeerId(item.peerId)
        var result: [Data] = []
        var uploads: [TGHubSyncOutboxItem] = []
        switch item.kind {
        case .command:
            if let data = item.data {
                result.append(data)
            }
        case .copies:
            let isForum = self.transaction.getPeer(peerId)?.isForum ?? false
            for id in item.ids {
                guard let message = self.transaction.getMessage(MessageId(peerId: peerId, namespace: Namespaces.Message.TGHubDeleted, id: id)), let facts = message.tghubDeleted, !facts.isForeign, let record = tghubSyncCopyRecord(message, accountPeerId: self.accountPeerId, isForum: isForum, now: self.now) else {
                    continue
                }
                result.append(TGHubSyncCommand.record(TGHubSyncMerged(.copy(record))).encoded())
                uploads.append(contentsOf: self.upload(.copy(record.key), media: message.media))
            }
        case .versions:
            for number in item.ids {
                let id = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: number)
                // A record of a version has no place for the words of a rich message: its name is made of the text, which
                // has to be the same on all devices.
                for version in self.versions(id) where !version.isForeign && version.richText == nil {
                    guard let key = self.key(of: version, id: id) else {
                        continue
                    }
                    let record = tghubSyncVersionRecord(version, message: key.message, now: self.now)
                    result.append(TGHubSyncCommand.record(TGHubSyncMerged(.version(record))).encoded())
                    uploads.append(contentsOf: self.upload(.version(key), media: version.media))
                }
            }
        case .upload:
            break
        }
        tghubSyncEnqueue(uploads, transaction: self.transaction)
        return result
    }

    private func upload(_ target: TGHubSyncTarget, media: [Media]) -> [TGHubSyncOutboxItem] {
        guard let info = tghubSyncMedia(media, spoiler: false), TGHubSyncFiles.uploadLimit(info.kind) > 0, let resource = tghubSyncOwnResource(media), let path = self.history.postbox.mediaBox.completedResourceStoragePath(id: resource.id) else {
            return []
        }
        if let server = self.file(target) {
            // Compared once more when it is its turn (`replacesFile`).
            guard let size = MediaBoxContent.contentSize(path: path), tghubSyncPasses(own: UInt64(clamping: size), server: server.size, isNew: self.isOwnFileNew(target)) else {
                return []
            }
        }
        return [.upload(target, again: false)]
    }

    /// What to upload for a target: where its file lies and how large it may be.
    func uploadSource(_ target: TGHubSyncTarget) -> (path: String, limit: Int64)? {
        let media = self.media(target)
        guard let info = tghubSyncMedia(media, spoiler: false), let resource = self.localResource(target), let path = self.history.postbox.mediaBox.completedResourceStoragePath(id: resource.id) else {
            return nil
        }
        return (path, TGHubSyncFiles.uploadLimit(info.kind))
    }

    /// Photos and voice messages on the server that are not here yet, those of the latest messages first.
    func missingDownloads() -> [LocalFileMediaResource] {
        var result: [(date: UInt32, resource: LocalFileMediaResource)] = []
        for row in self.rows.rows(prefix: TGHubSyncRow.resource) {
            guard let target = try? TGHubSyncTarget.tghubSyncDecoded(row.value), let id = tghubSyncMessageId(target.message, accountPeerId: self.accountPeerId), let chat = self.chat(id.peerId) else {
                continue
            }
            guard !self.isClearedHere(target), let info = tghubSyncMedia(self.media(target), spoiler: false), chat.settings.downloadsSynced(info.kind, in: chat.mediaKind), let resource = self.awaitedResource(target), resource.fileId == TGHubSyncRow.number(row.key) else {
                continue
            }
            result.append((date: target.message.date, resource: resource))
        }
        return result.sorted(by: { $0.date > $1.date }).map(\.resource)
    }

    /// What the user has asked for and has not got yet.
    func wantedFiles() -> [LocalFileMediaResource] {
        return self.rows.rows(prefix: TGHubSyncRow.wanted).compactMap { row -> LocalFileMediaResource? in
            guard let target = try? TGHubSyncTarget.tghubSyncDecoded(Data(row.key.dropFirst(TGHubSyncRow.wanted.count))), let resource = self.awaitedResource(target) else {
                // It is here, or was erased meanwhile.
                self.rows.remove(row.key)
                return nil
            }
            return resource
        }
    }

    /// What this device has not passed on yet: records the engine has not been told of, and files. `countsQueue`: also the
    /// records it has, which it tells the number of while it is open.
    func waitingToUpload(countsQueue: Bool) -> (records: Int, uploads: Int) {
        var records = countsQueue ? self.rows.rows(prefix: TGHubSyncRow.engineQueue).count : 0
        var files = Set<TGHubSyncTarget>()
        // What the engine has and cannot be read here still waits.
        var others = 0
        let decoder = JSONDecoder()
        for row in self.rows.rows(prefix: TGHubSyncRow.outbox) {
            guard let item = try? decoder.decode(TGHubSyncOutboxItem.self, from: row.value) else {
                continue
            }
            switch item.kind {
            case .command:
                records += 1
            case .copies, .versions:
                records += item.ids.count
            case .upload:
                if let target = item.data.flatMap({ try? TGHubSyncTarget.tghubSyncDecoded($0) }) {
                    files.insert(target)
                }
            }
        }
        for row in self.rows.rows(prefix: TGHubSyncRow.engineUploads) {
            if let target = tghubSyncUploadTarget(row.value) {
                files.insert(target)
            } else {
                others += 1
            }
        }
        // Files that are to take the place of smaller ones wait here for Wi-Fi.
        for row in self.rows.rows(prefix: TGHubSyncRow.own) {
            if let target = try? TGHubSyncTarget.tghubSyncDecoded(Data(row.key.dropFirst(TGHubSyncRow.own.count))), self.file(target) != nil {
                files.insert(target)
            }
        }
        return (records: records, uploads: files.count + others)
    }

    /// The files that are to come: those the user wants, those of hidden messages, and what comes by itself if it does.
    func waitingToDownload(byThemselves: Bool) -> Set<Int64> {
        return Set(((byThemselves ? self.missingDownloads() : []) + self.missingRescues() + self.wantedFiles()).map(\.fileId))
    }

    private func remoteResource(_ media: [Media]) -> LocalFileMediaResource? {
        guard let item = media.first(where: { $0.id?.namespace == Namespaces.Media.TGHubSync }) else {
            return nil
        }
        return tghubLocalResources(item).first
    }

    /// What is shown of the server's file, whether it is here or not.
    func remoteResource(_ target: TGHubSyncTarget) -> LocalFileMediaResource? {
        return self.remoteResource(self.media(target))
    }

    /// The targets whose file on the server this is: messages with the same file share it.
    func targets(blob: Data) -> [TGHubSyncTarget] {
        return self.rows.rows(prefix: TGHubSyncRow.file).compactMap { row -> TGHubSyncTarget? in
            guard let file = try? TGHubSyncFile.tghubSyncDecoded(row.value), file.blob == blob else {
                return nil
            }
            return file.target
        }
    }

    /// How much of what there is here, for the daily report.
    func held() -> [TGHubSyncHeld] {
        var texts: UInt32 = 0
        var counts: [TGHubSyncMediaKind: (count: UInt32, bytes: UInt64)] = [:]
        for peerId in self.history.keptPeerIds(self.transaction) where tghubSyncShares(peerId, accountPeerId: self.accountPeerId) {
            for copy in self.history.keptCopies(peerId: peerId, transaction: self.transaction) {
                texts += 1
                if let info = tghubSyncMedia(copy.media, spoiler: false) {
                    let current = counts[info.kind] ?? (count: 0, bytes: 0)
                    counts[info.kind] = (count: current.count + 1, bytes: current.bytes &+ info.size)
                }
            }
        }
        var result = [TGHubSyncHeld(kind: nil, count: texts, bytes: 0)]
        for kind in TGHubSyncMediaKind.allCases {
            if let value = counts[kind] {
                result.append(TGHubSyncHeld(kind: kind, count: value.count, bytes: value.bytes))
            }
        }
        return result
    }

    /// What other devices have erased and is still here, without what is hidden for another reason: that waits for the
    /// user's own decision.
    private func erasedCopies() -> [(key: TGHubSyncMessageKey, row: (key: Data, value: Data))] {
        return self.rows.rows(prefix: TGHubSyncRow.stash).compactMap { row -> (key: TGHubSyncMessageKey, row: (key: Data, value: Data))? in
            guard let key = try? TGHubSyncMessageKey.tghubSyncDecoded(Data(row.key.dropFirst(TGHubSyncRow.stash.count))), !(self.gone(.copy(key))?.isMessage ?? false) else {
                return nil
            }
            return (key: key, row: row)
        }
    }

    private func erasedMedia() -> [(target: TGHubSyncTarget, row: (key: Data, value: Data))] {
        return self.rows.rows(prefix: TGHubSyncRow.stashedMedia).compactMap { row -> (target: TGHubSyncTarget, row: (key: Data, value: Data))? in
            guard let target = try? TGHubSyncTarget.tghubSyncDecoded(Data(row.key.dropFirst(TGHubSyncRow.stashedMedia.count))), !(self.gone(target)?.isFile ?? false) else {
                return nil
            }
            return (target: target, row: row)
        }
    }

    private func isGone(_ version: TGHubMessageVersion, id: MessageId) -> Bool {
        return self.key(of: version, id: id).flatMap { self.gone(.version($0)) }?.isMessage ?? false
    }

    /// The messages with versions that are hidden.
    private func idsWithHiddenVersions() -> [MessageId] {
        var result: [MessageId] = []
        for peerId in self.history.keptPeerIds(self.transaction) {
            for (id, versions) in self.history.keptVersions(peerId: peerId, transaction: self.transaction) where versions.contains(where: { $0.hiding != 0 }) {
                result.append(id)
            }
        }
        return result
    }

    /// How many records other devices have erased within the last days and could still be shown again.
    var erasedCount: Int {
        var others = Set<TGHubSyncTarget>()
        for id in self.idsWithHiddenVersions() {
            for version in self.versions(id) where version.hiding != 0 && !self.isGone(version, id: id) {
                if let key = self.key(of: version, id: id) {
                    others.insert(.version(key))
                }
            }
        }
        for item in self.erasedMedia() {
            others.insert(item.target)
        }
        for row in self.rows.rows(prefix: TGHubSyncRow.waitingAside) {
            if let target = self.waitingTarget(row.value), self.gone(target) == nil {
                others.insert(target)
            }
        }
        return tghubSyncErasedCount(copies: Set(self.erasedCopies().map { $0.key }), others: others)
    }

    /// Shows again what other devices have erased and the engine has not deleted for good yet.
    mutating func showErased() {
        for item in self.erasedCopies() {
            self.unstash(item.key)
        }
        for id in self.idsWithHiddenVersions() {
            // What is gone with a disconnected device is hidden for that reason alone from now on.
            self.updateVersions(id, { version in
                if version.hiding == 0 {
                    return version
                }
                return version.with(hiding: self.isGone(version, id: id) ? TGHubSyncHiding.version : 0)
            })
            self.removeVersionsHiddenHere(id)
        }
        for item in self.erasedMedia() {
            self.showStashedMedia(item.target)
        }
        self.setWaitingAside(back: true, where: { self.gone($0) == nil })
    }

    /// Deletes what other devices have erased, without waiting until it is certain.
    private func deleteErased() {
        for item in self.erasedCopies() {
            let id = MessageId(peerId: self.accountPeerId, namespace: Namespaces.Message.TGHubDeleted, id: 1)
            self.deleteFiles(tghubSyncUnstash(item.row.value, copyId: id).tghubFiles)
            self.rows.remove(item.row.key)
        }
        for item in self.erasedMedia() {
            self.deleteFiles(tghubSyncUnstashMedia(item.row.value))
            self.rows.remove(item.row.key)
        }
        for row in self.rows.rows(prefix: TGHubSyncRow.waitingAside) {
            if let target = self.waitingTarget(row.value), self.gone(target) == nil {
                self.rows.remove(row.key)
            }
        }
        let peerIds = self.history.keptPeerIds(self.transaction)
        for peerId in peerIds {
            self.history.removeResources(self.history.rewriteVersions(peerId: peerId, transaction: self.transaction, { id, version in
                return version.hiding == 0 || self.isGone(version, id: id) ? version : nil
            }))
        }
        self.history.pruneKeptPeers(Set(peerIds), transaction: self.transaction)
    }

    /// The connection of this device is over. What is saved stays; what is only on the server becomes a placeholder.
    /// `byUser`: the user has ended it, so that nothing is remembered for another connection.
    /// `deletingErased`: the user was told that what others have erased goes too; otherwise it is shown again.
    /// `keepingEngine`: the engine's rows stay until the user has decided what to do.
    mutating func disconnect(byUser: Bool, deletingErased: Bool, keepingEngine: Bool) {
        // Before the files: what is shown again may have been on the server only.
        if deletingErased {
            self.deleteErased()
        } else {
            self.showErased()
        }
        self.settleReplacements()
        for row in self.rows.rows(prefix: TGHubSyncRow.replacement) {
            if let target = try? TGHubSyncTarget.tghubSyncDecoded(Data(row.key.dropFirst(TGHubSyncRow.replacement.count))) {
                self.dropReplacement(target)
            }
        }
        for row in self.rows.rows(prefix: TGHubSyncRow.file) {
            if let file = try? TGHubSyncFile.tghubSyncDecoded(row.value) {
                self.forgetFile(file.target)
            }
        }
        if byUser {
            TGHubSyncRow.removeAll(self.rows)
        } else {
            TGHubSyncRow.removeConnection(self.rows, keepingEngine: keepingEngine)
        }
        for (target, gone) in self.goneTargets() where !self.isHeld(target, gone) {
            self.rows.remove(TGHubSyncRow.key(TGHubSyncRow.gone, target))
            self.rows.remove(TGHubSyncRow.key(TGHubSyncRow.stashedMedia, target))
        }
    }

    // MARK: - Cleared on this device, kept on the server

    /// The user has cleared the file here: it is loaded again on a tap, not by itself.
    private func isClearedHere(_ target: TGHubSyncTarget) -> Bool {
        return self.rows.get(TGHubSyncRow.key(TGHubSyncRow.cleared, target)) != nil
    }

    /// The size of the file of these media that is here, whether this device has saved it or loaded it.
    private func sizeHere(_ media: Media) -> Int64? {
        guard let resource = tghubSyncOwnResource([media]) ?? self.remoteResource([media]), let path = self.history.postbox.mediaBox.completedResourceStoragePath(id: resource.id) else {
            return nil
        }
        return MediaBoxContent.contentSize(path: path)
    }

    private func state(_ target: TGHubSyncTarget?, media: Media, size: Int64, queued: Set<Data>) -> TGHubSyncFileState {
        guard let target, let info = tghubSyncMedia([media], spoiler: false) else {
            return .never
        }
        // What is hidden with a disconnected device may be undone on the server as well.
        let server = self.gone(target) == nil ? self.file(target) : nil
        return tghubSyncFileState(own: size, server: server?.size, isRecorded: server.map { !queued.contains($0.blob) } ?? false, limit: TGHubSyncFiles.uploadLimit(info.kind))
    }

    /// The names of the files whose records the server has not taken yet.
    private func queuedBlobs() -> Set<Data> {
        return tghubSyncQueuedBlobs(self.rows.rows(prefix: TGHubSyncRow.engineQueue).map(\.value))
    }

    /// What is kept in these chats with a file of the chosen kinds that is here. Of a target only the medium Sync knows.
    private func forEachFileHere(peerIds: [PeerId], kinds: Set<TGHubSavedKind>, _ f: (TGHubKeptFilePlace, TGHubSyncTarget?, Media, Int64) -> Void) {
        let isChosen: (Media) -> Bool = { media in
            return tghubSavedKind(media).map { kinds.contains($0) } ?? false
        }
        for peerId in peerIds {
            for copy in self.history.keptCopies(peerId: peerId, transaction: self.transaction) {
                let place = TGHubKeptFilePlace.copy(copy.id)
                if let item = copy.media.first(where: isChosen), let size = self.sizeHere(item) {
                    f(place, tghubSyncMessageKey(id: copy.tghubOriginalId, timestamp: copy.timestamp, accountPeerId: self.accountPeerId).map { .copy($0) }, item, size)
                }
                // The files of a rich message are not shared.
                for item in copy.richText?.tghubRemoving(kinds)?.removed ?? [] {
                    if let size = self.sizeHere(item) {
                        f(place, nil, item, size)
                    }
                }
            }
            for (id, versions) in self.history.keptVersions(peerId: peerId, transaction: self.transaction) {
                for version in versions where version.hiding == 0 {
                    let place = TGHubKeptFilePlace.version(id, date: version.date, text: version.text)
                    if let item = version.media.first(where: isChosen), let size = self.sizeHere(item) {
                        f(place, self.key(of: version, id: id).map { .version($0) }, item, size)
                    }
                    for item in version.richText?.tghubRemoving(kinds)?.removed ?? [] {
                        if let size = self.sizeHere(item) {
                            f(place, nil, item, size)
                        }
                    }
                }
            }
        }
    }

    /// Shows the server's files in place of those that are here. The files themselves, which are returned, go once this is
    /// saved. With `isCounting` nothing changes.
    func clearHere(peerIds: [PeerId], kinds: Set<TGHubSavedKind>, isCounting: Bool) -> (result: TGHubClearedHere, resourceIds: [MediaResourceId]) {
        let queued = self.queuedBlobs()
        var result = TGHubClearedHere()
        var resourceIds: [MediaResourceId] = []
        self.forEachFileHere(peerIds: peerIds, kinds: kinds) { place, target, item, size in
            var state = self.state(target, media: item, size: size, queued: queued)
            if !isCounting, state == .onServer {
                let resources = target.flatMap { self.showServerFile($0, insteadOf: item) }
                if let resources {
                    resourceIds.append(contentsOf: resources)
                } else {
                    state = .notYet
                }
            }
            result.add(state, size: size, at: place)
        }
        return (result: result, resourceIds: resourceIds)
    }

    /// Returns the files that are not needed any more; nil if it could not be done.
    private func showServerFile(_ target: TGHubSyncTarget, insteadOf shown: Media) -> [MediaResourceId]? {
        guard let file = self.file(target), let info = tghubSyncMedia([shown], spoiler: false), let remote = self.remoteMedia(target, info: info, file: file) else {
            return nil
        }
        self.dropReplacement(target)
        self.rows.set(TGHubSyncRow.key(TGHubSyncRow.cleared, target), Data([1]))
        for prefix in [TGHubSyncRow.own, TGHubSyncRow.wanted] {
            self.rows.remove(TGHubSyncRow.key(prefix, target))
        }
        self.replaceMedia(target, self.media(target).map { item -> Media in
            return item.isEqual(to: shown) ? remote.media : item
        }, info: info.tghubSyncEncoded())
        let resources = tghubLocalResources(shown)
        for resource in resources {
            self.rows.remove(TGHubSyncRow.key(TGHubSyncRow.resource, number: resource.fileId))
        }
        return resources.map(\.id)
    }

    /// Deletes the files at these places for good, on this device only; not those the server has by now.
    func deleteLeft(_ places: Set<TGHubKeptFilePlace>, kinds: Set<TGHubSavedKind>) {
        let queued = self.queuedBlobs()
        var chosen = Set<TGHubKeptFilePlace>()
        self.forEachFileHere(peerIds: Array(Set(places.map(\.peerId))), kinds: kinds) { place, target, item, size in
            guard places.contains(place), self.state(target, media: item, size: size, queued: queued) != .onServer else {
                return
            }
            chosen.insert(place)
            if let target {
                if self.rows.get(TGHubSyncRow.key(TGHubSyncRow.hidden, target)) == nil {
                    // What another device passes on for it does not come back either.
                    self.rows.set(TGHubSyncRow.key(TGHubSyncRow.hidden, target), TGHubSyncHiddenTarget.media)
                }
                self.dropReplacement(target)
                for prefix in [TGHubSyncRow.own, TGHubSyncRow.wanted] {
                    self.rows.remove(TGHubSyncRow.key(prefix, target))
                }
            }
        }
        self.history.deleteMedia(at: chosen, kinds: kinds, transaction: self.transaction)
    }

    // MARK: - Erased by the user on this device

    /// Before kept copies are removed, with their versions.
    func willErase(_ copies: [Message], _ erasing: TGHubSyncErasing) {
        var ids: [TGHubSyncPeer: [TGHubSyncMessageId]] = [:]
        for copy in copies {
            guard copy.tghubDeleted != nil, let key = tghubSyncMessageKey(id: copy.tghubOriginalId, timestamp: copy.timestamp, accountPeerId: self.accountPeerId) else {
                continue
            }
            switch erasing {
            case .everywhere:
                ids[key.peer, default: []].append(TGHubSyncMessageId(date: key.date, id: key.id))
            case .thisDevice:
                self.rows.set(TGHubSyncRow.key(TGHubSyncRow.hidden, TGHubSyncTarget.copy(key)), TGHubSyncHiddenTarget.all)
                for version in self.versions(copy.tghubOriginalId) {
                    self.willErase(version, id: copy.tghubOriginalId, .thisDevice)
                }
            }
        }
        for (peer, ids) in ids {
            tghubSyncEnqueue(tghubSyncEraseItems(peer: peer, ids: ids, until: nil), transaction: self.transaction)
        }
    }

    /// Before one previous version is removed.
    func willErase(_ version: TGHubMessageVersion, id: MessageId, _ erasing: TGHubSyncErasing) {
        guard let key = self.key(of: version, id: id) else {
            return
        }
        switch erasing {
        case .everywhere:
            tghubSyncEnqueue(tghubSyncEraseVersionItems(peer: key.message.peer, keys: [key], until: nil), transaction: self.transaction)
        case .thisDevice:
            self.rows.set(TGHubSyncRow.key(TGHubSyncRow.hidden, TGHubSyncTarget.version(key)), TGHubSyncHiddenTarget.all)
        }
    }

    /// Before the chosen kinds of a whole chat are cleared. What other devices erased and may still come back is deleted
    /// when it does (`isHiddenHere`).
    func willClear(peerId: PeerId, kinds: Set<TGHubSavedKind>, includingVersions: Bool, _ erasing: TGHubSyncErasing) {
        guard tghubSyncShares(peerId, accountPeerId: self.accountPeerId), let peer = tghubSyncPeer(peerId) else {
            return
        }
        let until = tghubSyncTimestamp(self.now)
        let mediaKinds = kinds.flatMap(tghubSyncKinds)
        if case .thisDevice = erasing {
            var parts = mediaKinds.map(\.rawValue)
            if kinds.contains(.text) {
                parts.append(TGHubSyncHiddenPart.copies)
                if includingVersions {
                    parts.append(TGHubSyncHiddenPart.versions)
                }
            }
            for part in parts {
                self.rows.set(self.hiddenChatKey(peer, part), TGHubSyncRow.key(Data([0]), number: Int64(until)))
            }
            return
        }
        let copies = self.history.keptCopies(peerId: peerId, transaction: self.transaction)
        let versions = includingVersions ? self.history.keptVersions(peerId: peerId, transaction: self.transaction) : []
        var items: [TGHubSyncOutboxItem] = []
        if kinds.contains(.text) {
            let ids = copies.compactMap { copy -> TGHubSyncMessageId? in
                return tghubSyncMessageKey(id: copy.tghubOriginalId, timestamp: copy.timestamp, accountPeerId: self.accountPeerId).flatMap { TGHubSyncMessageId(date: $0.date, id: $0.id) }
            }
            items.append(contentsOf: tghubSyncEraseItems(peer: peer, ids: ids, until: until))
            if includingVersions {
                var keys: [TGHubSyncVersionKey] = []
                for (id, versions) in versions {
                    keys.append(contentsOf: versions.compactMap { self.key(of: $0, id: id) })
                }
                items.append(contentsOf: tghubSyncEraseVersionItems(peer: peer, keys: keys, until: until))
            }
        } else if !mediaKinds.isEmpty {
            let wanted = Set(mediaKinds)
            let sortedKinds = wanted.sorted(by: { $0.rawValue < $1.rawValue })
            let sortedIds = tghubSyncNamedForErasing(self.heldMedia(peerId: peerId, peer: peer, copies: copies), kinds: wanted)
            // Each piece says until when: what is saved of these messages later keeps its media.
            for start in stride(from: 0, to: sortedIds.count, by: TGHubSyncEraseMessages.maxCount) {
                let part = Array(sortedIds[start ..< min(start + TGHubSyncEraseMessages.maxCount, sortedIds.count)])
                items.append(.command(.record(TGHubSyncMerged(.eraseMedia(TGHubSyncEraseMedia(peer: peer, ids: part, kinds: [], until: until))))))
            }
            items.append(.command(.record(TGHubSyncMerged(.eraseMedia(TGHubSyncEraseMedia(peer: peer, ids: [], kinds: sortedKinds, until: until))))))
        }
        tghubSyncEnqueue(items, transaction: self.transaction)
    }

    /// All that is held of the media of a chat: the copies, all versions, what other devices have erased, and the records
    /// that wait for the chat.
    private func heldMedia(peerId: PeerId, peer: TGHubSyncPeer, copies: [Message]) -> [TGHubSyncHeldMedia] {
        var result: [TGHubSyncHeldMedia] = []
        for copy in copies {
            var name: TGHubSyncMessageId?
            if tghubSyncMedia(copy.media, spoiler: false) != nil, let key = tghubSyncMessageKey(id: copy.tghubOriginalId, timestamp: copy.timestamp, accountPeerId: self.accountPeerId) {
                name = TGHubSyncMessageId(date: key.date, id: key.id)
            }
            result.append(TGHubSyncHeldMedia(id: copy.tghubOriginalId, name: name, kinds: tghubSyncHeldKinds(copy.media, info: copy.tghubDeleted?.mediaInfo)))
        }
        for (id, versions) in self.history.keptVersions(peerId: peerId, transaction: self.transaction) {
            for version in versions {
                var name: TGHubSyncMessageId?
                if tghubSyncMedia(version.media, spoiler: false) != nil, let key = self.key(of: version, id: id) {
                    name = TGHubSyncMessageId(date: key.message.date, id: key.message.id)
                }
                result.append(TGHubSyncHeldMedia(id: id, name: name, kinds: tghubSyncHeldKinds(version.media, info: version.mediaInfo)))
            }
        }
        for row in self.rows.rows(prefix: TGHubSyncRow.stash) {
            guard let key = try? TGHubSyncMessageKey.tghubSyncDecoded(Data(row.key.dropFirst(TGHubSyncRow.stash.count))), key.peer == peer, let id = tghubSyncMessageId(key, accountPeerId: self.accountPeerId) else {
                continue
            }
            let hidden = tghubSyncUnstash(row.value, copyId: tghubCopyId(id))
            let facts = hidden.attributes.compactMap { $0 as? TGHubDeletedMessageAttribute }.first
            result.append(TGHubSyncHeldMedia(id: id, name: nil, kinds: tghubSyncHeldKinds(hidden.media, info: facts?.mediaInfo)))
        }
        for row in self.rows.rows(prefix: TGHubSyncRow.waiting) + self.rows.rows(prefix: TGHubSyncRow.waitingAside) {
            guard let merged = try? TGHubSyncMerged.tghubSyncDecoded(row.value) else {
                continue
            }
            let key: TGHubSyncMessageKey
            let media: TGHubSyncMedia?
            switch merged.body {
            case let .copy(copy):
                key = copy.key
                media = copy.content.media
            case let .version(version):
                key = version.message
                media = version.media
            default:
                continue
            }
            if key.peer == peer, let media, let id = tghubSyncMessageId(key, accountPeerId: self.accountPeerId) {
                result.append(TGHubSyncHeldMedia(id: id, name: nil, kinds: [media.kind]))
            }
        }
        return result
    }
}

/// What "Delete" on something saved reaches while Sync is on.
public enum TGHubSyncErasing {
    case everywhere
    case thisDevice
}

extension TGHubMessageHistoryContext {
    /// Nil unless this device is connected: then nothing has to be told or remembered.
    func syncApplier(transaction: Transaction) -> TGHubSyncApplier? {
        guard tghubSyncActiveAccount(transaction) != nil, let rows = transaction.tghubSyncRows else {
            return nil
        }
        return TGHubSyncApplier(history: self, transaction: transaction, rows: rows, downloadsMedia: false, isRepeating: false)
    }
}
