import Foundation

// TGHub Sync: the records the devices of an account exchange, as the core defines them (core/src/record.rs of
// tghub-sync-core). The order of the fields is the format. What a client puts in a record and what it makes of one is
// in TGHubSyncTranslator.swift.

struct TGHubSyncPeer: Hashable, TGHubSyncCodable {
    enum Kind: UInt64 {
        case user = 0
        case group = 1
        case channel = 2
    }

    let kind: Kind
    let id: UInt64

    init(kind: Kind, id: UInt64) {
        self.kind = kind
        self.id = id
    }

    init(from reader: TGHubSyncReader) throws {
        try reader.structure(2)
        guard let kind = Kind(rawValue: try reader.uint()) else {
            throw TGHubSyncCodingError.malformed
        }
        self.kind = kind
        self.id = try reader.uint()
    }

    func write(to writer: TGHubSyncWriter) {
        writer.array(2)
        writer.uint(self.kind.rawValue)
        writer.uint(self.id)
    }
}

/// A message of a chat by the date Telegram gave it and its server id.
struct TGHubSyncMessageId: Hashable, Comparable, TGHubSyncCodable {
    let date: UInt32
    let id: UInt32

    init(date: UInt32, id: UInt32) {
        self.date = date
        self.id = id
    }

    init(from reader: TGHubSyncReader) throws {
        try reader.structure(2)
        self.date = try reader.uint32()
        self.id = try reader.uint32()
    }

    func write(to writer: TGHubSyncWriter) {
        writer.array(2)
        writer.uint(self.date)
        writer.uint(self.id)
    }

    static func <(lhs: TGHubSyncMessageId, rhs: TGHubSyncMessageId) -> Bool {
        if lhs.date != rhs.date {
            return lhs.date < rhs.date
        }
        return lhs.id < rhs.id
    }
}

struct TGHubSyncMessageKey: Hashable, TGHubSyncCodable {
    let peer: TGHubSyncPeer
    let date: UInt32
    let id: UInt32

    init(peer: TGHubSyncPeer, date: UInt32, id: UInt32) {
        self.peer = peer
        self.date = date
        self.id = id
    }

    init(from reader: TGHubSyncReader) throws {
        try reader.structure(3)
        self.peer = try reader.value(TGHubSyncPeer.self)
        self.date = try reader.uint32()
        self.id = try reader.uint32()
    }

    func write(to writer: TGHubSyncWriter) {
        writer.array(3)
        writer.value(self.peer)
        writer.uint(self.date)
        writer.uint(self.id)
    }

    var within: TGHubSyncMessageId {
        return TGHubSyncMessageId(date: self.date, id: self.id)
    }
}

/// A replaced version: its own date and the first 16 bytes of the SHA-256 of its text.
struct TGHubSyncVersionKey: Hashable, TGHubSyncCodable {
    let message: TGHubSyncMessageKey
    let date: UInt32
    let text: Data

    init(message: TGHubSyncMessageKey, date: UInt32, text: Data) {
        self.message = message
        self.date = date
        self.text = text
    }

    init(from reader: TGHubSyncReader) throws {
        try reader.structure(3)
        self.message = try reader.value(TGHubSyncMessageKey.self)
        self.date = try reader.uint32()
        self.text = try reader.byteString(count: 16)
    }

    func write(to writer: TGHubSyncWriter) {
        writer.array(3)
        writer.value(self.message)
        writer.uint(self.date)
        writer.bytes(self.text)
    }

    /// The order of the core, for versions of one chat.
    static func precedes(_ lhs: TGHubSyncVersionKey, _ rhs: TGHubSyncVersionKey) -> Bool {
        if lhs.message.within != rhs.message.within {
            return lhs.message.within < rhs.message.within
        }
        if lhs.date != rhs.date {
            return lhs.date < rhs.date
        }
        return lhs.text.lexicographicallyPrecedes(rhs.text)
    }
}

