import Foundation
import Postbox
import SwiftSignalKit

// TGHub: the history of deleted and edited messages. Behaviour and tests: docs/spec/message-history.md in the TGHub
// repository.
//
// Postbox hands every removed or overwritten stored message to this context inside the transaction that removes it
// (Postbox/Sources/TGHubMessageChanges.swift), whatever removed it: state sync, a history fill, a clear. Nothing in
// state sync changes. A deleted message is stored again as a copy in its own namespace, `TGHubDeleted`, with the same id
// and date, so the chat shows it where it was: the history view reads every regular namespace, while chat list tops,
// read states, unread counters and holes are kept for the cloud namespaces only. A copy carries
// `TGHubDeletedMessageAttribute`. The previous versions of an edited message are kept in the item cache. All of it stays
// in the account's encrypted database; media files already downloaded are copied in the account's media box to new
// local resources before the removal deletes them. Nothing is sent.

public extension Namespaces.Message {
    /// TGHub: copies of deleted messages. Far from upstream's namespaces (0...10).
    static let TGHubDeleted: Int32 = 0x5447
}

public extension MessageId {
    /// TGHub: a kept copy of a deleted message. It lives on this device only, so no request may name it.
    var tghubIsCopy: Bool {
        return self.namespace == Namespaces.Message.TGHubDeleted
    }
}

public enum TGHubMessageHistoryKeys {
    /// The settings ("TGH" 04).
    public static let account: ValueBoxKey = {
        let key = ValueBoxKey(length: 4)
        key.setInt32(0, value: 0x5447_4804)
        return key
    }()
    /// The chats that hold copies of deleted messages ("TGH" 05): retention and the storage screen walk them.
    public static let peers: ValueBoxKey = {
        let key = ValueBoxKey(length: 4)
        key.setInt32(0, value: 0x5447_4805)
        return key
    }()
    /// The item cache collection of edited messages' previous versions; upstream's go up to 61.
    public static let versionsCollection: ItemCacheCollectionId = 101
    /// A chat's messages that have previous versions ("TGH" 07 and the chat): the item cache cannot list its entries,
    /// so retention and clearing find them here.
    static func versionsIndex(_ peerId: PeerId) -> ValueBoxKey {
        let key = ValueBoxKey(length: 4 + 8)
        key.setInt32(0, value: 0x5447_4807)
        key.setInt64(4, value: peerId.toInt64())
        return key
    }
    /// Self-destructing media opened while the history keeps it unburnt ("TGH" 08): it shows the "burnt" mark.
    static let openedSelfDestructing: ValueBoxKey = {
        let key = ValueBoxKey(length: 4)
        key.setInt32(0, value: 0x5447_4808)
        return key
    }()
}

/// The self-destructing media opened and kept unburnt, newest last, at most `maxCount`.
struct TGHubOpenedSelfDestructingMedia: Codable, Equatable {
    static let maxCount = 500

    var ids: [MessageId]

    init(ids: [MessageId] = []) {
        self.ids = ids
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: StringCodingKey.self)
        let peerIds: [Int64] = (try? container.decodeIfPresent([Int64].self, forKey: "p")) ?? []
        let namespaces: [Int32] = (try? container.decodeIfPresent([Int32].self, forKey: "n")) ?? []
        let ids: [Int32] = (try? container.decodeIfPresent([Int32].self, forKey: "i")) ?? []
        var result: [MessageId] = []
        if peerIds.count == namespaces.count && peerIds.count == ids.count {
            for i in 0 ..< peerIds.count {
                result.append(MessageId(peerId: PeerId(peerIds[i]), namespace: namespaces[i], id: ids[i]))
            }
        }
        self.ids = result
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: StringCodingKey.self)
        try container.encode(self.ids.map { $0.peerId.toInt64() }, forKey: "p")
        try container.encode(self.ids.map { $0.namespace }, forKey: "n")
        try container.encode(self.ids.map { $0.id }, forKey: "i")
    }
}

/// The kinds of chats saving is chosen for.
public enum TGHubChatKind: String, CaseIterable {
    case privateChats = "private"
    case groups = "groups"
    case channels = "channels"
}

/// The kinds of chats media saving is chosen for, as in AyuGram Android.
public enum TGHubMediaChatKind: String, CaseIterable {
    case privateChats = "private"
    case privateGroups = "privateGroups"
    case publicGroups = "publicGroups"
    case privateChannels = "privateChannels"
    case publicChannels = "publicChannels"
}

/// How long what was saved is kept, in days from the deletion or edit; 0 is forever.
public enum TGHubRetention: Int32, CaseIterable {
    case forever = 0
    case year = 365
    case threeMonths = 90
    case month = 30
    case week = 7
}

public struct TGHubMessageHistorySettings: Codable, Equatable {
    public var saveDeleted: Bool
    /// `TGHubChatKind` raw values.
    public var deletedIn: Set<String>
    public var saveEdits: Bool
    public var editsIn: Set<String>
    public var saveInBots: Bool
    public var saveMedia: Bool
    /// `TGHubMediaChatKind` raw values.
    public var mediaIn: Set<String>
    /// `TGHubMediaChatKind` raw value → what was chosen there (TGHubMediaChoice.swift); missing is the default.
    public var mediaChoices: [String: TGHubMediaChoice]
    /// Nothing is downloaded at once over mobile data.
    public var mediaAheadWifiOnly: Bool
    public var saveFormatting: Bool
    public var saveReactions: Bool
    /// Shown beside the time of a deleted message.
    public var deletedMark: String
    /// Replaces upstream's "edited"; empty keeps it.
    public var editedMark: String
    public var useIcons: Bool
    public var semiTransparent: Bool
    /// `TGHubChatKind` raw value → `TGHubRetention` raw value; missing is forever.
    public var retention: [String: Int32]

    public static let `default` = TGHubMessageHistorySettings()

    public init() {
        self.saveDeleted = true
        self.deletedIn = Set(TGHubChatKind.allCases.map(\.rawValue))
        self.saveEdits = true
        self.editsIn = Set(TGHubChatKind.allCases.map(\.rawValue))
        self.saveInBots = true
        self.saveMedia = true
        self.mediaIn = Set([TGHubMediaChatKind.privateChats, .privateGroups, .privateChannels].map(\.rawValue))
        self.mediaChoices = [:]
        self.mediaAheadWifiOnly = false
        self.saveFormatting = true
        self.saveReactions = true
        self.deletedMark = "🧹"
        self.editedMark = ""
        self.useIcons = true
        self.semiTransparent = false
        self.retention = [:]
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: StringCodingKey.self)
        let defaults = TGHubMessageHistorySettings()
        self.saveDeleted = try container.decodeIfPresent(Bool.self, forKey: "deleted") ?? defaults.saveDeleted
        self.deletedIn = (try container.decodeIfPresent([String].self, forKey: "deletedIn")).map(Set.init) ?? defaults.deletedIn
        self.saveEdits = try container.decodeIfPresent(Bool.self, forKey: "edits") ?? defaults.saveEdits
        self.editsIn = (try container.decodeIfPresent([String].self, forKey: "editsIn")).map(Set.init) ?? defaults.editsIn
        self.saveInBots = try container.decodeIfPresent(Bool.self, forKey: "bots") ?? defaults.saveInBots
        self.saveMedia = try container.decodeIfPresent(Bool.self, forKey: "media") ?? defaults.saveMedia
        self.mediaIn = (try container.decodeIfPresent([String].self, forKey: "mediaIn")).map(Set.init) ?? defaults.mediaIn
        var mediaChoices: [String: TGHubMediaChoice] = [:]
        for kind in TGHubMediaChatKind.allCases {
            mediaChoices[kind.rawValue] = try container.decodeIfPresent(TGHubMediaChoice.self, forKey: StringCodingKey("mediaChoice_" + kind.rawValue))
        }
        self.mediaChoices = mediaChoices
        self.mediaAheadWifiOnly = try container.decodeIfPresent(Bool.self, forKey: "mediaAheadWifi") ?? defaults.mediaAheadWifiOnly
        self.saveFormatting = try container.decodeIfPresent(Bool.self, forKey: "formatting") ?? defaults.saveFormatting
        self.saveReactions = try container.decodeIfPresent(Bool.self, forKey: "reactions") ?? defaults.saveReactions
        self.deletedMark = try container.decodeIfPresent(String.self, forKey: "deletedMark") ?? defaults.deletedMark
        self.editedMark = try container.decodeIfPresent(String.self, forKey: "editedMark") ?? defaults.editedMark
        self.useIcons = try container.decodeIfPresent(Bool.self, forKey: "icons") ?? defaults.useIcons
        self.semiTransparent = try container.decodeIfPresent(Bool.self, forKey: "semiTransparent") ?? defaults.semiTransparent
        // One key for each kind: Postbox's coder stops the app at a dictionary with string keys.
        var retention: [String: Int32] = [:]
        for kind in TGHubChatKind.allCases {
            retention[kind.rawValue] = try container.decodeIfPresent(Int32.self, forKey: StringCodingKey("retention_" + kind.rawValue))
        }
        self.retention = retention
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: StringCodingKey.self)
        try container.encode(self.saveDeleted, forKey: "deleted")
        try container.encode(self.deletedIn.sorted(), forKey: "deletedIn")
        try container.encode(self.saveEdits, forKey: "edits")
        try container.encode(self.editsIn.sorted(), forKey: "editsIn")
        try container.encode(self.saveInBots, forKey: "bots")
        try container.encode(self.saveMedia, forKey: "media")
        try container.encode(self.mediaIn.sorted(), forKey: "mediaIn")
        for kind in TGHubMediaChatKind.allCases {
            if let choice = self.mediaChoices[kind.rawValue] {
                try container.encode(choice, forKey: StringCodingKey("mediaChoice_" + kind.rawValue))
            }
        }
        try container.encode(self.mediaAheadWifiOnly, forKey: "mediaAheadWifi")
        try container.encode(self.saveFormatting, forKey: "formatting")
        try container.encode(self.saveReactions, forKey: "reactions")
        try container.encode(self.deletedMark, forKey: "deletedMark")
        try container.encode(self.editedMark, forKey: "editedMark")
        try container.encode(self.useIcons, forKey: "icons")
        try container.encode(self.semiTransparent, forKey: "semiTransparent")
        for kind in TGHubChatKind.allCases {
            if let days = self.retention[kind.rawValue] {
                try container.encode(days, forKey: StringCodingKey("retention_" + kind.rawValue))
            }
        }
    }

    public func retention(_ kind: TGHubChatKind) -> TGHubRetention {
        return self.retention[kind.rawValue].flatMap(TGHubRetention.init(rawValue:)) ?? .forever
    }
}

/// Marks a copy of a deleted message.
public final class TGHubDeletedMessageAttribute: MessageAttribute {
    /// When the copy was made, or the deletion was seen if it came later; by Telegram's clock (by the phone's in what
    /// was saved before 2026-12-23).
    public let deletedAt: Int32
    /// The namespace the message had (cloud or secret).
    public let originalNamespace: Int32
    // Three facts, the same on all platforms (docs/spec/message-history.md).
    /// Self-destructing media I opened, or whose timer ran out, but kept.
    public let burnt: Bool
    /// The sender was told that the self-destructing media was viewed.
    public let viewed: Bool
    /// The message was deleted. Not so when its media burnt and only the media was gone.
    public let isDeleted: Bool
    // What TGHub Sync carries besides (Sync/TGHubSyncTranslator.swift).
    /// The copy came from another device; this one has not saved it itself.
    let isForeign: Bool
    /// The chat's content was protected. Nil in copies made before this was stored (`tghubIsProtectedCopy`).
    let noForwards: Bool?
    /// The message or its media had a timer or could be viewed once.
    let selfDestruct: Bool
    /// Deleted by me with "keep for me".
    let keptByMe: Bool
    /// What is known of a photo or file that is not here (`TGHubSyncMedia`): the copy shows a placeholder instead.
    let mediaInfo: Data?
    /// A message of a secret chat, not media that burns, that went when its timer ran out: nobody deleted it. Not part of a
    /// record: secret chats are not shared.
    let isExpired: Bool

