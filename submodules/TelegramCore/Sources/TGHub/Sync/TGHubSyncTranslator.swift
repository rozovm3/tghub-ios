import CryptoKit
import Foundation
import Postbox

// TGHub Sync: what the deleted message history keeps as records of the core, and records as it keeps them. Pure
// functions: nothing here reads or writes a database.
//
// Differences between the two: a text entity has a length in a record and an end here; `$TON` is a hashtag here
// (`tghubIsCashtag`); a duration is in milliseconds there; polls, places and contacts travel in words.

extension Namespaces.Media {
    /// Media whose file is on the owner's Sync server, or came from there.
    static let TGHubSync: Int32 = 0x5448
}

/// Whether the medium came with TGHub Sync: only a press or Sync's own setting loads it, never the automatic download.
public func tghubIsSyncMedia(_ media: EngineMedia) -> Bool {
    return media._asMedia().id?.namespace == Namespaces.Media.TGHubSync
}

func tghubSyncTimestamp(_ value: Int32) -> UInt32 {
    return UInt32(max(0, value))
}

func tghubSyncLocalTimestamp(_ value: UInt32) -> Int32 {
    return Int32(clamping: value)
}

// MARK: - Chats

/// A service chat Sync does not touch: Telegram's notifications, Verification Codes, BotFather.
private let tghubSyncServiceUsers: Set<Int64> = [777000, 489000, 93372553]

func tghubSyncPeer(_ peerId: PeerId) -> TGHubSyncPeer? {
    let value = peerId.id._internalGetInt64Value()
    if value <= 0 {
        return nil
    }
    switch peerId.namespace {
    case Namespaces.Peer.CloudUser:
        return TGHubSyncPeer(kind: .user, id: UInt64(value))
    case Namespaces.Peer.CloudGroup:
        return TGHubSyncPeer(kind: .group, id: UInt64(value))
    case Namespaces.Peer.CloudChannel:
        return TGHubSyncPeer(kind: .channel, id: UInt64(value))
    default:
        return nil
    }
}

func tghubSyncPeerId(_ peer: TGHubSyncPeer) -> PeerId? {
    // Telegram's own limit of ids is far below.
    guard peer.id > 0, peer.id < 0x100_0000_0000, let value = Int64(exactly: peer.id) else {
        return nil
    }
    let namespace: PeerId.Namespace
    switch peer.kind {
    case .user:
        namespace = Namespaces.Peer.CloudUser
    case .group:
        namespace = Namespaces.Peer.CloudGroup
    case .channel:
        namespace = Namespaces.Peer.CloudChannel
    }
    return PeerId(namespace: namespace, id: PeerId.Id._internalFromInt64Value(value))
}

/// Whether what is saved of this chat is shared: not secret chats, Saved Messages and the service chats.
func tghubSyncShares(_ peerId: PeerId, accountPeerId: PeerId) -> Bool {
    if peerId == accountPeerId || tghubSyncPeer(peerId) == nil {
        return false
    }
    if peerId.namespace == Namespaces.Peer.CloudUser && tghubSyncServiceUsers.contains(peerId.id._internalGetInt64Value()) {
        return false
    }
    return true
}

/// The name of a message for all devices: its chat, the date the server gave it, its id. Nil for what is not shared.
func tghubSyncMessageKey(id: MessageId, timestamp: Int32, accountPeerId: PeerId) -> TGHubSyncMessageKey? {
    guard id.namespace == Namespaces.Message.Cloud, id.id > 0, timestamp > 0, tghubSyncShares(id.peerId, accountPeerId: accountPeerId), let peer = tghubSyncPeer(id.peerId) else {
        return nil
    }
    return TGHubSyncMessageKey(peer: peer, date: UInt32(timestamp), id: UInt32(id.id))
}

/// The cloud id of the message a key names; nil if this account does not share the chat.
func tghubSyncMessageId(_ key: TGHubSyncMessageKey, accountPeerId: PeerId) -> MessageId? {
    guard let peerId = tghubSyncPeerId(key.peer), tghubSyncShares(peerId, accountPeerId: accountPeerId), let id = Int32(exactly: key.id), id > 0, id < tghubLocalCopyIdBit else {
        return nil
    }
    return MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: id)
}