struct TGHubSyncEntity: TGHubSyncCodable {
    enum Kind: UInt64 {
        case mention = 1
        case hashtag = 2
        case botCommand = 3
        case url = 4
        case email = 5
        case bold = 6
        case italic = 7
        case code = 8
        /// `text`: the language.
        case pre = 9
        /// `text`: the address.
        case textUrl = 10
        /// `id`: the user.
        case mentionName = 11
        case phone = 12
        case strike = 13
        /// `id`: 1 if collapsed.
        case blockquote = 14
        case underline = 15
        case bankCard = 16
        case spoiler = 17
        /// `id`: the document.
        case customEmoji = 18
        /// `id`: the date, `text`: Telegram's format flags as a number.
        case formattedDate = 19
        case tonAddress = 20
        case cashtag = 21
    }

    let offset: UInt32
    let length: UInt32
    let kind: Kind
    let id: UInt64?
    let text: String?

    init(offset: UInt32, length: UInt32, kind: Kind, id: UInt64? = nil, text: String? = nil) {
        self.offset = offset
        self.length = length
        self.kind = kind
        self.id = id
        self.text = text
    }

    init(from reader: TGHubSyncReader) throws {
        try reader.structure(5)
        self.offset = try reader.uint32()
        self.length = try reader.uint32()
        guard let kind = Kind(rawValue: try reader.uint()) else {
            throw TGHubSyncCodingError.malformed
        }
        self.kind = kind
        self.id = try reader.optionalUInt()
        self.text = try reader.optionalText()
    }

    func write(to writer: TGHubSyncWriter) {
        writer.array(5)
        writer.uint(self.offset)
        writer.uint(self.length)
        writer.uint(self.kind.rawValue)
        writer.optionalUInt(self.id)
        writer.optionalText(self.text)
    }

    /// Whether `lhs` comes before `rhs` in a text; false both ways means they are the same.
    static func precedes(_ lhs: TGHubSyncEntity, _ rhs: TGHubSyncEntity) -> Bool {
        if lhs.offset != rhs.offset {
            return lhs.offset < rhs.offset
        }
        if lhs.length != rhs.length {
            return lhs.length < rhs.length
        }
        if lhs.kind != rhs.kind {
            return lhs.kind.rawValue < rhs.kind.rawValue
        }
        if lhs.id != rhs.id {
            guard let lhsId = lhs.id else {
                return true
            }
            guard let rhsId = rhs.id else {
                return false
            }
            return lhsId < rhsId
        }
        guard let rhsText = rhs.text else {
            return false
        }
        guard let lhsText = lhs.text else {
            return true
        }
        return tghubSyncPrecedes(lhsText, rhsText)
    }
}

struct TGHubSyncText: TGHubSyncCodable {
    let text: String
    let entities: [TGHubSyncEntity]

    /// Drops entities that do not fit the text and puts the rest in the order of the core, each once.
    init(text: String, entities: [TGHubSyncEntity]) {
        let length = UInt64(text.utf16.count)
        let fitting = entities.filter { entity in
            return entity.length > 0 && UInt64(entity.offset) + UInt64(entity.length) <= length
        }
        var result: [TGHubSyncEntity] = []
        for entity in fitting.sorted(by: { TGHubSyncEntity.precedes($0, $1) }) {
            if let last = result.last, !TGHubSyncEntity.precedes(last, entity) {
                continue
            }
            result.append(entity)
        }
        self.text = text
        self.entities = result
    }

    init(from reader: TGHubSyncReader) throws {
        try reader.structure(2)
        self.text = try reader.text()
        self.entities = try reader.list(TGHubSyncEntity.self)
    }

    func write(to writer: TGHubSyncWriter) {
        writer.array(2)
        writer.text(self.text)
        writer.list(self.entities)
    }
}

struct TGHubSyncReply: TGHubSyncCodable {
    let peer: TGHubSyncPeer?
    let id: UInt32?
    let quote: TGHubSyncText?

    init(peer: TGHubSyncPeer?, id: UInt32?, quote: TGHubSyncText?) {
        self.peer = peer
        self.id = id
        self.quote = quote
    }

    init(from reader: TGHubSyncReader) throws {
        try reader.structure(3)
        self.peer = try reader.optional(TGHubSyncPeer.self)
        self.id = try reader.optionalUInt32()
        self.quote = try reader.optional(TGHubSyncText.self)
    }

    func write(to writer: TGHubSyncWriter) {
        writer.array(3)
        writer.optional(self.peer)
        writer.optionalUInt(self.id)
        writer.optional(self.quote)
    }
}