    init(deletedAt: Int32, originalNamespace: Int32, burnt: Bool = false, viewed: Bool = false, isDeleted: Bool = true, isForeign: Bool = false, noForwards: Bool? = false, selfDestruct: Bool = false, keptByMe: Bool = false, mediaInfo: Data? = nil, isExpired: Bool = false) {
        self.deletedAt = deletedAt
        self.originalNamespace = originalNamespace
        self.burnt = burnt
        self.viewed = viewed
        self.isDeleted = isDeleted
        self.isForeign = isForeign
        self.noForwards = noForwards
        self.selfDestruct = selfDestruct
        self.keptByMe = keptByMe
        self.mediaInfo = mediaInfo
        self.isExpired = isExpired
    }

    public init(decoder: PostboxDecoder) {
        self.deletedAt = decoder.decodeInt32ForKey("d", orElse: 0)
        self.originalNamespace = decoder.decodeInt32ForKey("n", orElse: Namespaces.Message.Cloud)
        let burnt = decoder.decodeInt32ForKey("b", orElse: 0) != 0
        self.burnt = burnt
        // Before these two were stored, only media whose timer ran out was burnt: viewed and not deleted.
        self.viewed = decoder.decodeInt32ForKey("v", orElse: burnt ? 1 : 0) != 0
        self.isDeleted = decoder.decodeInt32ForKey("x", orElse: burnt ? 0 : 1) != 0
        self.isForeign = decoder.decodeInt32ForKey("f", orElse: 0) != 0
        self.noForwards = decoder.decodeOptionalInt32ForKey("nf").map { $0 != 0 }
        self.selfDestruct = decoder.decodeInt32ForKey("sd", orElse: 0) != 0
        self.keptByMe = decoder.decodeInt32ForKey("k", orElse: 0) != 0
        self.mediaInfo = decoder.decodeDataForKey("mi")
        self.isExpired = decoder.decodeInt32ForKey("ex", orElse: 0) != 0
    }

    public func encode(_ encoder: PostboxEncoder) {
        encoder.encodeInt32(self.deletedAt, forKey: "d")
        encoder.encodeInt32(self.originalNamespace, forKey: "n")
        encoder.encodeInt32(self.burnt ? 1 : 0, forKey: "b")
        encoder.encodeInt32(self.viewed ? 1 : 0, forKey: "v")
        encoder.encodeInt32(self.isDeleted ? 1 : 0, forKey: "x")
        encoder.encodeInt32(self.isForeign ? 1 : 0, forKey: "f")
        if let noForwards = self.noForwards {
            encoder.encodeInt32(noForwards ? 1 : 0, forKey: "nf")
        }
        encoder.encodeInt32(self.selfDestruct ? 1 : 0, forKey: "sd")
        encoder.encodeInt32(self.keptByMe ? 1 : 0, forKey: "k")
        if let mediaInfo = self.mediaInfo {
            encoder.encodeData(mediaInfo, forKey: "mi")
        } else {
            encoder.encodeNil(forKey: "mi")
        }
        encoder.encodeInt32(self.isExpired ? 1 : 0, forKey: "ex")
    }

    /// The same copy with what was learnt later: a fact once known stays.
    func adding(burnt: Bool, viewed: Bool, isDeleted: Bool, at timestamp: Int32) -> TGHubDeletedMessageAttribute {
        return TGHubDeletedMessageAttribute(
            deletedAt: isDeleted && !self.isDeleted ? timestamp : self.deletedAt,
            originalNamespace: self.originalNamespace,
            burnt: self.burnt || burnt,
            viewed: self.viewed || viewed,
            isDeleted: self.isDeleted || isDeleted,
            isForeign: self.isForeign,
            noForwards: self.noForwards,
            selfDestruct: self.selfDestruct,
            keptByMe: self.keptByMe,
            mediaInfo: self.mediaInfo,
            isExpired: self.isExpired
        )
    }

    /// The same copy as this device saved it itself, after it had come from another one.
    func savedHere(keptByMe: Bool) -> TGHubDeletedMessageAttribute {
        return TGHubDeletedMessageAttribute(deletedAt: self.deletedAt, originalNamespace: self.originalNamespace, burnt: self.burnt, viewed: self.viewed, isDeleted: self.isDeleted, isForeign: false, noForwards: self.noForwards, selfDestruct: self.selfDestruct, keptByMe: self.keptByMe || keptByMe, mediaInfo: self.mediaInfo, isExpired: self.isExpired)
    }

    func with(mediaInfo: Data?) -> TGHubDeletedMessageAttribute {
        return TGHubDeletedMessageAttribute(deletedAt: self.deletedAt, originalNamespace: self.originalNamespace, burnt: self.burnt, viewed: self.viewed, isDeleted: self.isDeleted, isForeign: self.isForeign, noForwards: self.noForwards, selfDestruct: self.selfDestruct, keptByMe: self.keptByMe, mediaInfo: mediaInfo, isExpired: self.isExpired)
    }

    func isSame(as other: TGHubDeletedMessageAttribute) -> Bool {
        return self.deletedAt == other.deletedAt && self.originalNamespace == other.originalNamespace && self.burnt == other.burnt && self.viewed == other.viewed && self.isDeleted == other.isDeleted && self.isForeign == other.isForeign && self.noForwards == other.noForwards && self.selfDestruct == other.selfDestruct && self.keptByMe == other.keptByMe && self.mediaInfo == other.mediaInfo && self.isExpired == other.isExpired
    }
}

/// Whether the timer of a message had run out when it went (`timestamp`). A second is left for the two clocks: that of the timers
/// is rounded.
func tghubIsExpired(countdownBeginTime: Int32, timeout: Int32, at timestamp: Int32) -> Bool {
    return countdownBeginTime > 0 && Int64(countdownBeginTime) + Int64(timeout) <= Int64(timestamp) + 1
}

/// "Deletion noticed": when a device of the user first learnt that the message of a kept copy was deleted. Telegram does not tell
/// when it was. `earlier`: when another device of theirs saved it, if before this one (`TGHubSyncRow.captured`). Nil where there
/// was no deletion, only a timer that ran out, and always for self-destructing media: their copy may have been saved when they
/// were opened.
func tghubDeletionTime(_ facts: TGHubDeletedMessageAttribute, earlier: Int32?) -> Int32? {
    guard facts.isDeleted, facts.deletedAt > 0, !facts.burnt, !facts.selfDestruct, !facts.isExpired else {
        return nil
    }
    if let earlier, earlier > 0 {
        return min(facts.deletedAt, earlier)
    }
    return facts.deletedAt
}

public extension Account {
    /// TGHub: "Deletion noticed" of a message (`tghubDeletionTime`), from what is stored here. Nil for one that is no kept copy.
    func tghubDeletionNoticed(messageId: EngineMessage.Id) -> Signal<Int32?, NoError> {
        if messageId.namespace != Namespaces.Message.TGHubDeleted {
            return .single(nil)
        }
        let accountPeerId = self.peerId
        return self.postbox.transaction { transaction -> Int32? in
            guard let message = transaction.getMessage(messageId), let facts = message.tghubDeleted else {
                return nil
            }
            var earlier: Int32?
            if let rows = transaction.tghubSyncRows, let key = tghubSyncMessageKey(id: message.tghubOriginalId, timestamp: message.timestamp, accountPeerId: accountPeerId) {
                let value = rows.get(TGHubSyncRow.key(TGHubSyncRow.captured, TGHubSyncTarget.copy(key))).flatMap(TGHubSyncRow.number).flatMap { UInt32(exactly: $0) }
                earlier = value.map { tghubSyncLocalTimestamp($0) }
            }
            return tghubDeletionTime(facts, earlier: earlier)
        }
    }
}

public extension EngineMessage {
    /// TGHub: a kept copy of self-destructing media that was opened or whose timer ran out.
    var tghubIsBurnt: Bool {
        return self._asMessage().tghubDeleted?.burnt ?? false
    }

    /// TGHub: a kept copy of a message that was deleted, not only of media that burnt.
    var tghubIsDeletedCopy: Bool {
        return self._asMessage().tghubDeleted?.isDeleted ?? false
    }
}

public extension MessageTextEntity {
    /// TGHub: Telegram's cashtag ("$TON"). Telegram for iOS stores it as a hashtag, and TGHub leaves that as it is: a
    /// kind of our own would make every stored message with a cashtag look edited when it is loaded again. The server
    /// makes a cashtag only of "$", and a hashtag only of "#", so nothing is lost: whoever passes the formatting to
    /// another platform asks here.
    func tghubIsCashtag(in text: String) -> Bool {
        guard case .Hashtag = self.type else {
            return false
        }
        let string = text as NSString
        let start = self.range.lowerBound
        return start >= 0 && start < string.length && string.character(at: start) == 0x24
    }
}

/// Whether the content of a kept copy was protected. If that was not stored with it (`stored` is nil), the chat tells, and
/// without the chat it is taken as protected.
func tghubIsProtected(stored: Bool?, peer: Peer?) -> Bool {
    if let stored {
        return stored
    }
    if let group = peer as? TelegramGroup {
        return group.flags.contains(.copyProtectionEnabled)
    }
    if let channel = peer as? TelegramChannel {
        return channel.flags.contains(.copyProtectionEnabled)
    }
    return peer == nil
}

public extension Message {
    /// TGHub: a kept copy whose content was protected: it is not forwarded, saved or shared.
    var tghubIsProtectedCopy: Bool {
        guard let facts = self.tghubDeleted else {
            return false
        }
        return tghubIsProtected(stored: facts.noForwards, peer: self.peers[self.id.peerId])
    }

    /// TGHub: a kept copy that is not forwarded or shared: its content was protected or self-destructing.
    var tghubForbidsSharing: Bool {
        guard let facts = self.tghubDeleted else {
            return false
        }
        return self.tghubIsProtectedCopy || facts.selfDestruct
    }

    /// TGHub: the text of a protected copy that came with TGHub Sync may still be copied.
    var tghubAllowsCopyingText: Bool {
        if let facts = self.tghubDeleted, facts.isForeign {
            return true
        }
        return !self.isCopyProtected()
    }

    /// TGHub: set on a kept copy of a deleted message.
    var tghubDeleted: TGHubDeletedMessageAttribute? {
        if self.id.namespace != Namespaces.Message.TGHubDeleted {
            return nil
        }
        for attribute in self.attributes {
            if let attribute = attribute as? TGHubDeletedMessageAttribute {
                return attribute
            }
        }
        return nil
    }

    /// TGHub: the id the message had before it was deleted, for the edit history.
    var tghubOriginalId: MessageId {
        if let deleted = self.tghubDeleted {
            if deleted.originalNamespace == Namespaces.Message.Local {
                return MessageId(peerId: self.id.peerId, namespace: deleted.originalNamespace, id: self.id.id & ~tghubLocalCopyIdBit)
            }
            return MessageId(peerId: self.id.peerId, namespace: deleted.originalNamespace, id: self.id.id)
        }
        return self.id
    }
}

/// Whether an overwrite that keeps the text and media may be an edit, of the formatting alone: shown as edited, later than
/// the stored message (`previous`). However long ago it was made: the device may learn of it days later.
func tghubMayBeEdit(previous: () -> [MessageAttribute], attributes: [MessageAttribute]) -> Bool {
    func edited(_ attributes: [MessageAttribute]) -> EditedMessageAttribute? {
        return attributes.first(where: { $0 is EditedMessageAttribute }) as? EditedMessageAttribute
    }
    guard let attribute = edited(attributes), !attribute.isHidden else {
        return false
    }
    return attribute.date > (edited(previous())?.date ?? 0)
}

private func tghubEditDate(_ attributes: [MessageAttribute]) -> Int32? {
    return (attributes.first(where: { $0 is EditedMessageAttribute }) as? EditedMessageAttribute)?.date
}

/// Whether the server dates the last edit the same in both.
func tghubHasSameEditDate(_ lhs: [MessageAttribute], _ rhs: [MessageAttribute]) -> Bool {
    return tghubEditDate(lhs) == tghubEditDate(rhs)
}

/// Whether an answer of the server shows the message before its last edit known here.
func tghubIsEarlierEdit(_ answer: [MessageAttribute], than current: [MessageAttribute]) -> Bool {
    return (tghubEditDate(answer) ?? 0) < (tghubEditDate(current) ?? 0)
}