// MARK: - Texts

func tghubSyncText(_ text: String, entities: [MessageTextEntity]) -> TGHubSyncText {
    var result: [TGHubSyncEntity] = []
    for entity in entities {
        let start = entity.range.lowerBound
        let length = entity.range.upperBound - entity.range.lowerBound
        guard start >= 0, length > 0, let offset = UInt32(exactly: start), let count = UInt32(exactly: length) else {
            continue
        }
        var id: UInt64?
        var value: String?
        let kind: TGHubSyncEntity.Kind
        switch entity.type {
        case .Unknown, .Custom:
            continue
        case .Mention:
            kind = .mention
        case .Hashtag:
            kind = entity.tghubIsCashtag(in: text) ? .cashtag : .hashtag
        case .BotCommand:
            kind = .botCommand
        case .Url:
            kind = .url
        case .Email:
            kind = .email
        case .Bold:
            kind = .bold
        case .Italic:
            kind = .italic
        case .Code:
            kind = .code
        case let .Pre(language):
            kind = .pre
            if let language, !language.isEmpty {
                value = language
            }
        case let .TextUrl(url):
            kind = .textUrl
            value = url
        case let .TextMention(peerId):
            guard let peer = tghubSyncPeer(peerId), peer.kind == .user else {
                continue
            }
            kind = .mentionName
            id = peer.id
        case .PhoneNumber:
            kind = .phone
        case .Strikethrough:
            kind = .strike
        case let .BlockQuote(isCollapsed):
            kind = .blockquote
            if isCollapsed {
                id = 1
            }
        case .Underline:
            kind = .underline
        case .BankCard:
            kind = .bankCard
        case .TonAddress:
            kind = .tonAddress
        case .Spoiler:
            kind = .spoiler
        case let .CustomEmoji(_, fileId):
            kind = .customEmoji
            id = UInt64(bitPattern: fileId)
        case let .FormattedDate(format, date):
            if date < 0 {
                continue
            }
            kind = .formattedDate
            id = UInt64(date)
            // Always with its flags: without them the other clients drop the date.
            value = "\(format?.rawValue ?? 0)"
        }
        result.append(TGHubSyncEntity(offset: offset, length: count, kind: kind, id: id, text: value))
    }
    return TGHubSyncText(text: text, entities: result)
}

func tghubSyncLocalEntities(_ text: TGHubSyncText) -> [MessageTextEntity] {
    let length = text.text.utf16.count
    var result: [MessageTextEntity] = []
    for entity in text.entities {
        let start = Int(entity.offset)
        let end = start + Int(entity.length)
        if entity.length == 0 || end > length {
            continue
        }
        let type: MessageTextEntityType
        switch entity.kind {
        case .mention:
            type = .Mention
        case .hashtag, .cashtag:
            type = .Hashtag
        case .botCommand:
            type = .BotCommand
        case .url:
            type = .Url
        case .email:
            type = .Email
        case .bold:
            type = .Bold
        case .italic:
            type = .Italic
        case .code:
            type = .Code
        case .pre:
            type = .Pre(language: entity.text)
        case .textUrl:
            guard let url = entity.text else {
                continue
            }
            type = .TextUrl(url: url)
        case .mentionName:
            guard let id = entity.id, let peerId = tghubSyncPeerId(TGHubSyncPeer(kind: .user, id: id)) else {
                continue
            }
            type = .TextMention(peerId: peerId)
        case .phone:
            type = .PhoneNumber
        case .strike:
            type = .Strikethrough
        case .blockquote:
            type = .BlockQuote(isCollapsed: entity.id == 1)
        case .underline:
            type = .Underline
        case .bankCard:
            type = .BankCard
        case .spoiler:
            type = .Spoiler
        case .customEmoji:
            guard let id = entity.id else {
                continue
            }
            type = .CustomEmoji(stickerPack: nil, fileId: Int64(bitPattern: id))
        case .formattedDate:
            guard let id = entity.id, let date = Int32(exactly: id) else {
                continue
            }
            var format: MessageTextEntityType.DateTimeFormat?
            // As from Telegram: no flags, no format.
            if let value = entity.text, let rawValue = Int32(value), rawValue != 0 {
                format = MessageTextEntityType.DateTimeFormat(rawValue: rawValue)
            }
            type = .FormattedDate(format: format, date: date)
        case .tonAddress:
            type = .TonAddress
        }
        result.append(MessageTextEntity(range: start ..< end, type: type))
    }
    return result
}