struct TGHubSyncForward: TGHubSyncCodable {
    let from: TGHubSyncPeer?
    /// The name of a sender who hides the account.
    let name: String?
    let date: UInt32
    let id: UInt32?
    let author: String?

    init(from: TGHubSyncPeer?, name: String?, date: UInt32, id: UInt32?, author: String?) {
        self.from = from
        self.name = name
        self.date = date
        self.id = id
        self.author = author
    }

    init(from reader: TGHubSyncReader) throws {
        try reader.structure(5)
        self.from = try reader.optional(TGHubSyncPeer.self)
        self.name = try reader.optionalText()
        self.date = try reader.uint32()
        self.id = try reader.optionalUInt32()
        self.author = try reader.optionalText()
    }

    func write(to writer: TGHubSyncWriter) {
        writer.array(5)
        writer.optional(self.from)
        writer.optionalText(self.name)
        writer.uint(self.date)
        writer.optionalUInt(self.id)
        writer.optionalText(self.author)
    }
}

struct TGHubSyncReaction: TGHubSyncCodable {
    enum Kind {
        case emoji(String)
        case custom(UInt64)
        case star(Bool)
    }

    let kind: Kind
    let count: UInt32

    init(kind: Kind, count: UInt32) {
        self.kind = kind
        self.count = count
    }

    init(from reader: TGHubSyncReader) throws {
        try reader.structure(2)
        switch try reader.variant() {
        case 0:
            self.kind = .emoji(try reader.text())
        case 1:
            self.kind = .custom(try reader.uint())
        case 2:
            self.kind = .star(try reader.bool())
        default:
            throw TGHubSyncCodingError.malformed
        }
        self.count = try reader.uint32()
    }

    func write(to writer: TGHubSyncWriter) {
        writer.array(2)
        switch self.kind {
        case let .emoji(value):
            writer.variant(0)
            writer.text(value)
        case let .custom(value):
            writer.variant(1)
            writer.uint(value)
        case let .star(value):
            writer.variant(2)
            writer.bool(value)
        }
        writer.uint(self.count)
    }
}

enum TGHubSyncMediaKind: UInt64, CaseIterable, TGHubSyncCodable {
    case photo = 0
    case video = 1
    case round = 2
    case file = 3
    case voice = 4
    case music = 5
    case gif = 6
    case sticker = 7

    init(from reader: TGHubSyncReader) throws {
        guard let value = TGHubSyncMediaKind(rawValue: try reader.uint()) else {
            throw TGHubSyncCodingError.malformed
        }
        self = value
    }

    func write(to writer: TGHubSyncWriter) {
        writer.uint(self.rawValue)
    }
}

/// What is known of a file without the file.
struct TGHubSyncMedia: TGHubSyncCodable {
    /// Longest `preview` and `waveform`.
    static let maxPreview = 2048

    let kind: TGHubSyncMediaKind
    let size: UInt64
    let name: String?
    let mime: String?
    let width: UInt32?
    let height: UInt32?
    let durationMs: UInt64?
    let title: String?
    let performer: String?
    let spoiler: Bool
    /// The tiny picture that comes inside Telegram's messages, as it came.
    let preview: Data?
    /// Of a voice message, as it came.
    let waveform: Data?

    init(kind: TGHubSyncMediaKind, size: UInt64, name: String? = nil, mime: String? = nil, width: UInt32? = nil, height: UInt32? = nil, durationMs: UInt64? = nil, title: String? = nil, performer: String? = nil, spoiler: Bool = false, preview: Data? = nil, waveform: Data? = nil) {
        self.kind = kind
        self.size = size
        self.name = name
        self.mime = mime
        self.width = width
        self.height = height
        self.durationMs = durationMs
        self.title = title
        self.performer = performer
        self.spoiler = spoiler
        self.preview = preview.flatMap { $0.count <= TGHubSyncMedia.maxPreview ? $0 : nil }
        self.waveform = waveform.flatMap { $0.count <= TGHubSyncMedia.maxPreview ? $0 : nil }
    }