/// Whether an overwrite of a message of mine whose text, formatting or media differ is an edit: the server says so by the
/// date of the edit. Without one it is the message as the server has stored it (links it has marked, a file with its new
/// id). An edit made here is written with its answer and once more with the updates: the second time nothing differs.
func tghubIsOwnEdit(previousText: String, previousAttributes: [MessageAttribute], text: String, attributes: [MessageAttribute]) -> Bool {
    func date(_ attributes: [MessageAttribute]) -> Int32? {
        for attribute in attributes {
            if let attribute = attribute as? EditedMessageAttribute, !attribute.isHidden {
                return attribute.date
            }
        }
        return nil
    }
    guard let edited = date(attributes) else {
        return false
    }
    return edited != date(previousAttributes) || previousText != text
}

/// When a message was written as it is: its edit date, also where the "edited" mark is hidden, or its own date. With TGHub
/// Sync it is a part of the version's name and has to be the same on all devices.
func tghubVersionDate(_ attributes: [MessageAttribute], timestamp: Int32) -> Int32 {
    for attribute in attributes {
        if let attribute = attribute as? EditedMessageAttribute, attribute.date > 0 {
            return attribute.date
        }
    }
    return timestamp
}

/// One previous version of an edited message.
public final class TGHubMessageVersion {
    public let text: String
    public let entities: TextEntitiesMessageAttribute?
    /// The page of a rich message, which has its text and media there.
    public let richText: RichTextMessageAttribute?
    public let media: [Media]
    /// When this version was written: the message's date, or its edit date.
    public let date: Int32
    /// When the edit that replaced it was seen.
    public let replacedAt: Int32
    // What TGHub Sync has to know besides (Sync/TGHubSyncTranslator.swift).
    /// The date of the message itself; 0 in what was saved before Sync.
    let messageDate: Int32
    /// The version came from another device; this one has not saved it itself.
    let isForeign: Bool
    /// Why the version is not shown (`TGHubSyncHiding`); 0 if it is.
    let hiding: Int32
    /// What is known of a photo or file that is not here (`TGHubSyncMedia`): a placeholder is shown instead.
    let mediaInfo: Data?

    public var mediaCount: Int {
        return self.media.count
    }

    init(text: String, entities: TextEntitiesMessageAttribute?, richText: RichTextMessageAttribute? = nil, media: [Media], date: Int32, replacedAt: Int32, messageDate: Int32, isForeign: Bool = false, hiding: Int32 = 0, mediaInfo: Data? = nil) {
        self.text = text
        self.entities = entities
        self.richText = richText
        self.media = media
        self.date = date
        self.replacedAt = replacedAt
        self.messageDate = messageDate
        self.isForeign = isForeign
        self.hiding = hiding
        self.mediaInfo = mediaInfo
    }

    func with(media: [Media], mediaInfo: Data?) -> TGHubMessageVersion {
        return TGHubMessageVersion(text: self.text, entities: self.entities, richText: self.richText, media: media, date: self.date, replacedAt: self.replacedAt, messageDate: self.messageDate, isForeign: self.isForeign, hiding: self.hiding, mediaInfo: mediaInfo)
    }

    func with(richText: RichTextMessageAttribute) -> TGHubMessageVersion {
        return TGHubMessageVersion(text: self.text, entities: self.entities, richText: richText, media: self.media, date: self.date, replacedAt: self.replacedAt, messageDate: self.messageDate, isForeign: self.isForeign, hiding: self.hiding, mediaInfo: self.mediaInfo)
    }

    func with(hiding: Int32) -> TGHubMessageVersion {
        return TGHubMessageVersion(text: self.text, entities: self.entities, richText: self.richText, media: self.media, date: self.date, replacedAt: self.replacedAt, messageDate: self.messageDate, isForeign: self.isForeign, hiding: hiding, mediaInfo: self.mediaInfo)
    }

    /// The same version as if this device had saved it itself.
    func savedHere() -> TGHubMessageVersion {
        return TGHubMessageVersion(text: self.text, entities: self.entities, richText: self.richText, media: self.media, date: self.date, replacedAt: self.replacedAt, messageDate: self.messageDate, isForeign: false, hiding: self.hiding, mediaInfo: self.mediaInfo)
    }

    fileprivate init(decoder: PostboxDecoder) {
        self.text = decoder.decodeStringForKey("t", orElse: "")
        self.entities = decoder.decodeObjectForKey("e") as? TextEntitiesMessageAttribute
        self.richText = decoder.decodeObjectForKey("rt") as? RichTextMessageAttribute
        self.media = decoder.decodeObjectArrayForKey("m").compactMap { $0 as? Media }
        self.date = decoder.decodeInt32ForKey("d", orElse: 0)
        self.replacedAt = decoder.decodeInt32ForKey("r", orElse: 0)
        self.messageDate = decoder.decodeInt32ForKey("md", orElse: 0)
        self.isForeign = decoder.decodeInt32ForKey("f", orElse: 0) != 0
        self.hiding = decoder.decodeInt32ForKey("h", orElse: 0)
        self.mediaInfo = decoder.decodeDataForKey("mi")
    }

    fileprivate func encode(_ encoder: PostboxEncoder) {
        encoder.encodeString(self.text, forKey: "t")
        if let entities = self.entities {
            encoder.encodeObject(entities, forKey: "e")
        } else {
            encoder.encodeNil(forKey: "e")
        }
        if let richText = self.richText {
            encoder.encodeObject(richText, forKey: "rt")
        } else {
            encoder.encodeNil(forKey: "rt")
        }
        encoder.encodeGenericObjectArray(self.media.map { $0 as PostboxCoding }, forKey: "m")
        encoder.encodeInt32(self.date, forKey: "d")
        encoder.encodeInt32(self.replacedAt, forKey: "r")
        encoder.encodeInt32(self.messageDate, forKey: "md")
        encoder.encodeInt32(self.isForeign ? 1 : 0, forKey: "f")
        encoder.encodeInt32(self.hiding, forKey: "h")
        if let mediaInfo = self.mediaInfo {
            encoder.encodeData(mediaInfo, forKey: "mi")
        } else {
            encoder.encodeNil(forKey: "mi")
        }
    }
}

/// A medium of a copy made without its files ("Save media" off for the chat): nothing may fetch it from the server
/// (docs/spec/message-history.md), so a photo or file becomes the "expired" placeholder and a link preview goes.
func tghubUnkeptMedia(_ media: Media) -> Media? {
    if media is TelegramMediaWebpage {
        return nil
    } else if media is TelegramMediaImage {
        return tghubExpiredPlaceholder(media)
    } else if let file = media as? TelegramMediaFile {
        if file.isSticker || file.isAnimatedSticker || file.isVideoSticker || file.isCustomEmoji {
            return file
        }
        return tghubExpiredPlaceholder(file)
    }
    return media
}

/// A kept copy of my own secret chat message (Local namespace, whose ids are counted apart from the incoming ones)
/// gets this bit in its id, so that it never takes the place of a copy of an incoming message with the same id.
let tghubLocalCopyIdBit: Int32 = 0x4000_0000

/// The id the server gave the message this is a copy of; nil for a secret chat's, which has none.
func tghubCloudId(ofCopy id: MessageId) -> Int32? {
    if id.namespace != Namespaces.Message.TGHubDeleted || id.id <= 0 || id.id & tghubLocalCopyIdBit != 0 {
        return nil
    }
    return id.id
}

/// Those of these messages that are no kept copies: only they can go for everyone.
public func tghubLiveMessageIds<Ids: Sequence>(_ ids: Ids) -> [MessageId] where Ids.Element == MessageId {
    return ids.filter { $0.namespace != Namespaces.Message.TGHubDeleted }
}

/// "Delete for everyone, keep for me": a message goes for everyone only once its copy is saved; some need none
/// (`TGHubKeepingWay`). `left`: the messages that stay, as no copy of them could be made; copies stay without a word.
func tghubKeepingDeletion(_ ids: [MessageId], needsNoCopy: (MessageId) -> Bool, isSaved: (MessageId) -> Bool) -> (deleted: [MessageId], left: [MessageId]) {
    var deleted: [MessageId] = []
    var left: [MessageId] = []
    for id in tghubLiveMessageIds(ids) {
        if needsNoCopy(id) || isSaved(id) {
            deleted.append(id)
        } else {
            left.append(id)
        }
    }
    return (deleted, left)
}

/// Whether the user is asked before anything is deleted: without a connection, when some of the messages cannot be saved
/// (`left`) and others could go (`ready`). They would go as soon as the network is back, whatever the answer is.
/// `withoutMedia`: the user has answered.
func tghubAsksBeforeDeleting(isConnected: Bool, withoutMedia: Bool, ready: Int, left: Int) -> Bool {
    return !isConnected && !withoutMedia && ready > 0 && left > 0
}

/// What became of the file of a message's medium in its copy.
enum TGHubCopiedFile {
    /// Copied, or there is none to copy.
    case copied
    /// Not downloaded: the copy has a placeholder, which a download may still fill. Or only Telegram's server has it: what a poll
    /// and paid media that is not paid for show is not copied. Or this version does not know what it is.
    case notHere
    /// On this device, but it could not be copied (a full disk).
    case failed
}

/// Whether a copy can hold what this medium shows, its files aside. Not what this version does not know, nor what the message
/// only points at, such as a story. What Telegram adds later counts as unknown until it is named here.
func tghubIsKnown(_ media: Media) -> Bool {
    switch media {
    case is TelegramMediaImage, is TelegramMediaFile, is TelegramMediaPaidContent, is TelegramMediaPoll, is TelegramMediaGame, is TelegramMediaInvoice, is TelegramMediaWebpage, is TelegramMediaExpiredContent, is TelegramMediaMap, is TelegramMediaContact, is TelegramMediaDice, is TelegramMediaTodo, is TelegramMediaGiveaway, is TelegramMediaGiveawayResults, is TelegramMediaWidget:
        return true
    default:
        return false
    }
}

/// "Delete for everyone, keep for me": whether a copy with these files is complete enough for its message to go for everyone.
/// The only place that decides it. `withoutMedia`: the user has been asked, and does without what could not be saved.
func tghubIsCompleteEnough(_ files: [TGHubCopiedFile], withoutMedia: Bool) -> Bool {
    return withoutMedia || files.allSatisfy { $0 == .copied }
}

/// The links a text does not show, by which two messages may differ that read the same.
func tghubHiddenLinks(_ attributes: [MessageAttribute]) -> [MessageTextEntity] {
    let entities = attributes.compactMap { $0 as? TextEntitiesMessageAttribute }.first?.entities ?? []
    return entities.filter { entity in
        if case .TextUrl = entity.type {
            return true
        }
        return false
    }.sorted(by: { $0.range.lowerBound < $1.range.lowerBound })
}

/// What a copy kept before takes over from the one just made of the same message, so that the message may go for everyone.
struct TGHubCopyCompletion: OptionSet {
    let rawValue: Int32

    static let links = TGHubCopyCompletion(rawValue: 1)
    static let media = TGHubCopyCompletion(rawValue: 2)
}

/// The links of a copy kept before (`kept`), of the message as it is now and of its new copy (`made`), which has none if
/// formatting is not saved. nil: the message was edited since.
func tghubLinksCompletion(kept: [MessageTextEntity], now: [MessageTextEntity], made: [MessageTextEntity]) -> TGHubCopyCompletion? {
    if kept == now {
        return []
    }
    if !kept.isEmpty {
        return nil
    }
    return made.isEmpty ? [] : .links
}

/// Below this much free space nothing is kept in order to be deleted for everyone: the database could fail to store the copy.
private let tghubMinFreeSpaceForKeeping: Int64 = 20 * 1024 * 1024

func tghubHasRoomForKeeping(freeSpace: Int64?) -> Bool {
    return freeSpace.map { $0 >= tghubMinFreeSpaceForKeeping } ?? true
}

/// Whether a copy with the media `kept` has only a placeholder where another with `media` has more.
func tghubLacksFile(_ kept: [Media], of media: [Media]) -> Bool {
    return kept.contains(where: { $0 is TelegramMediaExpiredContent }) && !media.contains(where: { $0 is TelegramMediaExpiredContent })
}

/// Whether a file was copied whole: `copied`, `source` are the sizes on the disk, nil for a file that is not there.
func tghubIsWholeCopy(_ copied: Int64?, of source: Int64?) -> Bool {
    guard let copied, let source else {
        return false
    }
    return copied == source
}

/// What "Delete for everyone, keep for me" does with a message stored here.
enum TGHubKeepingWay {
    /// It is kept and then deleted: the server or the other side of a secret chat has it.
    case copy
    /// It is just deleted: a service message, which is never kept, or one that nobody else has, as it failed to send or is
    /// still being sent. Telegram's own deletion cancels the latter, also if the server has just taken it.
    case withoutCopy
    /// It is not deleted: a copy would not hold it.
    case stays
}