/// The first 16 bytes of the SHA-256 of a version's text: part of its name.
func tghubSyncTextHash(_ text: String) -> Data {
    return Data(SHA256.hash(data: Data(text.utf8)).prefix(16))
}

func tghubSyncVersionKey(message: TGHubSyncMessageKey, date: Int32, text: String) -> TGHubSyncVersionKey {
    return TGHubSyncVersionKey(message: message, date: tghubSyncTimestamp(date), text: tghubSyncTextHash(text))
}

// MARK: - Media

private func tghubSyncDimension(_ value: Int32) -> UInt32? {
    return value > 0 ? UInt32(value) : nil
}

/// What a record says of the first photo or file among these media, whether its file is here or not.
func tghubSyncMedia(_ media: [Media], spoiler: Bool) -> TGHubSyncMedia? {
    for item in media {
        if let image = item as? TelegramMediaImage {
            var largest: TelegramMediaImageRepresentation?
            for representation in image.representations {
                if let current = largest, current.dimensions.width >= representation.dimensions.width {
                    continue
                }
                largest = representation
            }
            return TGHubSyncMedia(
                kind: .photo,
                size: UInt64(max(0, largest?.resource.size ?? 0)),
                width: largest.flatMap { tghubSyncDimension($0.dimensions.width) },
                height: largest.flatMap { tghubSyncDimension($0.dimensions.height) },
                spoiler: spoiler,
                preview: image.immediateThumbnailData
            )
        } else if let file = item as? TelegramMediaFile {
            let kind: TGHubSyncMediaKind
            if file.isSticker || file.isAnimatedSticker || file.isVideoSticker || file.isCustomEmoji {
                kind = .sticker
            } else if file.isInstantVideo {
                kind = .round
            } else if file.isVoice {
                kind = .voice
            } else if file.isMusic {
                kind = .music
            } else if file.isAnimated {
                kind = .gif
            } else if file.isVideo {
                kind = .video
            } else {
                kind = .file
            }
            var dimensions: PixelDimensions?
            var durationMs: UInt64?
            var title: String?
            var performer: String?
            var waveform: Data?
            for attribute in file.attributes {
                switch attribute {
                case let .ImageSize(size):
                    if dimensions == nil {
                        dimensions = size
                    }
                case let .Video(duration, size, _, _, _, _):
                    dimensions = size
                    if duration > 0.0 && duration < 1_000_000_000.0 {
                        durationMs = UInt64((duration * 1000.0).rounded())
                    }
                case let .Audio(_, duration, audioTitle, audioPerformer, audioWaveform):
                    if duration > 0 {
                        durationMs = UInt64(duration) * 1000
                    }
                    title = audioTitle
                    performer = audioPerformer
                    waveform = audioWaveform
                default:
                    break
                }
            }
            return TGHubSyncMedia(
                kind: kind,
                size: UInt64(max(0, file.size ?? 0)),
                name: file.fileName,
                mime: file.mimeType.isEmpty ? nil : file.mimeType,
                width: dimensions.flatMap { tghubSyncDimension($0.width) },
                height: dimensions.flatMap { tghubSyncDimension($0.height) },
                durationMs: durationMs,
                title: title,
                performer: performer,
                spoiler: spoiler,
                preview: file.immediateThumbnailData,
                waveform: waveform
            )
        }
    }
    return nil
}