    init(from reader: TGHubSyncReader) throws {
        try reader.structure(12)
        self.kind = try reader.value(TGHubSyncMediaKind.self)
        self.size = try reader.uint()
        self.name = try reader.optionalText()
        self.mime = try reader.optionalText()
        self.width = try reader.optionalUInt32()
        self.height = try reader.optionalUInt32()
        self.durationMs = try reader.optionalUInt()
        self.title = try reader.optionalText()
        self.performer = try reader.optionalText()
        self.spoiler = try reader.bool()
        self.preview = try reader.optionalBytes()
        self.waveform = try reader.optionalBytes()
    }

    func write(to writer: TGHubSyncWriter) {
        writer.array(12)
        writer.value(self.kind)
        writer.uint(self.size)
        writer.optionalText(self.name)
        writer.optionalText(self.mime)
        writer.optionalUInt(self.width)
        writer.optionalUInt(self.height)
        writer.optionalUInt(self.durationMs)
        writer.optionalText(self.title)
        writer.optionalText(self.performer)
        writer.bool(self.spoiler)
        writer.optionalBytes(self.preview)
        writer.optionalBytes(self.waveform)
    }
}

/// The message as it was.
struct TGHubSyncContent: TGHubSyncCodable {
    var from: TGHubSyncPeer?
    var edited: UInt32?
    var topic: UInt32?
    var group: UInt64?
    var author: String?
    var viaBot: UInt64?
    var text: TGHubSyncText
    /// A poll, place, contact and the like in words.
    var described: String?
    var media: TGHubSyncMedia?
    var reply: TGHubSyncReply?
    var forward: TGHubSyncForward?
    var views: UInt32?
    var reactions: [TGHubSyncReaction]

    init(text: TGHubSyncText) {
        self.text = text
        self.reactions = []
    }

    init(from reader: TGHubSyncReader) throws {
        try reader.structure(13)
        self.from = try reader.optional(TGHubSyncPeer.self)
        self.edited = try reader.optionalUInt32()
        self.topic = try reader.optionalUInt32()
        self.group = try reader.optionalUInt()
        self.author = try reader.optionalText()
        self.viaBot = try reader.optionalUInt()
        self.text = try reader.value(TGHubSyncText.self)
        self.described = try reader.optionalText()
        self.media = try reader.optional(TGHubSyncMedia.self)
        self.reply = try reader.optional(TGHubSyncReply.self)
        self.forward = try reader.optional(TGHubSyncForward.self)
        self.views = try reader.optionalUInt32()
        self.reactions = try reader.list(TGHubSyncReaction.self)
    }

    func write(to writer: TGHubSyncWriter) {
        writer.array(13)
        writer.optional(self.from)
        writer.optionalUInt(self.edited)
        writer.optionalUInt(self.topic)
        writer.optionalUInt(self.group)
        writer.optionalText(self.author)
        writer.optionalUInt(self.viaBot)
        writer.value(self.text)
        writer.optionalText(self.described)
        writer.optional(self.media)
        writer.optional(self.reply)
        writer.optional(self.forward)
        writer.optionalUInt(self.views)
        writer.list(self.reactions)
    }
}

/// The facts about a copy. Once any device has seen one, it stays.
struct TGHubSyncCopyFlags: OptionSet {
    let rawValue: UInt32

    static let deleted = TGHubSyncCopyFlags(rawValue: 1)
    static let burned = TGHubSyncCopyFlags(rawValue: 2)
    static let viewed = TGHubSyncCopyFlags(rawValue: 4)
    static let keptByMe = TGHubSyncCopyFlags(rawValue: 8)
    static let noForwards = TGHubSyncCopyFlags(rawValue: 16)
    static let selfDestruct = TGHubSyncCopyFlags(rawValue: 32)
    static let outgoing = TGHubSyncCopyFlags(rawValue: 64)
    static let post = TGHubSyncCopyFlags(rawValue: 128)
}

struct TGHubSyncCopy: TGHubSyncCodable {
    let key: TGHubSyncMessageKey
    let captured: UInt32
    let flags: TGHubSyncCopyFlags
    let content: TGHubSyncContent

    init(key: TGHubSyncMessageKey, captured: UInt32, flags: TGHubSyncCopyFlags, content: TGHubSyncContent) {
        self.key = key
        self.captured = captured
        self.flags = flags
        self.content = content
    }