/// `isSent`: a Local message that went out, in a secret chat or just now, while it waits for its Cloud id.
func tghubKeepingWay(namespace: MessageId.Namespace, isService: Bool, isSent: Bool) -> TGHubKeepingWay {
    switch namespace {
    case Namespaces.Message.Cloud, Namespaces.Message.SecretIncoming:
        return isService ? .withoutCopy : .copy
    case Namespaces.Message.Local:
        return isSent && !isService ? .copy : .withoutCopy
    default:
        return .stays
    }
}

private func tghubKeepingWay(_ message: Message) -> TGHubKeepingWay {
    // The attribute: DeferredCloudIds.swift.
    let isSent = tghubIsSentSecretChatMessage(message) || message.attributes.contains(where: { $0 is DeferredCloudIdMessageAttribute })
    return tghubKeepingWay(namespace: message.id.namespace, isService: message.media.contains(where: { $0 is TelegramMediaAction }), isSent: isSent)
}

/// Whether "Delete for everyone, keep for me" can keep this message.
public func tghubCanKeepCopy(of message: Message) -> Bool {
    return tghubKeepingWay(message) == .copy
}

/// The id a kept copy of this message gets.
func tghubCopyId(_ id: MessageId) -> MessageId {
    if id.namespace == Namespaces.Message.Local {
        return MessageId(peerId: id.peerId, namespace: Namespaces.Message.TGHubDeleted, id: id.id | tghubLocalCopyIdBit)
    }
    return MessageId(peerId: id.peerId, namespace: Namespaces.Message.TGHubDeleted, id: id.id)
}

/// My own secret chat message that went out: the only Local namespace messages the history keeps. Other Local ones are
/// messages still being sent in any chat, which are replaced (removed) when they reach the server.
func tghubIsSentSecretChatMessage(_ message: Message) -> Bool {
    return message.id.namespace == Namespaces.Message.Local && message.id.peerId.namespace == Namespaces.Peer.SecretChat && message.flags.intersection([.Unsent, .Failed, .Sending]).isEmpty
}

/// A secret chat message the history keeps when it is deleted: received, or my own that went out, no service message.
private func tghubIsKeptSecretChatMessage(_ message: Message) -> Bool {
    if !(message.id.namespace == Namespaces.Message.SecretIncoming && message.flags.contains(.Incoming)) && !tghubIsSentSecretChatMessage(message) {
        return false
    }
    return !message.media.contains(where: { $0 is TelegramMediaAction || $0 is TelegramMediaExpiredContent })
}

/// TGHub: whether a secret chat that the other side ends together with its history stays in the chat list, as an ended one:
/// something of it is kept, now or since before. Asked before its history is cleared.
func tghubKeepsEndedSecretChat(transaction: Transaction, peerId: PeerId) -> Bool {
    let settings = tghubSavingSettings(transaction: transaction, peerId: peerId)
    let savesDeleted = settings.saveDeleted && settings.deletedIn.contains(TGHubChatKind.privateChats.rawValue)
    var result = false
    transaction.withAllMessages(peerId: peerId, { message in
        if message.id.namespace == Namespaces.Message.TGHubDeleted || (savesDeleted && tghubIsKeptSecretChatMessage(message)) {
            result = true
        }
        return !result
    })
    return result
}

/// The saving settings as they apply to this chat, its exception included.
private func tghubSavingSettings(transaction: Transaction, peerId: PeerId) -> TGHubMessageHistorySettings {
    let settings = transaction.getPreferencesEntry(key: TGHubMessageHistoryKeys.account)?.get(TGHubMessageHistorySettings.self) ?? .default
    return settings.forChat(tghubChatExceptions(transaction.getPreferencesEntry(key: TGHubChatExceptionsKeys.account)).exception(peerId).save)
}

/// TGHub: whether the deleted message history will keep the files of this secret chat message when it is deleted. A
/// secret chat's deletion starts removing the files before the message goes; for such a message it leaves them to the
/// history, which copies them and then removes them.
func tghubKeepsFilesOfDeletedMessage(transaction: Transaction, message: Message) -> Bool {
    if transaction.tghubIsIgnoringMessageChanges {
        return false
    }
    if !tghubIsKeptSecretChatMessage(message) {
        return false
    }
    let settings = tghubSavingSettings(transaction: transaction, peerId: message.id.peerId)
    let kind = TGHubChatKind.privateChats.rawValue
    if message.media.contains(where: { TGHubMediaKinds($0) != nil && !settings.savesMedia($0, in: .privateChats) }) {
        return false
    }
    return settings.saveDeleted && settings.deletedIn.contains(kind) && settings.savesMedia(in: .privateChats)
}

func tghubVersionsEntryId(_ id: MessageId) -> ItemCacheEntryId {
    let key = ValueBoxKey(length: 8 + 4 + 4)
    key.setInt64(0, value: id.peerId.toInt64())
    key.setInt32(8, value: id.namespace)
    key.setInt32(12, value: id.id)
    return ItemCacheEntryId(collectionId: TGHubMessageHistoryKeys.versionsCollection, key: key)
}

func tghubDecodeVersions(_ entry: CodableEntry?) -> [TGHubMessageVersion] {
    guard let entry else {
        return []
    }
    let decoder = PostboxDecoder(buffer: MemoryBuffer(data: entry.data))
    let count = decoder.decodeInt32ForKey("c", orElse: 0)
    var result: [TGHubMessageVersion] = []
    for i in 0 ..< max(0, count) {
        if let data = decoder.decodeDataForKey("v\(i)") {
            result.append(TGHubMessageVersion(decoder: PostboxDecoder(buffer: MemoryBuffer(data: data))))
        }
    }
    return result
}

func tghubEncodeVersions(_ versions: [TGHubMessageVersion]) -> CodableEntry {
    let encoder = PostboxEncoder()
    encoder.encodeInt32(Int32(versions.count), forKey: "c")
    for (i, version) in versions.enumerated() {
        let inner = PostboxEncoder()
        version.encode(inner)
        encoder.encodeData(inner.makeData(), forKey: "v\(i)")
    }
    return CodableEntry(data: encoder.makeData())
}

public final class TGHubMessageHistoryContext {
    let postbox: Postbox
    private let network: Network
    let accountPeerId: PeerId
    private let currentValue = Atomic<TGHubMessageHistorySettings>(value: .default)
    private var disposable: Disposable?
    private var retentionDisposable: Disposable?
    /// Per-chat "don't save" / "always save" (TGHubChatExceptions.swift).
    let chatExceptions: TGHubChatExceptionsContext
    /// The messages with previous versions, for the message menu, which asks at once; kept with the versions index
    /// (TGHubMessageHistoryStorage.swift).
    let versionedIds = Atomic<Set<MessageId>>(value: Set())
    /// Self-destructing media opened and kept unburnt, for the "burnt" mark the chat draws at once.
    private let openedIds = Atomic<Set<MessageId>>(value: Set())
    /// Placeholders whose files are still being downloaded (TGHubMediaCompletion.swift); set once, in `init`.
    private(set) var mediaCompletion: TGHubMediaCompletion?
    // Downloading at once (TGHubMediaAhead.swift).
    let arrivedMediaPipe = ValuePipe<[TGHubAheadMedia]>()
    let collectsArrivedMedia = Atomic<Bool>(value: false)
    let allowsMediaAhead = Atomic<Bool>(value: false)
    /// Messages pushed and not stored yet.
    let pushedMessages: TGHubPushedMessages
    /// Where the copies nobody has seen yet are counted.
    let readMarks: TGHubReadMarksContext
    /// When people read my messages and were there: it goes with what is saved of them.
    let times: TGHubTimesContext
    let registration: TGHubRegistrationContext

    /// Now by Telegram's clock, as on Windows and Android: what is saved is dated by it, whatever the phone's shows.
    var serverTime: Int32 {
        return self.network.getApproximateRemoteTimestamp()
    }

    init(postbox: Postbox, network: Network, accountPeerId: PeerId, chatExceptions: TGHubChatExceptionsContext, readMarks: TGHubReadMarksContext, times: TGHubTimesContext, registration: TGHubRegistrationContext) {
        self.postbox = postbox
        self.network = network
        self.accountPeerId = accountPeerId
        self.chatExceptions = chatExceptions
        self.readMarks = readMarks
        self.times = times
        self.registration = registration
        self.pushedMessages = TGHubPushedMessages(peerId: accountPeerId, ignoresShortSentMessages: true)
        self.mediaCompletion = TGHubMediaCompletion(mediaBox: postbox.mediaBox, ended: { [weak self] item, isFinished in
            self?.mediaEnded(item, isFinished: isFinished)
        })
        let currentValue = self.currentValue
        let openedIds = self.openedIds
        self.disposable = (postbox.preferencesView(keys: [TGHubMessageHistoryKeys.account, TGHubMessageHistoryKeys.openedSelfDestructing])
        |> map { view -> (TGHubMessageHistorySettings, Set<MessageId>) in
            let settings = view.values[TGHubMessageHistoryKeys.account]?.get(TGHubMessageHistorySettings.self) ?? .default
            let opened = view.values[TGHubMessageHistoryKeys.openedSelfDestructing]?.get(TGHubOpenedSelfDestructingMedia.self)?.ids ?? []
            return (settings, Set(opened))
        }).start(next: { settings, opened in
            let _ = currentValue.swap(settings)
            let _ = openedIds.swap(opened)
        })
        // Local: my own secret chat messages (`tghubIsSentSecretChatMessage`); the rest of that namespace is left alone.
        postbox.tghubSetMessageChangeObserver(namespaces: Set([Namespaces.Message.Cloud, Namespaces.Message.SecretIncoming, Namespaces.Message.Local]), mayBeEdit: { previous, attributes in
            return tghubMayBeEdit(previous: previous, attributes: attributes)
        }, prepare: { [weak self] change in
            return self?.prepare(change) ?? change
        }, { [weak self] transaction, changes in
            self?.process(transaction: transaction, changes: changes)
        })
        self.observeArrivedMessages()
        self.observePushedMessages()
        self.retentionDisposable = self.startRetention()
        let versionedIds = self.versionedIds
        let _ = postbox.transaction({ [weak self] transaction -> Set<MessageId> in
            return self?.allVersionedMessageIds(transaction: transaction) ?? Set()
        }).start(next: { ids in
            let _ = versionedIds.modify { $0.union(ids) }
        })
    }

    /// Whether "Edit history" has something to show for this message or kept copy.
    public func hasVersions(_ message: EngineMessage) -> Bool {
        let id = message._asMessage().tghubOriginalId
        return self.versionedIds.with { $0.contains(id) }
    }

    /// Removes one previous version (`index` as `versions(of:)` counts them) and its copied files.
    public func removeVersion(of message: EngineMessage, index: Int, erasing: TGHubSyncErasing = .thisDevice) -> Signal<Never, NoError> {
        let id = message._asMessage().tghubOriginalId
        return self.postbox.transaction { transaction -> Void in
            self.removeVersion(id: id, index: index, erasing: erasing, transaction: transaction)
        }
        |> ignoreValues
    }

    /// Messages deleted before they were stored are kept as well (TGHubPushedMessages.swift).
    private func observePushedMessages() {
        let pushedMessages = self.pushedMessages
        pushedMessages.isWanted = { [weak self] in
            guard let self else {
                return false
            }
            return self.current.saveDeleted || self.chatExceptions.current.hasAlwaysSaved
        }
        pushedMessages.checkDeleted = { [weak self, weak pushedMessages] in
            let _ = self?.postbox.transaction({ transaction -> Void in
                if let pushedMessages {
                    pushedMessages.reportDeleted(transaction: transaction)
                }
            }).start()
        }
        self.postbox.tghubSetDeletionObserver({ transaction, ids, globalIds in
            pushedMessages.willDelete(transaction: transaction, ids: ids, globalIds: globalIds)
        })
        self.network.addUpdateSink(pushedMessages)
    }

    deinit {
        self.disposable?.dispose()
        self.retentionDisposable?.dispose()
    }

    /// The settings now, for the marks the chat draws (defaults until they are read).
    public var current: TGHubMessageHistorySettings {
        return self.currentValue.with { $0 }
    }

