import Foundation
import Postbox

// TGHub: which media are saved and which are downloaded as soon as they come, for each kind of chat, as in Telegram's
// auto-download (docs/spec/media-download.md in the TGHub repository). "What to save" is the same on all devices of TGHub
// Sync; "at once", the limit and Wi-Fi are this device's own.

/// The numbers are the same on all three platforms and in TGHub Sync.
public struct TGHubMediaKinds: OptionSet, Hashable {
    public let rawValue: Int32

    public init(rawValue: Int32) {
        self.rawValue = rawValue
    }

    public static let photo = TGHubMediaKinds(rawValue: 1)
    public static let video = TGHubMediaKinds(rawValue: 2)
    /// Voice and round video messages.
    public static let voice = TGHubMediaKinds(rawValue: 4)
    public static let gif = TGHubMediaKinds(rawValue: 8)
    public static let music = TGHubMediaKinds(rawValue: 16)
    public static let file = TGHubMediaKinds(rawValue: 32)

    /// As the settings list them.
    public static let listed: [TGHubMediaKinds] = [.photo, .video, .voice, .gif, .music, .file]
    /// Those the limit is for.
    public static let limited: TGHubMediaKinds = [.video, .gif, .music, .file]

    /// Nil for what the history does not copy, stickers for one.
    init?(_ media: Media) {
        guard let kind = tghubSavedKind(media) else {
            return nil
        }
        switch kind {
        case .photos:
            self = .photo
        case .videos:
            self = .video
        case .voice:
            self = .voice
        case .gifs:
            self = .gif
        case .music:
            self = .music
        case .files:
            self = .file
        case .text:
            return nil
        }
    }

    init?(_ kind: TGHubSyncMediaKind) {
        switch kind {
        case .photo:
            self = .photo
        case .video:
            self = .video
        case .round, .voice:
            self = .voice
        case .gif:
            self = .gif
        case .music:
            self = .music
        case .file:
            self = .file
        case .sticker:
            return nil
        }
    }
}

/// The settings of one kind of chat.
public struct TGHubMediaChoice: Codable, Equatable {
    /// The kinds that are not saved. "Not", so that what is missing or comes later is saved. Bits this version does not
    /// know are kept.
    public var skipped: TGHubMediaKinds
    /// The kinds to download at once, also while they are not saved: they are back when they are saved again.
    public var ahead: TGHubMediaKinds
    /// In megabytes, for `TGHubMediaKinds.limited`.
    public var limit: Int32

    public static let limits: [Int32] = [1, 5, 10, 20, 50, 100]

    init(_ kind: TGHubMediaChatKind) {
        self.skipped = []
        switch kind {
        case .privateChats, .privateGroups:
            self.ahead = [.photo, .voice]
        case .publicGroups, .privateChannels, .publicChannels:
            self.ahead = []
        }
        self.limit = 10
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: StringCodingKey.self)
        self.skipped = TGHubMediaKinds(rawValue: try container.decode(Int32.self, forKey: "skip"))
        self.ahead = TGHubMediaKinds(rawValue: try container.decode(Int32.self, forKey: "ahead"))
        self.limit = try container.decode(Int32.self, forKey: "limit")
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: StringCodingKey.self)
        try container.encode(self.skipped.rawValue, forKey: "skip")
        try container.encode(self.ahead.rawValue, forKey: "ahead")
        try container.encode(self.limit, forKey: "limit")
    }

    public func saves(_ kind: TGHubMediaKinds) -> Bool {
        return self.skipped.isDisjoint(with: kind)
    }

    public func downloadsAhead(_ kind: TGHubMediaKinds) -> Bool {
        return self.saves(kind) && self.ahead.contains(kind)
    }
}

public extension TGHubMessageHistorySettings {
    func media(_ kind: TGHubMediaChatKind) -> TGHubMediaChoice {
        return self.mediaChoices[kind.rawValue] ?? TGHubMediaChoice(kind)
    }