/// The description of a photo or file of which the history keeps only a placeholder.
func tghubSyncMissingMediaInfo(message: Message, keptMedia: [Media]) -> Data? {
    if !keptMedia.contains(where: { $0 is TelegramMediaExpiredContent }) {
        return nil
    }
    let spoiler = message.attributes.contains(where: { $0 is MediaSpoilerMessageAttribute })
    return tghubSyncMedia(message.media, spoiler: spoiler)?.tghubSyncEncoded()
}

func tghubSyncDecodedMedia(_ data: Data?) -> TGHubSyncMedia? {
    guard let data else {
        return nil
    }
    return try? TGHubSyncMedia.tghubSyncDecoded(data)
}

func tghubSyncPlaceholder(_ media: TGHubSyncMedia) -> Media {
    switch media.kind {
    case .photo:
        return TelegramMediaExpiredContent(data: .image)
    case .round:
        return TelegramMediaExpiredContent(data: .videoMessage)
    case .voice:
        return TelegramMediaExpiredContent(data: .voiceMessage)
    case .video, .file, .music, .gif, .sticker:
        return TelegramMediaExpiredContent(data: .file)
    }
}

/// A photo or file that is on the server and can be loaded by a press: `fileId` names its local resource.
func tghubSyncRemoteMedia(_ media: TGHubSyncMedia, size: UInt64, fileId: Int64) -> Media {
    let id = MediaId(namespace: Namespaces.Media.TGHubSync, id: fileId)
    let byteCount = Int64(clamping: size)
    let resource = LocalFileMediaResource(fileId: fileId, size: byteCount)
    let dimensions = PixelDimensions(width: Int32(clamping: media.width ?? 320), height: Int32(clamping: media.height ?? 320))
    if case .photo = media.kind {
        let representation = TelegramMediaImageRepresentation(dimensions: dimensions, resource: resource, progressiveSizes: [], immediateThumbnailData: nil)
        return TelegramMediaImage(imageId: id, representations: [representation], immediateThumbnailData: media.preview, reference: nil, partialReference: nil, flags: [])
    }
    let duration = Double(media.durationMs ?? 0) / 1000.0
    var attributes: [TelegramMediaFileAttribute] = []
    var defaultMimeType = "application/octet-stream"
    switch media.kind {
    case .video, .round, .gif:
        defaultMimeType = "video/mp4"
        if case .gif = media.kind {
            attributes.append(.Animated)
        }
        var flags: TelegramMediaVideoFlags = []
        if case .round = media.kind {
            flags.insert(.instantRoundVideo)
        }
        attributes.append(.Video(duration: duration, size: dimensions, flags: flags, preloadSize: nil, coverTime: nil, videoCodec: nil))
    case .voice:
        defaultMimeType = "audio/ogg"
        attributes.append(.Audio(isVoice: true, duration: Int(duration), title: nil, performer: nil, waveform: media.waveform))
    case .music:
        defaultMimeType = "audio/mpeg"
        attributes.append(.Audio(isVoice: false, duration: Int(duration), title: media.title, performer: media.performer, waveform: nil))
    case .photo, .file, .sticker:
        if media.width != nil && media.height != nil {
            attributes.append(.ImageSize(size: dimensions))
        }
    }
    if let name = media.name {
        attributes.append(.FileName(fileName: name))
    }
    return TelegramMediaFile(fileId: id, partialReference: nil, resource: resource, previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: media.preview, mimeType: media.mime ?? defaultMimeType, size: byteCount, attributes: attributes, alternativeRepresentations: [])
}

/// The local file of the first photo or file of a kept copy or version, if it was made here and not by Sync.
func tghubSyncOwnResource(_ media: [Media]) -> LocalFileMediaResource? {
    for item in media {
        if item.id?.namespace == Namespaces.Media.TGHubSync {
            return nil
        }
        if let image = item as? TelegramMediaImage {
            var largest: TelegramMediaImageRepresentation?
            for representation in image.representations {
                if let current = largest, current.dimensions.width >= representation.dimensions.width {
                    continue
                }
                largest = representation
            }
            return largest?.resource as? LocalFileMediaResource
        } else if let file = item as? TelegramMediaFile {
            return file.resource as? LocalFileMediaResource
        }
    }
    return nil
}