    /// The stored settings, for the settings screen.
    public func settings() -> Signal<TGHubMessageHistorySettings, NoError> {
        return self.postbox.preferencesView(keys: [TGHubMessageHistoryKeys.account])
        |> map { view -> TGHubMessageHistorySettings in
            return view.values[TGHubMessageHistoryKeys.account]?.get(TGHubMessageHistorySettings.self) ?? .default
        }
        |> distinctUntilChanged
    }

    public func updateSettings(_ f: @escaping (TGHubMessageHistorySettings) -> TGHubMessageHistorySettings) -> Signal<Never, NoError> {
        return self.postbox.transaction { transaction -> Void in
            var change: (TGHubMessageHistorySettings, TGHubMessageHistorySettings)?
            transaction.updatePreferencesEntry(key: TGHubMessageHistoryKeys.account, { entry in
                let current = entry?.get(TGHubMessageHistorySettings.self) ?? .default
                let updated = f(current)
                change = (current, updated)
                return PreferencesEntry(updated)
            })
            if let change {
                tghubSyncSavingSettingsChanged(transaction: transaction, from: change.0, to: change.1)
            }
        }
        |> ignoreValues
    }

    /// The previous versions of a message, oldest first. A kept copy of a deleted message answers with the versions of
    /// the message it was.
    public func versions(of message: EngineMessage) -> Signal<[TGHubMessageVersion], NoError> {
        let id = message._asMessage().tghubOriginalId
        return self.postbox.transaction { transaction -> [TGHubMessageVersion] in
            let versions = tghubDecodeVersions(transaction.retrieveItemCacheEntry(id: tghubVersionsEntryId(id)))
            // Versions stored before the index existed join it when they are looked at.
            if !versions.isEmpty {
                self.indexVersions(of: id, transaction: transaction)
            }
            return versions.filter { $0.hiding == 0 }
        }
    }

    /// The previous versions as messages to draw: the original's chat, author and direction with each version's text,
    /// formatting and media (the copies made when the edit was seen), oldest first.
    public func versionMessages(of message: EngineMessage) -> Signal<[EngineMessage], NoError> {
        let raw = message._asMessage()
        return self.versions(of: message)
        |> map { versions -> [EngineMessage] in
            return versions.enumerated().map { index, version -> EngineMessage in
                var attributes: [MessageAttribute] = []
                if let entities = version.entities {
                    attributes.append(entities)
                }
                if let richText = version.richText {
                    attributes.append(richText)
                }
                return EngineMessage(Message(stableId: UInt32(index + 1), stableVersion: UInt32(bitPattern: version.date), id: raw.id, globallyUniqueId: nil, groupingKey: nil, groupInfo: nil, threadId: raw.threadId, timestamp: version.replacedAt != 0 ? version.replacedAt : version.date, flags: raw.flags, tags: [], globalTags: [], localTags: [], customTags: [], forwardInfo: raw.forwardInfo, author: raw.author, text: version.text, attributes: attributes, media: version.media, peers: raw.peers, associatedMessages: SimpleDictionary(), associatedMessageIds: [], associatedMedia: [:], associatedThreadInfo: nil, associatedStories: [:]))
            }
        }
    }

    /// Removes kept copies of deleted messages here, with their files and previous versions; nothing is sent.
    public func removeCopies(_ ids: [EngineMessage.Id], erasing: TGHubSyncErasing = .thisDevice) -> Signal<Never, NoError> {
        return self.postbox.transaction { transaction -> Void in
            let messages = ids.filter { $0.namespace == Namespaces.Message.TGHubDeleted }.compactMap { transaction.getMessage($0) }
            self.syncApplier(transaction: transaction)?.willErase(messages, erasing)
            self.removeKeptCopies(messages, transaction: transaction)
        }
        |> ignoreValues
    }

    // MARK: - The observer

    /// Whether the change is saved under these settings and the chat's exception, and the chat's kinds, with the
    /// settings as they apply to the chat; nil when it is not saved.
    private func savedKinds(_ change: TGHubMessageChange, peer: Peer?, settings: TGHubMessageHistorySettings, exceptions: TGHubChatExceptions) -> (kind: TGHubChatKind, mediaKind: TGHubMediaChatKind, settings: TGHubMessageHistorySettings)? {
        let message = change.message
        // Of the Local namespace, only my own secret chat messages that went out, and only their deletion.
        if message.id.namespace == Namespaces.Message.Local {
            guard tghubIsSentSecretChatMessage(message), case .removed = change.kind else {
                return nil
            }
        }
        let settings = settings.forChat(exceptions.exception(message.id.peerId).save)
        guard let peer, let kinds = self.chatKinds(peer: peer), self.isSaved(message: message, isBot: kinds.isBot, settings: settings) else {
            return nil
        }
        if self.isBurning(change) {
            // Self-destructing media whose timer ran out (here or on another device): kept as a deletion.
            guard settings.saveDeleted, settings.deletedIn.contains(kinds.kind.rawValue) else {
                return nil
            }
            return (kinds.kind, kinds.mediaKind, settings)
        }
        switch change.kind {
        case .removed:
            guard settings.saveDeleted, settings.deletedIn.contains(kinds.kind.rawValue) else {
                return nil
            }
        case let .replaced(text, attributes, media):
            // Edits: my own as well, made here or on another device of mine.
            guard settings.saveEdits, settings.editsIn.contains(kinds.kind.rawValue), self.isEdit(previous: message, text: text, attributes: attributes, media: media) else {
                return nil
            }
            if !message.flags.contains(.Incoming) && !tghubIsOwnEdit(previousText: message.text, previousAttributes: message.attributes, text: text, attributes: attributes) {
                return nil
            }
        }
        return (kinds.kind, kinds.mediaKind, settings)
    }

    /// The message's media is being replaced by "expired": a self-destructing photo, video or voice burning.
    private func isBurning(_ change: TGHubMessageChange) -> Bool {
        guard case let .replaced(_, _, media) = change.kind else {
            return false
        }
        return media.contains(where: { $0 is TelegramMediaExpiredContent }) && !change.message.media.contains(where: { $0 is TelegramMediaExpiredContent })
    }

    /// While the message is still stored: copies its downloaded files, which the removal may start deleting in this
    /// same transaction (a secret chat's at once, others' with a few kinds of deletion), before the batch is handed
    /// over. Reads the settings last seen; the transaction is not used here.
    private func prepare(_ change: TGHubMessageChange) -> TGHubMessageChange {
        guard let kinds = self.savedKinds(change, peer: change.message.peers[change.message.id.peerId], settings: self.currentValue.with { $0 }, exceptions: self.chatExceptions.current), kinds.settings.savesMedia(in: kinds.mediaKind) else {
            return change
        }
        var change = change
        var media = change.message.media
        if case .replaced = change.kind {
            media = media.filter { !($0 is TelegramMediaWebpage) }
        }
        let keep: (Media) -> Media? = { item in
            if ([item] + tghubPaidMedia(item)).contains(where: { TGHubMediaKinds($0) != nil && !kinds.settings.savesMedia($0, in: kinds.mediaKind) }) {
                return tghubUnkeptMedia(item)
            }
            return self.copyMedia(item)
        }
        change.keptMedia = media.compactMap(keep)
        change.keptAttribute = change.message.richText?.tghubKept(keep)
        return change
    }

    private func process(transaction: Transaction, changes: [TGHubMessageChange]) {
        // Whether they are saved or not.
        let deletesInTopic = changes.contains(where: { change in
            if case .removed = change.kind {
                return change.message.threadId != nil
            }
            return false
        })
        if deletesInTopic {
            self.readMarks.recount()
        }
        let settings = transaction.getPreferencesEntry(key: TGHubMessageHistoryKeys.account)?.get(TGHubMessageHistorySettings.self) ?? .default
        let exceptions = tghubChatExceptions(transaction.getPreferencesEntry(key: TGHubChatExceptionsKeys.account))
        if !settings.saveDeleted && !settings.saveEdits && !exceptions.hasAlwaysSaved {
            return
        }
        let now = self.serverTime
        let opened = self.openedSelfDestructingMedia(transaction: transaction)
        var deletedLater: [MessageId] = []
        var deletedIds: [MessageId] = []
        var copies: [StoreMessage] = []
        var copiedPeerIds = Set<PeerId>()
        var secretResourceIds: [MediaResourceId] = []
        for change in changes {
            let message = change.message
            // A secret chat's deletion left the original files to us (tghubKeepsFilesOfDeletedMessage). `prepare`
            // copied them while the message was stored; now they go, as they would have gone.
            var originalIds: [MediaResourceId] = []
            if case .removed = change.kind, tghubKeepsFilesOfDeletedMessage(transaction: transaction, message: message) {
                addMessageMediaResourceIdsToRemove(message: message, resourceIds: &originalIds)
            }
            // Media that burnt left "expired" in the chat, which is not saved: its copy learns of the deletion.
            if case .removed = change.kind, message.media.contains(where: { $0 is TelegramMediaExpiredContent }) {
                deletedLater.append(tghubCopyId(message.id))
            }
            guard let kinds = self.savedKinds(change, peer: message.peers[message.id.peerId] ?? transaction.getPeer(message.id.peerId), settings: settings, exceptions: exceptions) else {
                secretResourceIds.append(contentsOf: originalIds)
                continue
            }
            let settings = kinds.settings
            let keptRichText = change.keptAttribute as? RichTextMessageAttribute
            // A placeholder of what is not to be saved stays one.
            let keptMedia = message.media.contains(where: { settings.savesMedia($0, in: kinds.mediaKind) }) ? change.keptMedia : nil
            switch change.kind {
            case .removed:
                copies.append(self.copy(of: message, keptMedia: change.keptMedia, keptRichText: keptRichText, settings: settings, facts: self.deletedFacts(message, opened: opened, at: now)))
                deletedIds.append(tghubCopyId(message.id))
                copiedPeerIds.insert(message.id.peerId)
                if !self.completeLater(message, keptMedia: keptMedia, target: .copy(tghubCopyId(message.id)), originalIds: originalIds) {
                    secretResourceIds.append(contentsOf: originalIds)
                }
            case .replaced where self.isBurning(change):
                copies.append(self.copy(of: message, keptMedia: change.keptMedia, keptRichText: keptRichText, settings: settings, facts: TGHubDeletedMessageAttribute(deletedAt: now, originalNamespace: message.id.namespace, burnt: true, viewed: message.flags.contains(.Incoming), isDeleted: false, noForwards: message.isCopyProtected(), selfDestruct: true)))
                copiedPeerIds.insert(message.id.peerId)
                let _ = self.completeLater(message, keptMedia: keptMedia, target: .copy(tghubCopyId(message.id)))
            case .replaced:
                self.storeVersion(of: message, keptMedia: change.keptMedia, keptRichText: keptRichText, transaction: transaction, settings: settings, replacedAt: now)
                let _ = self.completeLater(message, keptMedia: keptMedia, target: .version(message.id, date: tghubVersionDate(message.attributes, timestamp: message.timestamp), text: message.text))
            }
        }
        if !secretResourceIds.isEmpty {
            let _ = self.postbox.mediaBox.removeCachedResources(Array(Set(secretResourceIds)), force: true).start()
        }
        self.storeCopies(copies, peerIds: copiedPeerIds, transaction: transaction)
        for copyId in deletedLater {
            self.updateFacts(copyId: copyId, transaction: transaction, { $0.adding(burnt: false, viewed: false, isDeleted: true, at: now) })
            tghubSyncSavedCopies(transaction: transaction, ids: [copyId])
        }
        if !deletedIds.isEmpty || !deletedLater.isEmpty {
            let applier = self.syncApplier(transaction: transaction)
            self.readMarks.addUnseenCopies(deletedIds + deletedLater, transaction: transaction, seenElsewhere: { applier?.seenCopies($0) })
        }
    }

    private func openedSelfDestructingMedia(transaction: Transaction) -> Set<MessageId> {
        let stored = transaction.getPreferencesEntry(key: TGHubMessageHistoryKeys.openedSelfDestructing)?.get(TGHubOpenedSelfDestructingMedia.self)?.ids ?? []
        return self.openedIds.with({ $0 }).union(stored)
    }