    mutating func updateMedia(_ kind: TGHubMediaChatKind, _ f: (inout TGHubMediaChoice) -> Void) {
        var choice = self.media(kind)
        f(&choice)
        self.mediaChoices[kind.rawValue] = choice
    }

    /// Whether files are saved at all in this kind of chat.
    func savesMedia(in kind: TGHubMediaChatKind) -> Bool {
        return self.saveMedia && self.mediaIn.contains(kind.rawValue)
    }
}

extension TGHubMessageHistorySettings {
    /// False for what has no file to save.
    func savesMedia(_ media: Media, in kind: TGHubMediaChatKind) -> Bool {
        guard self.savesMedia(in: kind), let mediaKind = TGHubMediaKinds(media) else {
            return false
        }
        return self.media(kind).saves(mediaKind)
    }

    /// Whether a photo or voice message on the server of TGHub Sync is downloaded without being asked for.
    func downloadsSynced(_ kind: TGHubSyncMediaKind, in chatKind: TGHubMediaChatKind) -> Bool {
        guard kind == .photo || kind == .voice, self.savesMedia(in: chatKind), let mediaKind = TGHubMediaKinds(kind) else {
            return false
        }
        return self.media(chatKind).saves(mediaKind)
    }
}

public extension TGHubStrings {
    var mediaSave: String { return self.pick("Сохранять", "Save") }
    var mediaSaveFooter: String { return self.pick("Выключенное не копируется: от удалённого сообщения останутся текст и заглушка.", "What is off is not copied: a deleted message keeps its text and a placeholder.") }
    var mediaAhead: String { return self.pick("Скачивать сразу", "Download at Once") }
    var mediaAheadFooter: String { return self.pick("Новые медиа скачиваются, не дожидаясь открытия чата. Иначе удалённое может остаться без файла. Расходует трафик и место в кэше Telegram.", "New media is downloaded before you open the chat. Otherwise a deleted message may be left without its file. Uses traffic and space in Telegram's cache.") }
    var mediaAheadLimit: String { return self.pick("Не больше", "Max Size") }
    var mediaAheadLimitFooter: String { return self.pick("На фото, голосовые и кружки не действует.", "Does not apply to photos, voice and video messages.") }
    var mediaAheadWifiOnly: String { return self.pick("Скачивать сразу только по Wi-Fi", "Download at Once on Wi-Fi Only") }
    var mediaAheadOff: String { return self.pick("Сейчас ничего не скачивается сразу: в Telegram выключена автозагрузка для этой сети.", "Nothing is downloaded at once now: auto-download is off in Telegram for this network.") }
    var mediaNotSaved: String { return self.pick("Не сохраняются", "Not saved") }
    var mediaChatsOff: String { return self.pick("Выкл.", "Off") }

    func mediaLimit(_ megabytes: Int32) -> String {
        return self.pick("\(megabytes) МБ", "\(megabytes) MB")
    }

    func mediaKind(_ kind: TGHubMediaKinds) -> String {
        switch kind {
        case .photo:
            return self.pick("Фото", "Photos")
        case .video:
            return self.pick("Видео", "Videos")
        case .voice:
            return self.pick("Голосовые и кружки", "Voice and Video Messages")
        case .gif:
            return "GIF"
        case .music:
            return self.pick("Музыка", "Music")
        case .file:
            return self.pick("Файлы", "Files")
        default:
            return ""
        }
    }

    /// "At once: photos, voice and video messages".
    func mediaSummary(_ choice: TGHubMediaChoice) -> String {
        let titles = TGHubMediaKinds.listed.filter { choice.downloadsAhead($0) }.map { kind -> String in
            return kind == .gif ? self.mediaKind(kind) : self.mediaKind(kind).lowercased()
        }
        if titles.isEmpty {
            return self.pick("Сразу ничего", "Nothing at once")
        }
        return self.pick("Сразу: ", "At once: ") + titles.joined(separator: ", ")
    }
}