/// A poll, place, contact and the like in words. The signs in front stand for the kind, so no language is needed.
func tghubSyncDescription(_ media: [Media]) -> String? {
    for item in media {
        if let poll = item as? TelegramMediaPoll {
            var lines: [String] = ["\u{1F4CA} " + poll.text]
            for option in poll.options {
                lines.append("\u{2022} " + option.text)
            }
            return lines.joined(separator: "\n")
        } else if let map = item as? TelegramMediaMap {
            var lines: [String] = []
            if let venue = map.venue {
                lines.append("\u{1F4CD} " + venue.title)
                if let address = venue.address, !address.isEmpty {
                    lines.append(address)
                }
                lines.append("\(map.latitude), \(map.longitude)")
            } else {
                lines.append("\u{1F4CD} \(map.latitude), \(map.longitude)")
            }
            return lines.joined(separator: "\n")
        } else if let contact = item as? TelegramMediaContact {
            let name = [contact.firstName, contact.lastName].filter { !$0.isEmpty }.joined(separator: " ")
            var result = "\u{1F464} " + name
            if !contact.phoneNumber.isEmpty {
                result += "\n" + contact.phoneNumber
            }
            return result
        } else if let dice = item as? TelegramMediaDice {
            if let value = dice.value {
                return "\(dice.emoji) \(value)"
            }
            return dice.emoji
        } else if let game = item as? TelegramMediaGame {
            return "\u{1F3AE} " + game.title
        } else if let invoice = item as? TelegramMediaInvoice {
            return "\u{1F9FE} " + invoice.title
        } else if let todo = item as? TelegramMediaTodo {
            var lines: [String] = ["\u{2611}\u{FE0F} " + todo.text]
            for task in todo.items {
                lines.append("\u{2022} " + task.text)
            }
            return lines.joined(separator: "\n")
        }
    }
    return nil
}

/// The most a description takes. A record of more than 64 KB is refused.
private let tghubSyncMaxDescriptionSize = 40 * 1024

/// A rich message in words: no formatting, and no files, only signs for them.
func tghubSyncDescription(_ richText: RichTextMessageAttribute) -> String {
    let page = richText.tghubPage
    let text = tghubSyncShortened(page.tghubText, maxSize: tghubSyncMaxDescriptionSize)
    if text.isEmpty {
        return "\u{2026}"
    }
    return page.isComplete || text.hasSuffix("\u{2026}") ? text : text + "\n\u{2026}"
}

/// The beginning of a text that takes at most `maxSize` bytes, with an ellipsis if something was cut off.
func tghubSyncShortened(_ text: String, maxSize: Int) -> String {
    if text.utf8.count <= maxSize {
        return text
    }
    var size = 3
    var end = text.startIndex
    while end < text.endIndex {
        let next = text.index(after: end)
        size += text[end ..< next].utf8.count
        if size > maxSize {
            break
        }
        end = next
    }
    return String(text[..<end]) + "\u{2026}"
}

// MARK: - Copies

/// The topic of a message in a forum. General, whose number is 1, goes without one.
func tghubSyncTopic(threadId: Int64?, isForum: Bool) -> UInt32? {
    guard isForum, let threadId, threadId > 1 else {
        return nil
    }
    return UInt32(exactly: threadId)
}

/// The topic a copy of another device is stored with. Outside all topics it is in "General" of a group; a bot has none.
func tghubSyncThreadId(topic: UInt32?, peerId: PeerId, isForum: Bool) -> Int64? {
    guard isForum else {
        return nil
    }
    return topic.map { Int64($0) } ?? (peerId.namespace == Namespaces.Peer.CloudChannel ? 1 : nil)
}