    init(from reader: TGHubSyncReader) throws {
        try reader.structure(4)
        self.key = try reader.value(TGHubSyncMessageKey.self)
        self.captured = try reader.uint32()
        self.flags = TGHubSyncCopyFlags(rawValue: try reader.uint32())
        self.content = try reader.value(TGHubSyncContent.self)
    }

    func write(to writer: TGHubSyncWriter) {
        writer.array(4)
        writer.value(self.key)
        writer.uint(self.captured)
        writer.uint(self.flags.rawValue)
        writer.value(self.content)
    }
}

struct TGHubSyncVersion: TGHubSyncCodable {
    let message: TGHubSyncMessageKey
    /// The date of this version, not of the edit that replaced it.
    let date: UInt32
    /// When the edit was noticed.
    let captured: UInt32
    let text: TGHubSyncText
    let media: TGHubSyncMedia?

    init(message: TGHubSyncMessageKey, date: UInt32, captured: UInt32, text: TGHubSyncText, media: TGHubSyncMedia?) {
        self.message = message
        self.date = date
        self.captured = captured
        self.text = text
        self.media = media
    }

    init(from reader: TGHubSyncReader) throws {
        try reader.structure(5)
        self.message = try reader.value(TGHubSyncMessageKey.self)
        self.date = try reader.uint32()
        self.captured = try reader.uint32()
        self.text = try reader.value(TGHubSyncText.self)
        self.media = try reader.optional(TGHubSyncMedia.self)
    }

    func write(to writer: TGHubSyncWriter) {
        writer.array(5)
        writer.value(self.message)
        writer.uint(self.date)
        writer.uint(self.captured)
        writer.value(self.text)
        writer.optional(self.media)
    }
}

struct TGHubSyncEraseMessages: TGHubSyncCodable {
    /// So many ids stay below the longest record that removes something.
    static let maxCount = 200

    let peer: TGHubSyncPeer
    /// Sorted, each once.
    let ids: [TGHubSyncMessageId]
    let until: UInt32?

    init(peer: TGHubSyncPeer, ids: [TGHubSyncMessageId], until: UInt32?) {
        self.peer = peer
        self.ids = Set(ids).sorted()
        self.until = until
    }

    init(from reader: TGHubSyncReader) throws {
        try reader.structure(3)
        self.peer = try reader.value(TGHubSyncPeer.self)
        self.ids = try reader.list(TGHubSyncMessageId.self)
        self.until = try reader.optionalUInt32()
    }

    func write(to writer: TGHubSyncWriter) {
        writer.array(3)
        writer.value(self.peer)
        writer.list(self.ids)
        writer.optionalUInt(self.until)
    }
}

struct TGHubSyncEraseVersions: TGHubSyncCodable {
    static let maxCount = 40

    let peer: TGHubSyncPeer
    /// Sorted, each once.
    let keys: [TGHubSyncVersionKey]
    let until: UInt32?

    init(peer: TGHubSyncPeer, keys: [TGHubSyncVersionKey], until: UInt32?) {
        self.peer = peer
        self.keys = Set(keys).sorted(by: { TGHubSyncVersionKey.precedes($0, $1) })
        self.until = until
    }

    init(from reader: TGHubSyncReader) throws {
        try reader.structure(3)
        self.peer = try reader.value(TGHubSyncPeer.self)
        self.keys = try reader.list(TGHubSyncVersionKey.self)
        self.until = try reader.optionalUInt32()
    }

    func write(to writer: TGHubSyncWriter) {
        writer.array(3)
        writer.value(self.peer)
        writer.list(self.keys)
        writer.optionalUInt(self.until)
    }
}

struct TGHubSyncEraseMedia: TGHubSyncCodable {
    let peer: TGHubSyncPeer
    /// Sorted, each once.
    let ids: [TGHubSyncMessageId]
    /// Sorted, each once. Of these all media of the chat saved up to `until`, whatever `ids` names. Never in events.
    let kinds: [TGHubSyncMediaKind]
    /// Of the messages in `ids` only what was saved up to then; nil: all their media, also what is saved later, as in
    /// everything erased before there were times.
    let until: UInt32?

    init(peer: TGHubSyncPeer, ids: [TGHubSyncMessageId], kinds: [TGHubSyncMediaKind], until: UInt32?) {
        self.peer = peer
        self.ids = Set(ids).sorted()
        self.kinds = Set(kinds).sorted(by: { $0.rawValue < $1.rawValue })
        self.until = until
    }