    /// What is known of a message being deleted: self-destructing media opened before, or whose timer was running, is
    /// burnt; the timer starts when the sender is told.
    private func deletedFacts(_ message: Message, opened: Set<MessageId>, at timestamp: Int32, keptByMe: Bool = false) -> TGHubDeletedMessageAttribute {
        var burnt = false
        var viewed = false
        if message.containsSecretMedia {
            let begin: Int32?
            if let attribute = message.autoclearAttribute {
                begin = attribute.countdownBeginTime
            } else {
                begin = message.autoremoveAttribute?.countdownBeginTime
            }
            let timerStarted = (begin ?? 0) != 0
            burnt = timerStarted || opened.contains(message.id)
            viewed = timerStarted && message.flags.contains(.Incoming)
        }
        var isExpired = false
        if message.id.peerId.namespace == Namespaces.Peer.SecretChat, !message.containsSecretMedia, let attribute = message.autoremoveAttribute, let begin = attribute.countdownBeginTime {
            isExpired = tghubIsExpired(countdownBeginTime: begin, timeout: attribute.timeout, at: timestamp)
        }
        return TGHubDeletedMessageAttribute(deletedAt: timestamp, originalNamespace: message.id.namespace, burnt: burnt, viewed: viewed, isDeleted: true, noForwards: message.isCopyProtected(), selfDestruct: message.containsSecretMedia, keptByMe: keptByMe, isExpired: isExpired)
    }

    /// `completions`: by the id of a copy kept before, what it takes over.
    private func storeCopies(_ copies: [StoreMessage], peerIds: Set<PeerId>, completions: [MessageId: TGHubCopyCompletion] = [:], transaction: Transaction) {
        if copies.isEmpty {
            return
        }
        // The first copy stays, as on Windows and Android: the same message deleted again only adds what was learnt
        // since, and the files copied for it go.
        var added: [StoreMessage] = []
        var addedIds = Set<MessageId>()
        var repeated: [(id: MessageId, copy: StoreMessage)] = []
        for copy in copies {
            guard case let .Id(id) = copy.id else {
                continue
            }
            if addedIds.contains(id) || transaction.messageExists(id: id) {
                repeated.append((id: id, copy: copy))
            } else {
                addedIds.insert(id)
                added.append(copy)
            }
        }
        if !added.isEmpty {
            let _ = transaction.addMessages(added, location: .Random)
        }
        var unused: [StoreMessage] = []
        for (id, copy) in repeated {
            // Another device of mine has saved it first, without its file or with a smaller one, and this one has the file.
            // Or it is kept by me now, and the copy of before has a placeholder: the message may go for everyone with its file.
            // What came with TGHub Sync has a rich message in words; the page takes their place.
            let isKeptByMe = copy.attributes.contains(where: { ($0 as? TGHubDeletedMessageAttribute)?.keptByMe == true })
            let completion = completions[id] ?? []
            if !completion.isEmpty {
                self.complete(id, with: copy, completion, transaction: transaction)
            }
            if completion.contains(.media) {
                // Its files are those of the copy kept before now.
            } else if let richText = tghubRichText(copy.attributes), let current = transaction.getMessage(id), tghubHasOnlyWords(current) {
                transaction.updateMessage(id, update: { current in
                    let attributes = current.attributes.filter { !($0 is TextEntitiesMessageAttribute) } + [richText]
                    return .update(tghubStoreMessage(current, text: copy.text, media: current.media, attributes: attributes))
                })
            } else if let current = transaction.getMessage(id), let facts = current.tghubDeleted, facts.isForeign || current.media.contains(where: { $0.id?.namespace == Namespaces.Media.TGHubSync || (isKeptByMe && $0 is TelegramMediaExpiredContent) }), let media = copy.media.first(where: { !tghubLocalResources($0).isEmpty }), self.fillCopy(id, with: media, transaction: transaction) {
            } else {
                unused.append(copy)
            }
            for attribute in copy.attributes {
                if let facts = attribute as? TGHubDeletedMessageAttribute {
                    self.updateFacts(copyId: id, transaction: transaction, { $0.adding(burnt: facts.burnt, viewed: facts.viewed, isDeleted: facts.isDeleted, at: facts.deletedAt).savedHere(keptByMe: facts.keptByMe) })
                }
            }
        }
        if let applier = self.syncApplier(transaction: transaction) {
            for id in addedIds {
                if let copy = transaction.getMessage(id) {
                    applier.noteOwnFile(of: copy)
                }
            }
        }
        tghubSyncSavedCopies(transaction: transaction, ids: added.compactMap { copy -> MessageId? in
            if case let .Id(id) = copy.id {
                return id
            }
            return nil
        } + repeated.map(\.id))
        self.removeFiles(of: unused)
        transaction.updatePreferencesEntry(key: TGHubMessageHistoryKeys.peers, { entry in
            var peers = Set(entry?.get([Int64].self) ?? [])
            for peerId in peerIds {
                peers.insert(peerId.toInt64())
            }
            return PreferencesEntry(peers.sorted())
        })
    }

    /// Gives the copy kept before what it lacks and `copy`, just made of the same message, has. The files it had go.
    private func complete(_ id: MessageId, with copy: StoreMessage, _ completion: TGHubCopyCompletion, transaction: Transaction) {
        guard let before = transaction.getMessage(id) else {
            return
        }
        var media = before.media
        var attributes = before.attributes
        if completion.contains(.links), let entities = copy.attributes.first(where: { $0 is TextEntitiesMessageAttribute }) {
            attributes = attributes.filter { !($0 is TextEntitiesMessageAttribute) } + [entities]
        }
        if completion.contains(.media) {
            media = copy.media
            let made = copy.attributes.compactMap { $0 as? TGHubDeletedMessageAttribute }.first
            attributes = attributes.map { attribute -> MessageAttribute in
                if let facts = attribute as? TGHubDeletedMessageAttribute {
                    return facts.with(mediaInfo: made?.mediaInfo)
                }
                return attribute
            }
            if let richText = tghubRichText(copy.attributes) {
                attributes = attributes.filter { !($0 is RichTextMessageAttribute) } + [richText.tghubAdding(before.richText)]
            }
        }
        transaction.updateMessage(id, update: { current in
            return .update(tghubStoreMessage(current, media: media, attributes: attributes))
        })
        guard completion.contains(.media), let after = transaction.getMessage(id) else {
            return
        }
        if tghubSyncOwnResource(media) != nil, let shown = before.media.first(where: { !($0 is TelegramMediaWebpage) }), let applier = self.rowsApplier(transaction: transaction), let key = tghubSyncMessageKey(id: before.tghubOriginalId, timestamp: before.timestamp, accountPeerId: self.accountPeerId) {
            applier.ownFileCame(.copy(key), insteadOf: shown)
        }
        let kept = Set(after.tghubFiles.flatMap(tghubLocalResources).map(\.id))
        self.removeResources(before.tghubFiles.flatMap(tghubLocalResources).map(\.id).filter { !kept.contains($0) })
    }

    /// "Delete for everyone, keep for me": copies of these messages, made before they are deleted, whoever wrote them;
    /// downloaded files are copied whatever the media settings say. Returns what may now be deleted for everyone
    /// (`tghubKeepingDeletion`); what has to stay, and why, is in `result`.
    private func keepCopies(of ids: [MessageId], withoutMedia: Bool, isConnected: Bool, result: inout TGHubKeepingResult, transaction: Transaction) -> [MessageId] {
        let settings = transaction.getPreferencesEntry(key: TGHubMessageHistoryKeys.account)?.get(TGHubMessageHistorySettings.self) ?? .default
        let now = self.serverTime
        let opened = self.openedSelfDestructingMedia(transaction: transaction)
        var copies: [StoreMessage] = []
        var peerIds = Set<PeerId>()
        var withoutCopy = Set<MessageId>()
        var copyIds: [MessageId: MessageId] = [:]
        var made: [MessageId: StoreMessage] = [:]
        var unsavedMedia = Set<MessageId>()
        var completions: [MessageId: TGHubCopyCompletion] = [:]
        var unfinished: [(id: MessageId, message: Message, keptMedia: [Media])] = []
        var lastPath: String?
        for id in tghubLiveMessageIds(ids) {
            guard let stored = transaction.getMessage(id) else {
                // Deleted in the meantime, it may have been kept then.
                if id.namespace == Namespaces.Message.Cloud || id.namespace == Namespaces.Message.SecretIncoming || (id.namespace == Namespaces.Message.Local && id.peerId.namespace == Namespaces.Peer.SecretChat) {
                    copyIds[id] = tghubCopyId(id)
                }
                continue
            }
            switch tghubKeepingWay(stored) {
            case .copy:
                break
            case .withoutCopy:
                withoutCopy.insert(id)
                continue
            case .stays:
                continue
            }
            // A message just sent is kept, and deleted, by the id the server has it under.
            let cloudId = sentMessageReferenceId(transaction: transaction, messageId: id)
            let message = cloudId == id ? stored : stored.withUpdatedId(id: cloudId)
            var keptMedia: [Media] = []
            var files: [TGHubCopiedFile] = []
            for media in message.media {
                let kept = self.copyMedia(media)
                files.append(self.copiedFile(of: media, kept: kept))
                if let kept {
                    keptMedia.append(kept)
                }
            }
            let keptRichText = message.richText?.tghubKept { media in
                let kept = self.copyMedia(media)
                files.append(self.copiedFile(of: media, kept: kept))
                return kept
            }
            if message.richText?.tghubPage.tghubHasUnknownParts ?? false {
                files.append(.notHere)
            }
            let copy = self.copy(of: message, keptMedia: keptMedia, keptRichText: keptRichText, settings: settings, facts: self.deletedFacts(message, opened: opened, at: now, keptByMe: true))
            let paths = self.paths(of: copy)
            if !paths.allSatisfy({ tghubFlush(path: $0, toDisk: false) }) {
                files.append(.failed)
            }
            let before = transaction.getMessage(tghubCopyId(cloudId))
            let completion = before.flatMap { self.completion(of: $0, by: copy, links: tghubHiddenLinks(message.attributes), transaction: transaction) }
            let copyCanStand = before == nil || completion != nil
            // The room is looked at after the files were copied: the database needs some as well.
            let hasRoom = tghubHasRoomForKeeping(freeSpace: self.freeSpaceForKeeping)
            let isWholePage = tghubRichText(copy.attributes)?.tghubPage.isComplete ?? true
            if !hasRoom || !isWholePage || !copyCanStand || !tghubIsCompleteEnough(files, withoutMedia: withoutMedia) {
                if !hasRoom {
                    result.lacksRoom = true
                } else if copyCanStand && (isWholePage || !withoutMedia) {
                    unsavedMedia.insert(id)
                    if isWholePage {
                        result.canGoWithoutMedia = true
                    }
                }
                self.removeFiles(of: [copy])
                continue
            }
            copyIds[id] = tghubCopyId(cloudId)
            completions[tghubCopyId(cloudId)] = completion
            lastPath = paths.last ?? lastPath
            copies.append(copy)
            made[id] = copy
            peerIds.insert(id.peerId)
            unfinished.append((id: id, message: message, keptMedia: keptMedia))
        }
        let ready = tghubKeepingDeletion(ids, needsNoCopy: { withoutCopy.contains($0) }, isSaved: { copyIds[$0] != nil })
        if tghubAsksBeforeDeleting(isConnected: isConnected, withoutMedia: withoutMedia, ready: ready.deleted.count, left: ready.left.count) {
            self.removeFiles(of: copies)
            result.unsavedReason = result.lacksRoom ? .noRoom : (unsavedMedia.isEmpty ? .otherCopy : nil)
            result.unsavedMedia = tghubLiveMessageIds(ids)
            result.canGoWithoutMedia = true
            return []
        }
        if let lastPath {
            // The disk writes out all it was given before, not only this file.
            let _ = tghubFlush(path: lastPath, toDisk: true)
        }
        self.storeCopies(copies, peerIds: peerIds, completions: completions, transaction: transaction)
        let deletion = tghubKeepingDeletion(ids, needsNoCopy: { withoutCopy.contains($0) }, isSaved: { id in
            guard let copyId = copyIds[id] else {
                return false
            }
            guard let stored = transaction.getMessage(copyId) else {
                return false
            }
            return made[id].map { !tghubLacksFile(stored.media, of: $0.media) && (stored.richText != nil || tghubRichText($0.attributes) == nil) } ?? true
        })
        // Only now is it certain which are kept.
        let deletedIds = Set(deletion.deleted)
        for item in unfinished where deletedIds.contains(item.id) {
            let _ = self.completeLater(item.message, keptMedia: item.keptMedia, target: .copy(tghubCopyId(item.message.id)))
        }
        result.unsavedMedia = deletion.left.filter { unsavedMedia.contains($0) }
        result.leftCount = deletion.left.count - result.unsavedMedia.count
        return deletion.deleted
    }