/// The record of a kept copy (`message` is the copy itself). Nil for a chat that is not shared.
func tghubSyncCopyRecord(_ message: Message, accountPeerId: PeerId, isForum: Bool, now: Int32) -> TGHubSyncCopy? {
    guard let facts = message.tghubDeleted, let key = tghubSyncMessageKey(id: message.tghubOriginalId, timestamp: message.timestamp, accountPeerId: accountPeerId) else {
        return nil
    }
    var content = TGHubSyncContent(text: tghubSyncText(message.text, entities: message.textEntitiesAttribute?.entities ?? []))
    content.from = (message.author?.id).flatMap(tghubSyncPeer)
    content.topic = tghubSyncTopic(threadId: message.threadId, isForum: isForum)
    content.group = message.groupingKey.map { UInt64(bitPattern: $0) }
    var spoiler = false
    for attribute in message.attributes {
        if let attribute = attribute as? EditedMessageAttribute {
            if !attribute.isHidden && attribute.date > 0 {
                content.edited = UInt32(attribute.date)
            }
        } else if let attribute = attribute as? AuthorSignatureMessageAttribute {
            content.author = attribute.signature
        } else if let attribute = attribute as? InlineBotMessageAttribute {
            content.viaBot = attribute.peerId.flatMap(tghubSyncPeer)?.id
        } else if let attribute = attribute as? ViewCountMessageAttribute {
            content.views = UInt32(clamping: attribute.count)
        } else if let attribute = attribute as? ReplyMessageAttribute {
            var quote: TGHubSyncText?
            if attribute.isQuote, let value = attribute.quote {
                quote = tghubSyncText(value.text, entities: value.entities)
            }
            var id: UInt32?
            if attribute.messageId.namespace == Namespaces.Message.Cloud && attribute.messageId.id > 0 {
                id = UInt32(attribute.messageId.id)
            }
            let peer = attribute.messageId.peerId == message.id.peerId ? nil : tghubSyncPeer(attribute.messageId.peerId)
            if id != nil || quote != nil {
                content.reply = TGHubSyncReply(peer: peer, id: id, quote: quote)
            }
        } else if let attribute = attribute as? QuotedReplyMessageAttribute {
            if content.reply == nil, let value = attribute.quote {
                content.reply = TGHubSyncReply(peer: attribute.peerId.flatMap(tghubSyncPeer), id: nil, quote: tghubSyncText(value.text, entities: value.entities))
            }
        } else if let attribute = attribute as? ReactionsMessageAttribute {
            for reaction in attribute.reactions where reaction.count > 0 {
                let count = UInt32(reaction.count)
                switch reaction.value {
                case let .builtin(value):
                    content.reactions.append(TGHubSyncReaction(kind: .emoji(value), count: count))
                case let .custom(fileId):
                    content.reactions.append(TGHubSyncReaction(kind: .custom(UInt64(bitPattern: fileId)), count: count))
                case .stars:
                    content.reactions.append(TGHubSyncReaction(kind: .star(true), count: count))
                }
            }
        } else if attribute is MediaSpoilerMessageAttribute {
            spoiler = true
        }
    }
    content.media = tghubSyncMedia(message.media, spoiler: spoiler) ?? tghubSyncDecodedMedia(facts.mediaInfo)
    content.described = tghubSyncDescription(message.media) ?? message.richText.map(tghubSyncDescription)
    if let info = message.forwardInfo {
        let from = info.source?.id ?? info.author?.id
        var id: UInt32?
        if let sourceMessageId = info.sourceMessageId, sourceMessageId.namespace == Namespaces.Message.Cloud, sourceMessageId.id > 0 {
            id = UInt32(sourceMessageId.id)
        }
        content.forward = TGHubSyncForward(
            from: from.flatMap(tghubSyncPeer),
            name: from == nil ? info.authorSignature : nil,
            date: tghubSyncTimestamp(info.date),
            id: id,
            author: from == nil ? nil : info.authorSignature
        )
    }
    var flags: TGHubSyncCopyFlags = []
    if facts.isDeleted {
        flags.insert(.deleted)
    }
    if facts.burnt {
        flags.insert(.burned)
    }
    if facts.viewed {
        flags.insert(.viewed)
    }
    if facts.keptByMe {
        flags.insert(.keptByMe)
    }
    if message.tghubIsProtectedCopy {
        flags.insert(.noForwards)
    }
    if facts.selfDestruct {
        flags.insert(.selfDestruct)
    }
    if !message.flags.contains(.Incoming) {
        flags.insert(.outgoing)
    }
    if let channel = message.peers[message.id.peerId] as? TelegramChannel, case .broadcast = channel.info {
        flags.insert(.post)
    }
    return TGHubSyncCopy(key: key, captured: tghubSyncTimestamp(min(facts.deletedAt, now)), flags: flags, content: content)
}