    init(from reader: TGHubSyncReader) throws {
        try reader.structure(4)
        self.peer = try reader.value(TGHubSyncPeer.self)
        self.ids = try reader.list(TGHubSyncMessageId.self)
        self.kinds = try reader.list(TGHubSyncMediaKind.self)
        self.until = try reader.optionalUInt32()
    }

    func write(to writer: TGHubSyncWriter) {
        writer.array(4)
        writer.value(self.peer)
        writer.list(self.ids)
        writer.list(self.kinds)
        writer.optionalUInt(self.until)
    }
}

/// I cleared or left the chat: the other devices must not take what vanished for deleted messages.
struct TGHubSyncOwnClear: TGHubSyncCodable {
    let peer: TGHubSyncPeer
    let last: TGHubSyncMessageId
    let at: UInt32

    init(peer: TGHubSyncPeer, last: TGHubSyncMessageId, at: UInt32) {
        self.peer = peer
        self.last = last
        self.at = at
    }

    init(from reader: TGHubSyncReader) throws {
        try reader.structure(3)
        self.peer = try reader.value(TGHubSyncPeer.self)
        self.last = try reader.value(TGHubSyncMessageId.self)
        self.at = try reader.uint32()
    }

    func write(to writer: TGHubSyncWriter) {
        writer.array(3)
        writer.value(self.peer)
        writer.value(self.last)
        writer.uint(self.at)
    }
}

struct TGHubSyncSeen: TGHubSyncCodable {
    let peer: TGHubSyncPeer
    /// The topic, or the post the comments are of.
    let root: UInt32?
    let last: TGHubSyncMessageId

    init(peer: TGHubSyncPeer, root: UInt32?, last: TGHubSyncMessageId) {
        self.peer = peer
        self.root = root
        self.last = last
    }

    init(from reader: TGHubSyncReader) throws {
        try reader.structure(3)
        self.peer = try reader.value(TGHubSyncPeer.self)
        self.root = try reader.optionalUInt32()
        self.last = try reader.value(TGHubSyncMessageId.self)
    }

    func write(to writer: TGHubSyncWriter) {
        writer.array(3)
        writer.value(self.peer)
        writer.optionalUInt(self.root)
        writer.value(self.last)
    }
}

/// Whose media a file is.
enum TGHubSyncTarget: Hashable, TGHubSyncCodable {
    case copy(TGHubSyncMessageKey)
    case version(TGHubSyncVersionKey)

    init(from reader: TGHubSyncReader) throws {
        switch try reader.variant() {
        case 0:
            self = .copy(try reader.value(TGHubSyncMessageKey.self))
        case 1:
            self = .version(try reader.value(TGHubSyncVersionKey.self))
        default:
            throw TGHubSyncCodingError.malformed
        }
    }

    func write(to writer: TGHubSyncWriter) {
        switch self {
        case let .copy(key):
            writer.variant(0)
            writer.value(key)
        case let .version(key):
            writer.variant(1)
            writer.value(key)
        }
    }

    var message: TGHubSyncMessageKey {
        switch self {
        case let .copy(key):
            return key
        case let .version(key):
            return key.message
        }
    }
}

/// The file of a message's media is on the server.
struct TGHubSyncFile: Equatable, TGHubSyncCodable {
    let target: TGHubSyncTarget
    let blob: Data
    let size: UInt64
    let content: Data

    init(target: TGHubSyncTarget, blob: Data, size: UInt64, content: Data) {
        self.target = target
        self.blob = blob
        self.size = size
        self.content = content
    }

    init(from reader: TGHubSyncReader) throws {
        try reader.structure(4)
        self.target = try reader.value(TGHubSyncTarget.self)
        self.blob = try reader.byteString(count: 16)
        self.size = try reader.uint()
        self.content = try reader.byteString(count: 32)
    }

    func write(to writer: TGHubSyncWriter) {
        writer.array(4)
        writer.value(self.target)
        writer.bytes(self.blob)
        writer.uint(self.size)
        writer.bytes(self.content)
    }
}