    /// Whether the copy kept before can stand for `made`, the copy of the message as it is now, and what it takes over from it
    /// for that. nil if it cannot: the message has another text, link or file, so it was edited since, or its media was erased
    /// from another device. `links`: the message's own.
    private func completion(of before: Message, by made: StoreMessage, links: [MessageTextEntity], transaction: Transaction) -> TGHubCopyCompletion? {
        let richText = tghubRichText(made.attributes)
        if richText != nil && tghubHasOnlyWords(before) {
            // The page takes their place.
            return []
        }
        // A link the text does not show may have been changed since.
        guard before.text == made.text, tghubIsSamePage(before.richText, richText), var result = tghubLinksCompletion(kept: tghubHiddenLinks(before.attributes), now: links, made: tghubHiddenLinks(made.attributes)) else {
            return nil
        }
        if let richText {
            let media = before.richText?.tghubPage.rawMedia ?? [:]
            let hasAll = richText.tghubPage.rawMedia.allSatisfy { id, item in
                return media[id].map { tghubLocalResources(item).isEmpty || self.keptFileSize($0) != nil } ?? false
            }
            if !hasAll {
                result.insert(.media)
            }
            return result
        }
        guard let own = made.media.first(where: { !tghubLocalResources($0).isEmpty }) else {
            return tghubLacksFile(before.media, of: made.media) ? nil : result
        }
        let size = self.keptFileSize(own)
        let isErased = self.isMediaErased(ofCopy: before, transaction: transaction)
        var canTakeOver = false
        for media in before.media {
            if media is TelegramMediaExpiredContent {
                if !isErased {
                    return result
                }
                continue
            }
            if tghubLocalResources(media).isEmpty && type(of: media) != type(of: own) {
                continue
            }
            // A live photo of before without what moves in it, or from another device, which passes on only the photo.
            let isOnlyPhoto = (own as? TelegramMediaImage)?.video != nil && (media as? TelegramMediaImage).map { $0.video == nil } ?? false
            let isSameFile: Bool
            if media.id?.namespace == Namespaces.Media.TGHubSync {
                // From another device: the same file, or a smaller one, which this one takes the place of.
                let shownSize = tghubLocalResources(media).first?.size
                isSameFile = shownSize == nil || shownSize == size || self.smallerServerMedium(before.media, than: own) != nil
            } else {
                let keptSize = self.keptFileSize(media)
                if keptSize == nil && type(of: media) == type(of: own) {
                    // Its file is gone, or never was copied.
                    canTakeOver = true
                    continue
                }
                isSameFile = size != nil && keptSize == size
            }
            if isSameFile && !isOnlyPhoto {
                return result
            }
            if isSameFile {
                canTakeOver = true
            }
        }
        if canTakeOver && !isErased {
            result.insert(.media)
            return result
        }
        return nil
    }

    /// The files of a copy just made that are here.
    private func paths(of copy: StoreMessage) -> [String] {
        return copy.tghubFiles.flatMap(tghubLocalResources).compactMap { self.postbox.mediaBox.completedResourceStoragePath(id: $0.id) }
    }

    /// The size of the file a copy has for this medium; nil when it is not there.
    private func keptFileSize(_ media: Media) -> Int64? {
        guard let resource = (tghubMainResource(media) as? LocalFileMediaResource) ?? tghubLocalResources(media).first else {
            return nil
        }
        return self.postbox.mediaBox.completedResourceStoragePath(id: resource.id).flatMap { MediaBoxContent.contentSize(path: $0) }
    }

    /// Keeps copies of these messages and deletes them for everyone, in one transaction: if the app is closed meanwhile,
    /// the database has both or neither, and no copy stands beside its message, here or, by Sync, on another device. Telegram
    /// sends the deletion from its own queue, also after a restart.
    /// Without a connection (`isConnected`) nothing is deleted while the user has to be asked about some of them.
    func deleteKeepingCopies(of ids: [MessageId], withoutMedia: Bool, isConnected: Bool, stateManager: AccountStateManager, transaction: Transaction) -> TGHubKeepingResult {
        var result = TGHubKeepingResult()
        let deleted = self.keepCopies(of: ids, withoutMedia: withoutMedia, isConnected: isConnected, result: &result, transaction: transaction)
        if !deleted.isEmpty {
            deleteMessagesInteractively(transaction: transaction, stateManager: stateManager, postbox: self.postbox, messageIds: deleted, type: .forEveryone, removeIfPossiblyDelivered: true)
        }
        return result
    }

    /// Self-destructing media (view-once, timed or a secret chat's) not opened yet, in a chat whose deleted messages
    /// and media are kept: opening it does not start its timer (AyuGram's "keep self-destructing media").
    /// Records that kept self-destructing media was opened, so it shows the "burnt" mark (as AyuGram Desktop), and
    /// redraws the message.
    func recordOpenedSelfDestructingMedia(messageId: MessageId, transaction: Transaction) {
        var opened = transaction.getPreferencesEntry(key: TGHubMessageHistoryKeys.openedSelfDestructing)?.get(TGHubOpenedSelfDestructingMedia.self) ?? TGHubOpenedSelfDestructingMedia()
        if opened.ids.contains(messageId) {
            return
        }
        opened.ids.append(messageId)
        if opened.ids.count > TGHubOpenedSelfDestructingMedia.maxCount {
            opened.ids.removeFirst(opened.ids.count - TGHubOpenedSelfDestructingMedia.maxCount)
        }
        transaction.setPreferencesEntry(key: TGHubMessageHistoryKeys.openedSelfDestructing, value: PreferencesEntry(opened))
        let _ = self.openedIds.modify { $0.union([messageId]) }
        // The message itself does not change: written again as it is, so the chat draws the mark.
        transaction.updateMessage(messageId, update: { current in
            return .update(StoreMessage(id: current.id, customStableId: nil, globallyUniqueId: current.globallyUniqueId, groupingKey: current.groupingKey, threadId: current.threadId, timestamp: current.timestamp, flags: StoreMessageFlags(current.flags), tags: current.tags, globalTags: current.globalTags, localTags: current.localTags, forwardInfo: current.forwardInfo.flatMap(StoreMessageForwardInfo.init), authorId: current.author?.id, text: current.text, attributes: current.attributes, media: current.media))
        })
    }

    /// Notes at once that kept self-destructing media is being opened in the normal gallery, which is shown a copy
    /// without its view timer: the gallery leaves sharing (and so forwarding) closed for it.
    public func noteOpeningSelfDestructingMedia(_ id: EngineMessage.Id) {
        let _ = self.openedIds.modify { $0.union([id]) }
    }

    /// Whether this message is self-destructing media opened kept (the gallery's copy no longer says it is).
    public func wasOpenedAsSelfDestructingMedia(_ id: EngineMessage.Id) -> Bool {
        return self.openedIds.with { $0.contains(id) }
    }

    /// Whether self-destructing media was opened and is still kept unburnt: the chat shows it as "burnt".
    public func isOpenedSelfDestructingMedia(_ message: EngineMessage) -> Bool {
        if !self.openedIds.with({ $0.contains(message.id) }) {
            return false
        }
        return self.keepsSelfDestructingMediaUnviewed(message)
    }

    func keepsSelfDestructingMediaUnviewed(messageId: MessageId, transaction: Transaction) -> Bool {
        guard let message = transaction.getMessage(messageId) else {
            return false
        }
        let settings = transaction.getPreferencesEntry(key: TGHubMessageHistoryKeys.account)?.get(TGHubMessageHistorySettings.self) ?? .default
        let exceptions = tghubChatExceptions(transaction.getPreferencesEntry(key: TGHubChatExceptionsKeys.account))
        return self.keepsSelfDestructingMediaUnviewed(message: message, peer: transaction.getPeer(messageId.peerId), settings: settings.forChat(exceptions.exception(messageId.peerId).save))
    }

    /// The same for the message menu, with the settings last seen.
    public func keepsSelfDestructingMediaUnviewed(_ message: EngineMessage) -> Bool {
        let message = message._asMessage()
        return self.keepsSelfDestructingMediaUnviewed(message: message, peer: message.peers[message.id.peerId], settings: self.current.forChat(self.chatExceptions.current.exception(message.id.peerId).save))
    }

    private func keepsSelfDestructingMediaUnviewed(message: Message, peer: Peer?, settings: TGHubMessageHistorySettings) -> Bool {
        guard message.flags.contains(.Incoming), message.containsSecretMedia else {
            return false
        }
        if let attribute = message.autoclearAttribute {
            if let begin = attribute.countdownBeginTime, begin != 0 {
                return false
            }
        } else if let attribute = message.autoremoveAttribute {
            if let begin = attribute.countdownBeginTime, begin != 0 {
                return false
            }
        } else {
            return false
        }
        guard let peer, let kinds = self.chatKinds(peer: peer) else {
            return false
        }
        if kinds.isBot && !settings.saveInBots {
            return false
        }
        // Only "Save deleted" for the chat decides (owner, 2026-12-21): "Save media" plays no part.
        return settings.saveDeleted && settings.deletedIn.contains(kinds.kind.rawValue)
    }

    func chatKinds(peer: Peer) -> (kind: TGHubChatKind, mediaKind: TGHubMediaChatKind, isBot: Bool)? {
        if let user = peer as? TelegramUser {
            return (.privateChats, .privateChats, user.botInfo != nil)
        } else if peer is TelegramSecretChat {
            return (.privateChats, .privateChats, false)
        } else if peer is TelegramGroup {
            return (.groups, .privateGroups, false)
        } else if let channel = peer as? TelegramChannel {
            let isPublic = channel.addressName != nil
            if case .broadcast = channel.info {
                return (.channels, isPublic ? .publicChannels : .privateChannels, false)
            } else {
                return (.groups, isPublic ? .publicGroups : .privateGroups, false)
            }
        }
        return nil
    }

    /// Ordinary messages, mine as well (deleted by the other side or another of my devices): not service messages,
    /// not in Saved Messages. The user's own deletions here never reach the observer
    /// (`Transaction.tghubSetIgnoringMessageChanges`), as in AyuGram.
    func isSaved(message: Message, isBot: Bool, settings: TGHubMessageHistorySettings) -> Bool {
        if message.id.peerId == self.accountPeerId {
            return false
        }
        if isBot && !settings.saveInBots {
            return false
        }
        for media in message.media {
            if media is TelegramMediaAction || media is TelegramMediaExpiredContent {
                return false
            }
        }
        return true
    }

    private func isEdit(previous: Message, text: String, attributes: [MessageAttribute], media: [Media]) -> Bool {
        // `edit_hide`: a change the server marks as not an edit (a link preview, a bot's buttons).
        for attribute in attributes {
            if let attribute = attribute as? EditedMessageAttribute, attribute.isHidden {
                return false
            }
        }
        if previous.text != text {
            return true
        }
        let previousEntities = previous.textEntitiesAttribute?.entities ?? []
        var entities: [MessageTextEntity] = []
        for attribute in attributes {
            if let attribute = attribute as? TextEntitiesMessageAttribute {
                entities = attribute.entities
            }
        }
        if previousEntities != entities {
            return true
        }
        let richText = tghubRichText(attributes)
        if !tghubIsSamePage(previous.richText, richText) {
            return true
        }
        if let richText, !richText.instantPage.isComplete, tghubMayBeEdit(previous: { previous.attributes }, attributes: attributes) {
            // What is here of a long page is the same: the edit is further down.
            return true
        }
        // Media: a new photo or file, not a web page preview refreshed or a poll's votes.
        let previousIds = previous.media.filter { !($0 is TelegramMediaWebpage) && !($0 is TelegramMediaPoll) }.compactMap(\.id)
        let ids = media.filter { !($0 is TelegramMediaWebpage) && !($0 is TelegramMediaPoll) }.compactMap(\.id)
        return previousIds != ids
    }