func tghubSyncVersionRecord(_ version: TGHubMessageVersion, message: TGHubSyncMessageKey, now: Int32) -> TGHubSyncVersion {
    let replacedAt = version.replacedAt > 0 ? version.replacedAt : version.date
    return TGHubSyncVersion(
        message: message,
        date: tghubSyncTimestamp(version.date),
        captured: tghubSyncTimestamp(min(replacedAt, now)),
        text: tghubSyncText(version.text, entities: version.entities?.entities ?? []),
        media: tghubSyncMedia(version.media, spoiler: false) ?? tghubSyncDecodedMedia(version.mediaInfo)
    )
}

/// The facts of a record, as a copy from another device keeps them.
func tghubSyncFacts(_ copy: TGHubSyncCopy, now: Int32) -> TGHubDeletedMessageAttribute {
    return TGHubDeletedMessageAttribute(
        deletedAt: min(tghubSyncLocalTimestamp(copy.captured), now),
        originalNamespace: Namespaces.Message.Cloud,
        burnt: copy.flags.contains(.burned),
        viewed: copy.flags.contains(.viewed),
        isDeleted: copy.flags.contains(.deleted),
        isForeign: true,
        noForwards: copy.flags.contains(.noForwards),
        selfDestruct: copy.flags.contains(.selfDestruct),
        keptByMe: copy.flags.contains(.keptByMe),
        mediaInfo: copy.content.media?.tghubSyncEncoded()
    )
}

/// The text shown of a record: what stands for a poll or a place comes after the message's own text.
func tghubSyncShownText(_ content: TGHubSyncContent) -> String {
    guard let described = content.described, !described.isEmpty else {
        return content.text.text
    }
    if content.text.text.isEmpty {
        return described
    }
    return content.text.text + "\n\n" + described
}

/// Whether a record says something else than the text saved here. What stands for a poll or a place is worded by each
/// device in its own way and does not count.
func tghubSyncIsOtherText(_ content: TGHubSyncContent, than saved: String) -> Bool {
    let text = content.text.text
    if let described = content.described, !described.isEmpty {
        return !text.isEmpty && text != saved && !saved.hasPrefix(text + "\n\n")
    }
    return text != saved
}