enum TGHubSyncBody: TGHubSyncCodable {
    case copy(TGHubSyncCopy)
    case version(TGHubSyncVersion)
    case eraseMessages(TGHubSyncEraseMessages)
    case eraseVersions(TGHubSyncEraseVersions)
    case eraseMedia(TGHubSyncEraseMedia)
    case ownClear(TGHubSyncOwnClear)
    case seen(TGHubSyncSeen)
    case file(TGHubSyncFile)
    /// The files with these ids are not on the server any more.
    case evict([Data])
    /// A kind the core keeps to itself (a change of a setting, a snapshot, a report).
    case other(UInt64)

    init(from reader: TGHubSyncReader) throws {
        let number = try reader.variant()
        switch number {
        case 0:
            self = .copy(try reader.value(TGHubSyncCopy.self))
        case 1:
            self = .version(try reader.value(TGHubSyncVersion.self))
        case 2:
            self = .eraseMessages(try reader.value(TGHubSyncEraseMessages.self))
        case 3:
            self = .eraseVersions(try reader.value(TGHubSyncEraseVersions.self))
        case 4:
            self = .eraseMedia(try reader.value(TGHubSyncEraseMedia.self))
        case 5:
            self = .ownClear(try reader.value(TGHubSyncOwnClear.self))
        case 6:
            self = .seen(try reader.value(TGHubSyncSeen.self))
        case 9:
            self = .file(try reader.value(TGHubSyncFile.self))
        case 10:
            try reader.structure(1)
            let count = try reader.array()
            var blobs: [Data] = []
            for _ in 0 ..< count {
                blobs.append(try reader.byteString(count: 16))
            }
            self = .evict(blobs)
        case 7, 8, 11:
            try reader.skip()
            self = .other(number)
        default:
            throw TGHubSyncCodingError.malformed
        }
    }

    func write(to writer: TGHubSyncWriter) {
        switch self {
        case let .copy(value):
            writer.variant(0)
            writer.value(value)
        case let .version(value):
            writer.variant(1)
            writer.value(value)
        case let .eraseMessages(value):
            writer.variant(2)
            writer.value(value)
        case let .eraseVersions(value):
            writer.variant(3)
            writer.value(value)
        case let .eraseMedia(value):
            writer.variant(4)
            writer.value(value)
        case let .ownClear(value):
            writer.variant(5)
            writer.value(value)
        case let .seen(value):
            writer.variant(6)
            writer.value(value)
        case let .file(value):
            writer.variant(9)
            writer.value(value)
        case let .evict(blobs):
            writer.variant(10)
            writer.array(1)
            writer.array(blobs.count)
            for blob in blobs {
                writer.bytes(blob)
            }
        case let .other(number):
            // Never written: the core refuses it.
            writer.variant(number)
            writer.nothing()
        }
    }
}

/// A record with its scope. This version knows the scope `Main` only.
struct TGHubSyncMerged: TGHubSyncCodable {
    let scope: UInt64
    let body: TGHubSyncBody

    init(_ body: TGHubSyncBody) {
        self.scope = 0
        self.body = body
    }

    init(from reader: TGHubSyncReader) throws {
        try reader.structure(2)
        self.scope = try reader.uint()
        if self.scope > 1 {
            throw TGHubSyncCodingError.malformed
        }
        self.body = try reader.value(TGHubSyncBody.self)
    }

    func write(to writer: TGHubSyncWriter) {
        writer.array(2)
        writer.uint(self.scope)
        writer.value(self.body)
    }
}

// MARK: - Settings

enum TGHubSyncSavingItem: UInt64, CaseIterable {
    case deleted = 0
    case deletedPrivate = 1
    case deletedGroups = 2
    case deletedChannels = 3
    case edits = 4
    case editsPrivate = 5
    case editsGroups = 6
    case editsChannels = 7
    case media = 8
    case mediaPrivate = 9
    case mediaPrivateGroups = 10
    case mediaPublicGroups = 11
    case mediaPrivateChannels = 12
    case mediaPublicChannels = 13
    case formatting = 14
    case reactions = 15
    case bots = 16
    case icons = 17
    case translucent = 18
    case deletedMark = 19
    case editedMark = 20
    case keepPrivate = 21
    case keepGroups = 22
    case keepChannels = 23
    // The bits of `TGHubMediaKinds` that are not saved.
    case mediaSkipPrivate = 24
    case mediaSkipPrivateGroups = 25
    case mediaSkipPublicGroups = 26
    case mediaSkipPrivateChannels = 27
    case mediaSkipPublicChannels = 28