    private func keptAttributes(_ message: Message, settings: TGHubMessageHistorySettings) -> [MessageAttribute] {
        // Only what shows the message: nothing that starts a timer, a pending action, a counter or a request.
        var result: [MessageAttribute] = []
        for attribute in message.attributes {
            if attribute is TextEntitiesMessageAttribute {
                if settings.saveFormatting {
                    result.append(attribute)
                }
            } else if attribute is ReactionsMessageAttribute {
                if settings.saveReactions {
                    result.append(attribute)
                }
            } else if attribute is EditedMessageAttribute || attribute is ReplyMessageAttribute || attribute is AuthorSignatureMessageAttribute || attribute is ViewCountMessageAttribute {
                result.append(attribute)
            }
        }
        return result
    }

    /// `keptRichText`: the page with copies of its files; without it, as `keptMedia`, none are kept.
    private func copy(of message: Message, keptMedia: [Media]?, keptRichText: RichTextMessageAttribute?, settings: TGHubMessageHistorySettings, facts: TGHubDeletedMessageAttribute) -> StoreMessage {
        var attributes = self.keptAttributes(message, settings: settings)
        if let richText = keptRichText ?? message.richText?.tghubKept(tghubUnkeptMedia) {
            attributes.append(richText)
        }
        let media = keptMedia ?? message.media.compactMap(tghubUnkeptMedia)
        attributes.append(facts.with(mediaInfo: tghubSyncMissingMediaInfo(message: message, keptMedia: media)))
        return StoreMessage(
            id: tghubCopyId(message.id),
            customStableId: nil,
            globallyUniqueId: nil,
            groupingKey: message.groupingKey,
            threadId: message.threadId,
            timestamp: message.timestamp,
            flags: StoreMessageFlags(message.flags).intersection(.Incoming),
            tags: [],
            globalTags: [],
            localTags: [],
            forwardInfo: message.forwardInfo.flatMap { StoreMessageForwardInfo($0) },
            authorId: message.author?.id,
            text: message.text,
            attributes: attributes,
            media: media
        )
    }

    private func storeVersion(of message: Message, keptMedia: [Media]?, keptRichText: RichTextMessageAttribute?, transaction: Transaction, settings: TGHubMessageHistorySettings, replacedAt: Int32) {
        let entryId = tghubVersionsEntryId(message.id)
        var versions = tghubDecodeVersions(transaction.retrieveItemCacheEntry(id: entryId))
        let media = keptMedia ?? message.media.compactMap(tghubUnkeptMedia)
        let entities = settings.saveFormatting ? message.textEntitiesAttribute : nil
        let version = TGHubMessageVersion(text: message.text, entities: entities, richText: keptRichText ?? message.richText?.tghubKept(tghubUnkeptMedia), media: media, date: tghubVersionDate(message.attributes, timestamp: message.timestamp), replacedAt: replacedAt, messageDate: message.timestamp, mediaInfo: tghubSyncMissingMediaInfo(message: message, keptMedia: media))
        if let index = versions.firstIndex(where: { $0.date == version.date && $0.text == version.text }) {
            // Another device of mine has seen the edit before this one, and Sync has brought its version already.
            let known = versions[index]
            let unused: [Media]
            let applier = self.rowsApplier(transaction: transaction)
            let target = applier?.key(of: known, id: message.id).map { TGHubSyncTarget.version($0) }
            var keepsKnown = !known.isForeign
            if known.media.contains(where: { $0.id?.namespace == Namespaces.Media.TGHubSync }) {
                // It shows the server's file: the larger one stays.
                keepsKnown = !media.contains(where: { self.smallerServerMedium(known.media, than: $0) != nil })
            }
            if let applier, let target, applier.isMediaErased(target) {
                keepsKnown = true
            }
            if version.richText != nil && known.richText == nil {
                // Nothing but a page tells what a rich message was.
                unused = known.media
                versions[index] = version.with(hiding: known.hiding)
            } else if keepsKnown || media.isEmpty || media.contains(where: { $0 is TelegramMediaExpiredContent }) {
                unused = (keptMedia ?? []) + (keptRichText.map { Array($0.tghubPage.rawMedia.values) } ?? [])
                versions[index] = known.savedHere()
            } else {
                unused = known.media
                versions[index] = version.with(hiding: known.hiding)
                if let applier, let target, let shown = known.media.first, tghubSyncOwnResource(media) != nil {
                    applier.ownFileCame(target, insteadOf: shown)
                }
            }
            self.removeResources(unused.flatMap(tghubLocalResources).map(\.id))
        } else {
            versions.append(version)
        }
        transaction.putItemCacheEntry(id: entryId, entry: tghubEncodeVersions(versions))
        self.indexVersions(of: message.id, transaction: transaction)
        if let applier = self.syncApplier(transaction: transaction), let stored = versions.first(where: { $0.date == version.date && $0.text == version.text }), tghubSyncOwnResource(stored.media) != nil, let key = applier.key(of: stored, id: message.id) {
            applier.noteOwnFile(.version(key))
        }
        tghubSyncSavedVersions(transaction: transaction, id: message.id)
    }

    // MARK: - Media

    /// A copy of a resource already downloaded, under a new local resource; nil when it is not here or could not be copied.
    private func copyResource(_ resource: TelegramMediaResource) -> TelegramMediaResource? {
        let mediaBox = self.postbox.mediaBox
        guard let path = mediaBox.completedResourceStoragePath(id: resource.id) else {
            return nil
        }
        let size = fileSize(path)
        let copy = LocalFileMediaResource(fileId: Int64.random(in: 1 ... Int64.max), size: resource.size)
        mediaBox.copyResourceData(from: resource.id, to: copy.id, synchronous: true)
        // The copying does not tell of an error, such as a full disk.
        if !tghubIsWholeCopy(mediaBox.completedResourceStoragePath(id: copy.id).flatMap { fileSize($0) }, of: size) {
            self.removeResources([copy.id])
            return nil
        }
        return copy
    }

    /// What became of the file of `media` in `kept`, what `copyMedia` has just made of it.
    private func copiedFile(of media: Media, kept: Media?) -> TGHubCopiedFile {
        if !tghubIsKnown(media) {
            return .notHere
        }
        if media is TelegramMediaPaidContent {
            return kept.map { !tghubLocalResources($0).isEmpty } ?? false ? .copied : .notHere
        }
        if let poll = media as? TelegramMediaPoll {
            return poll.attachedMedia != nil || poll.results.solution?.media != nil || poll.options.contains(where: { $0.media != nil }) ? .notHere : .copied
        }
        if let game = media as? TelegramMediaGame {
            return game.image != nil || game.file != nil ? .notHere : .copied
        }
        if let invoice = media as? TelegramMediaInvoice {
            return invoice.photo != nil || invoice.extendedMedia != nil ? .notHere : .copied
        }
        if let video = (media as? TelegramMediaImage)?.video, let image = kept as? TelegramMediaImage, image.video == nil {
            // The photo is kept, but not what moves in it.
            return self.postbox.mediaBox.completedResourceStoragePath(id: video.resource.id) != nil ? .failed : .notHere
        }
        if let file = kept as? TelegramMediaFile, file.resource is SecretFileMediaResource {
            return .notHere
        }
        if !(kept is TelegramMediaExpiredContent) || media is TelegramMediaExpiredContent {
            return .copied
        }
        if let image = media as? TelegramMediaImage {
            return self.isHere(image) ? .failed : .notHere
        }
        if let file = media as? TelegramMediaFile {
            return self.postbox.mediaBox.completedResourceStoragePath(id: file.resource.id) != nil ? .failed : .notHere
        }
        return .notHere
    }

    /// Whether the photo is here, not only a preview of it.
    private func isHere(_ image: TelegramMediaImage) -> Bool {
        return tghubWholeRepresentations(of: image, among: image.representations).contains(where: { self.postbox.mediaBox.completedResourceStoragePath(id: $0.resource.id) != nil })
    }

    /// nil when its file was not downloaded.
    private func copyRepresentation(_ representation: TelegramMediaImageRepresentation) -> TelegramMediaImageRepresentation? {
        guard let resource = self.copyResource(representation.resource) else {
            return nil
        }
        return TelegramMediaImageRepresentation(dimensions: representation.dimensions, resource: resource, progressiveSizes: [], immediateThumbnailData: representation.immediateThumbnailData, hasVideo: representation.hasVideo, isPersonal: representation.isPersonal, typeHint: representation.typeHint)
    }

    /// The media with its downloaded files copied, under a new local id so that no shared media record holds the old
    /// files. Nothing of a copy points at the server: a photo or file that was not downloaded becomes the "expired"
    /// placeholder, and a link preview goes (the link stays in the text). Stickers and custom emoji are shared sets,
    /// fetched by Telegram as everywhere: they stay as they are.
    func copyMedia(_ media: Media) -> Media? {
        if media is TelegramMediaWebpage {
            return nil
        } else if let image = media as? TelegramMediaImage {
            // With only a preview here it is not the photo: a placeholder, not a small picture taken for the whole.
            guard self.isHere(image), let copy = self.copyPhoto(image) else {
                return tghubExpiredPlaceholder(image)
            }
            if tghubWholeRepresentations(of: image, among: copy.representations).isEmpty {
                self.removeResources(tghubLocalResources(copy).map(\.id))
                return tghubExpiredPlaceholder(image)
            }
            return copy
        } else if let file = media as? TelegramMediaFile {
            // One sent as a file of a secret chat is in no set, and its file goes with the message.
            // Not here, it keeps its resource, with a preview of its own: the message's goes with the message.
            let isSticker = file.isSticker || file.isAnimatedSticker || file.isVideoSticker || file.isCustomEmoji
            if isSticker && !(file.resource is SecretFileMediaResource) {
                return file
            }
            let resource: TelegramMediaResource
            if isSticker && self.postbox.mediaBox.completedResourceStoragePath(id: file.resource.id) == nil {
                resource = file.resource
            } else if let copied = self.copyResource(file.resource) {
                resource = copied
            } else {
                return tghubExpiredPlaceholder(file)
            }
            let videoCover = file.videoCover.flatMap(self.copyPhoto)
            return TelegramMediaFile(fileId: MediaId(namespace: Namespaces.Media.LocalFile, id: Int64.random(in: 1 ... Int64.max)), partialReference: nil, resource: resource, previewRepresentations: file.previewRepresentations.compactMap(self.copyRepresentation), videoThumbnails: [], videoCover: videoCover, immediateThumbnailData: file.immediateThumbnailData, mimeType: file.mimeType, size: file.size, attributes: file.attributes, alternativeRepresentations: [])
        }
        if let paid = media as? TelegramMediaPaidContent {
            if let copy = self.copyPaidMedia(paid) {
                return copy
            }
            // One just sent from here still has the files it was sent with: they are not the copy's.
            return tghubLocalResources(paid).isEmpty ? paid : tghubExpiredPlaceholder(paid)
        }
        return media
    }

    /// Paid media that is paid for; nil if some of it is not here: then it stays as it is.
    private func copyPaidMedia(_ paid: TelegramMediaPaidContent) -> TelegramMediaPaidContent? {
        let media = tghubPaidMedia(paid)
        let kept = media.count == paid.extendedMedia.count ? media.compactMap { self.copyMedia($0) } : []
        if kept.isEmpty || kept.count < media.count || kept.contains(where: { $0 is TelegramMediaExpiredContent }) {
            self.removeResources(kept.flatMap(tghubLocalResources).map(\.id))
            return nil
        }
        return paid.withUpdatedExtendedMedia(kept.map { .full(media: $0) })
    }

    /// A photo, or a video's cover, with those of its representations that are here; nil when none is.
    private func copyPhoto(_ image: TelegramMediaImage) -> TelegramMediaImage? {
        let representations = image.representations.compactMap(self.copyRepresentation)
        if representations.isEmpty {
            return nil
        }
        // What moves in a live photo; without its file it is a photo.
        let video = image.video.flatMap { self.copyMedia($0) as? TelegramMediaFile }
        return TelegramMediaImage(imageId: MediaId(namespace: Namespaces.Media.LocalImage, id: Int64.random(in: 1 ... Int64.max)), representations: representations, videoRepresentations: [], immediateThumbnailData: image.immediateThumbnailData, reference: nil, partialReference: nil, flags: image.flags, video: video)
    }
}

public extension TelegramEngine.Messages {
    /// TGHub: "Mark as viewed": opens the self-destructing media for real: its timer starts and the sender learns it.
    func tghubMarkMessageContentAsViewed(messageId: EngineMessage.Id) -> Signal<Void, NoError> {
        return _internal_markMessageContentAsConsumedInteractively(postbox: self.account.postbox, messageId: messageId, tghubHidesListen: false)
    }
}