/// The copy to store for a record of another device, with these media. Nothing in it starts a timer, counts as unread or
/// asks Telegram for anything.
func tghubSyncStoreMessage(_ copy: TGHubSyncCopy, copyId: MessageId, isForum: Bool, media: [Media], facts: TGHubDeletedMessageAttribute) -> StoreMessage {
    let content = copy.content
    let peerId = copyId.peerId
    var attributes: [MessageAttribute] = []
    let entities = tghubSyncLocalEntities(content.text)
    if !entities.isEmpty {
        attributes.append(TextEntitiesMessageAttribute(entities: entities))
    }
    if let edited = content.edited {
        attributes.append(EditedMessageAttribute(date: tghubSyncLocalTimestamp(edited), isHidden: false))
    }
    if let author = content.author {
        attributes.append(AuthorSignatureMessageAttribute(signature: author))
    }
    if let viaBot = content.viaBot, let botId = tghubSyncPeerId(TGHubSyncPeer(kind: .user, id: viaBot)) {
        attributes.append(InlineBotMessageAttribute(peerId: botId, title: nil))
    }
    if let views = content.views {
        attributes.append(ViewCountMessageAttribute(count: Int(views)))
    }
    if let reply = content.reply {
        var quote: EngineMessageReplyQuote?
        if let value = reply.quote {
            quote = EngineMessageReplyQuote(text: value.text, offset: nil, entities: tghubSyncLocalEntities(value), media: nil)
        }
        let replyPeerId = reply.peer.flatMap(tghubSyncPeerId)
        if let id = reply.id.flatMap({ Int32(exactly: $0) }), id > 0 {
            attributes.append(ReplyMessageAttribute(messageId: MessageId(peerId: replyPeerId ?? peerId, namespace: Namespaces.Message.Cloud, id: id), threadMessageId: nil, quote: quote, isQuote: quote != nil, innerSubject: nil))
        } else if let quote {
            attributes.append(QuotedReplyMessageAttribute(peerId: replyPeerId, authorName: nil, quote: quote, isQuote: true))
        }
    }
    if !content.reactions.isEmpty {
        var reactions: [MessageReaction] = []
        for reaction in content.reactions {
            let value: MessageReaction.Reaction
            switch reaction.kind {
            case let .emoji(emoji):
                value = .builtin(emoji)
            case let .custom(fileId):
                value = .custom(Int64(bitPattern: fileId))
            case .star:
                value = .stars
            }
            reactions.append(MessageReaction(value: value, count: Int32(clamping: reaction.count), chosenOrder: nil))
        }
        attributes.append(ReactionsMessageAttribute(canViewList: false, isTags: false, reactions: reactions, recentPeers: [], topPeers: []))
    }
    if content.media?.spoiler ?? false {
        attributes.append(MediaSpoilerMessageAttribute())
    }
    attributes.append(facts)

    var forwardInfo: StoreMessageForwardInfo?
    if let forward = content.forward {
        let from = forward.from.flatMap(tghubSyncPeerId)
        var sourceId: PeerId?
        var sourceMessageId: MessageId?
        if let from, from.namespace == Namespaces.Peer.CloudChannel, let id = forward.id.flatMap({ Int32(exactly: $0) }), id > 0 {
            sourceId = from
            sourceMessageId = MessageId(peerId: from, namespace: Namespaces.Message.Cloud, id: id)
        }
        forwardInfo = StoreMessageForwardInfo(authorId: from, sourceId: sourceId, sourceMessageId: sourceMessageId, date: tghubSyncLocalTimestamp(forward.date), authorSignature: from == nil ? forward.name : forward.author, psaType: nil, flags: [])
    }

    var flags: StoreMessageFlags = []
    if !copy.flags.contains(.outgoing) {
        flags.insert(.Incoming)
    }
    return StoreMessage(
        id: copyId,
        customStableId: nil,
        globallyUniqueId: nil,
        groupingKey: content.group.map { Int64(bitPattern: $0) },
        threadId: tghubSyncThreadId(topic: content.topic, peerId: peerId, isForum: isForum),
        timestamp: tghubSyncLocalTimestamp(copy.key.date),
        flags: flags,
        tags: [],
        globalTags: [],
        localTags: [],
        forwardInfo: forwardInfo,
        authorId: content.from.flatMap(tghubSyncPeerId) ?? (copy.flags.contains(.post) ? peerId : nil),
        text: tghubSyncShownText(content),
        attributes: attributes,
        media: media
    )
}

func tghubSyncLocalVersion(_ version: TGHubSyncVersion, media: [Media], now: Int32) -> TGHubMessageVersion {
    let entities = tghubSyncLocalEntities(version.text)
    return TGHubMessageVersion(
        text: version.text.text,
        entities: entities.isEmpty ? nil : TextEntitiesMessageAttribute(entities: entities),
        media: media,
        date: tghubSyncLocalTimestamp(version.date),
        replacedAt: min(tghubSyncLocalTimestamp(version.captured), now),
        messageDate: tghubSyncLocalTimestamp(version.message.date),
        isForeign: true,
        mediaInfo: version.media?.tghubSyncEncoded()
    )
}