    /// The core in `third-party/tghub-sync` refuses a number it does not know. An older core on another device keeps the
    /// record aside until it is updated.
    var isKnownToCore: Bool {
        return self.rawValue <= TGHubSyncSavingItem.mediaSkipPublicChannels.rawValue
    }

    /// Which kinds of media are not saved: what a core older than these items could not be told.
    var isSkippedMedia: Bool {
        return self.rawValue >= TGHubSyncSavingItem.mediaSkipPrivate.rawValue && self.rawValue <= TGHubSyncSavingItem.mediaSkipPublicChannels.rawValue
    }
}

enum TGHubSyncGhostItem: UInt64, CaseIterable {
    case read = 0
    case stories = 1
    case online = 2
    case typing = 3
    case offline = 4
    case readAfterAction = 5
    case scheduled = 6
    case silent = 7
    case suggestStories = 8
    case lockRead = 9
    case lockStories = 10
    case lockOnline = 11
    case lockTyping = 12
    case lockOffline = 13
}

enum TGHubSyncExceptionItem: UInt64, CaseIterable {
    case save = 0
    case read = 1
    case typing = 2
}

enum TGHubSyncSettingKey: Hashable, TGHubSyncCodable {
    case saving(TGHubSyncSavingItem)
    case ghost(TGHubSyncGhostItem)
    case exception(TGHubSyncPeer, TGHubSyncExceptionItem)
    /// How long the server keeps what is saved: no screen of this version shows it.
    case server(UInt64)

    init(from reader: TGHubSyncReader) throws {
        switch try reader.variant() {
        case 0:
            guard let item = TGHubSyncSavingItem(rawValue: try reader.uint()) else {
                throw TGHubSyncCodingError.malformed
            }
            self = .saving(item)
        case 1:
            guard let item = TGHubSyncGhostItem(rawValue: try reader.uint()) else {
                throw TGHubSyncCodingError.malformed
            }
            self = .ghost(item)
        case 2:
            try reader.structure(2)
            let peer = try reader.value(TGHubSyncPeer.self)
            guard let item = TGHubSyncExceptionItem(rawValue: try reader.uint()) else {
                throw TGHubSyncCodingError.malformed
            }
            self = .exception(peer, item)
        case 3:
            self = .server(try reader.uint())
        default:
            throw TGHubSyncCodingError.malformed
        }
    }

    func write(to writer: TGHubSyncWriter) {
        switch self {
        case let .saving(item):
            writer.variant(0)
            writer.uint(item.rawValue)
        case let .ghost(item):
            writer.variant(1)
            writer.uint(item.rawValue)
        case let .exception(peer, item):
            writer.variant(2)
            writer.array(2)
            writer.value(peer)
            writer.uint(item.rawValue)
        case let .server(item):
            writer.variant(3)
            writer.uint(item)
        }
    }
}

enum TGHubSyncSettingValue: Equatable, TGHubSyncCodable {
    case number(UInt32)
    case text(String)

    init(from reader: TGHubSyncReader) throws {
        switch try reader.variant() {
        case 0:
            self = .number(try reader.uint32())
        case 1:
            self = .text(try reader.text())
        default:
            throw TGHubSyncCodingError.malformed
        }
    }

    func write(to writer: TGHubSyncWriter) {
        switch self {
        case let .number(value):
            writer.variant(0)
            writer.uint(value)
        case let .text(value):
            writer.variant(1)
            writer.text(value)
        }
    }
}

struct TGHubSyncSetting: Equatable, TGHubSyncCodable {
    let key: TGHubSyncSettingKey
    let value: TGHubSyncSettingValue

    init(key: TGHubSyncSettingKey, value: TGHubSyncSettingValue) {
        self.key = key
        self.value = value
    }

    init(from reader: TGHubSyncReader) throws {
        try reader.structure(2)
        self.key = try reader.value(TGHubSyncSettingKey.self)
        self.value = try reader.value(TGHubSyncSettingValue.self)
    }

    func write(to writer: TGHubSyncWriter) {
        writer.array(2)
        writer.value(self.key)
        writer.value(self.value)
    }
}
