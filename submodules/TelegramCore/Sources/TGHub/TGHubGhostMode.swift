import Foundation
import Postbox
import SwiftSignalKit

// TGHub Ghost Mode: the settings and the checks the hooks ask.
//
// Stored per account in the account's own encrypted Postbox, all off by default: with nothing
// switched on the client behaves exactly as upstream. The settings screen mirrors AyuGram's:
// one "Ghost Mode N/N" switch over the options below it.
// Behaviour and tests: docs/spec/ghost-mode.md in the TGHub repository.

public enum TGHubGhostModeKeys {
    // "TGH" 01, far from upstream's preference keys (small numbers, and 1000+ for the app's own).
    public static let account: ValueBoxKey = {
        let key = ValueBoxKey(length: 4)
        key.setInt32(0, value: 0x5447_4801)
        return key
    }()
}

/// The options the "Ghost Mode N/N" switch turns on and off together. A locked one (a long press on
/// it) keeps its value when the switch is used, as in AyuGram.
public enum TGHubGhostModeOption: String, CaseIterable {
    case readMessages = "read"
    case readStories = "stories"
    case online = "online"
    case typing = "typing"
    case offline = "offline"
}

/// When messages go out without a notification sound.
public enum TGHubSendWithoutSound: Int32 {
    case never = 0
    case inGhostMode = 1
    case always = 2
}

public struct TGHubGhostModeSettings: Codable, Equatable {
    /// Automatic read marks and voice/video message listens are not sent.
    public var dontReadMessages: Bool
    /// Story views are not sent.
    public var dontReadStories: Bool
    /// Opening the app does not set the account online.
    public var dontSendOnline: Bool
    /// No "typing…" style status is sent (typing, recording, uploading, choosing a sticker, emoji).
    public var dontSendTyping: Bool
    /// After a sent message or reaction, which the server takes as being online, "offline" is sent once.
    public var sendOfflineAfterOnline: Bool
    /// While reads are held back, sending a message or a reaction to a chat reads that chat.
    public var readAfterAction: Bool
    /// While Ghost Mode is on, messages go out as scheduled ones a few seconds ahead.
    public var useScheduledMessages: Bool
    public var sendWithoutSound: TGHubSendWithoutSound
    /// Before a story view would be sent, ask whether to turn "Don't read stories" on.
    public var suggestGhostModeForStories: Bool
    /// The ghost beside the chat list's title while Ghost Mode is on. Only this device's: not passed through TGHub Sync.
    public var showGhostInTitle: Bool
    /// Options the Ghost Mode switch leaves alone.
    public var locked: Set<String>

    public static let `default` = TGHubGhostModeSettings()

    public init(dontReadMessages: Bool = false, dontReadStories: Bool = false, dontSendOnline: Bool = false, dontSendTyping: Bool = false, sendOfflineAfterOnline: Bool = false, readAfterAction: Bool = true, useScheduledMessages: Bool = false, sendWithoutSound: TGHubSendWithoutSound = .never, suggestGhostModeForStories: Bool = false, showGhostInTitle: Bool = true, locked: Set<String> = Set()) {
        self.dontReadMessages = dontReadMessages
        self.dontReadStories = dontReadStories
        self.dontSendOnline = dontSendOnline
        self.dontSendTyping = dontSendTyping
        self.sendOfflineAfterOnline = sendOfflineAfterOnline
        self.readAfterAction = readAfterAction
        self.useScheduledMessages = useScheduledMessages
        self.sendWithoutSound = sendWithoutSound
        self.suggestGhostModeForStories = suggestGhostModeForStories
        self.showGhostInTitle = showGhostInTitle
        self.locked = locked
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: StringCodingKey.self)
        self.dontReadMessages = try container.decodeIfPresent(Bool.self, forKey: "read") ?? false
        self.dontReadStories = try container.decodeIfPresent(Bool.self, forKey: "stories") ?? false
        self.dontSendOnline = try container.decodeIfPresent(Bool.self, forKey: "online") ?? false
        self.dontSendTyping = try container.decodeIfPresent(Bool.self, forKey: "typing") ?? false
        self.sendOfflineAfterOnline = try container.decodeIfPresent(Bool.self, forKey: "offline") ?? false
        self.readAfterAction = try container.decodeIfPresent(Bool.self, forKey: "readAfterAction") ?? true
        self.useScheduledMessages = try container.decodeIfPresent(Bool.self, forKey: "scheduled") ?? false
        self.sendWithoutSound = (try container.decodeIfPresent(Int32.self, forKey: "silent")).flatMap(TGHubSendWithoutSound.init(rawValue:)) ?? .never
        self.suggestGhostModeForStories = try container.decodeIfPresent(Bool.self, forKey: "suggestStories") ?? false
        self.showGhostInTitle = try container.decodeIfPresent(Bool.self, forKey: "titleGhost") ?? true
        self.locked = Set(try container.decodeIfPresent([String].self, forKey: "locked") ?? [])
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: StringCodingKey.self)
        try container.encode(self.dontReadMessages, forKey: "read")
        try container.encode(self.dontReadStories, forKey: "stories")
        try container.encode(self.dontSendOnline, forKey: "online")
        try container.encode(self.dontSendTyping, forKey: "typing")
        try container.encode(self.sendOfflineAfterOnline, forKey: "offline")
        try container.encode(self.readAfterAction, forKey: "readAfterAction")
        try container.encode(self.useScheduledMessages, forKey: "scheduled")
        try container.encode(self.sendWithoutSound.rawValue, forKey: "silent")
        try container.encode(self.suggestGhostModeForStories, forKey: "suggestStories")
        try container.encode(self.showGhostInTitle, forKey: "titleGhost")
        try container.encode(self.locked.sorted(), forKey: "locked")
    }

    public func value(_ option: TGHubGhostModeOption) -> Bool {
        switch option {
        case .readMessages:
            return self.dontReadMessages
        case .readStories:
            return self.dontReadStories
        case .online:
            return self.dontSendOnline
        case .typing:
            return self.dontSendTyping
        case .offline:
            return self.sendOfflineAfterOnline
        }
    }

    public func with(_ option: TGHubGhostModeOption, _ value: Bool) -> TGHubGhostModeSettings {
        var settings = self
        switch option {
        case .readMessages:
            settings.dontReadMessages = value
        case .readStories:
            settings.dontReadStories = value
        case .online:
            settings.dontSendOnline = value
        case .typing:
            settings.dontSendTyping = value
        case .offline:
            settings.sendOfflineAfterOnline = value
        }
        return settings
    }

    public func isLocked(_ option: TGHubGhostModeOption) -> Bool {
        return self.locked.contains(option.rawValue)
    }

    public func withLocked(_ option: TGHubGhostModeOption, _ value: Bool) -> TGHubGhostModeSettings {
        var settings = self
        if value {
            settings.locked.insert(option.rawValue)
        } else {
            settings.locked.remove(option.rawValue)
        }
        return settings
    }

    /// Ghost Mode is on when every option that is not locked is on (and at least one option is).
    public var isGhostModeActive: Bool {
        let options = TGHubGhostModeOption.allCases
        return options.allSatisfy({ self.isLocked($0) || self.value($0) }) && options.contains(where: { self.value($0) })
    }

    /// Whether the chat list's title has the ghost now.
    public var isGhostInTitle: Bool {
        return self.showGhostInTitle && self.isGhostModeActive
    }

    /// What the "Ghost Mode" switch does: every option that is not locked takes the value.
    public func withGhostMode(_ enabled: Bool) -> TGHubGhostModeSettings {
        var settings = self
        for option in TGHubGhostModeOption.allCases where !self.isLocked(option) {
            settings = settings.with(option, enabled)
        }
        return settings
    }

    public var shouldSendWithoutSound: Bool {
        switch self.sendWithoutSound {
        case .never:
            return false
        case .inGhostMode:
            return self.isGhostModeActive
        case .always:
            return true
        }
    }

    /// Whether a local "typing"-like activity is hidden in this chat, with its exception. Speaking in a group
    /// call never is.
    func hides(_ activity: PeerInputActivity, peerId: PeerId, exceptions: TGHubChatExceptions) -> Bool {
        if case .speakingInGroupCall = activity {
            return false
        }
        return exceptions.exception(peerId).typing.holdsBack(self.dontSendTyping)
    }
}

/// The live Ghost Mode settings of one account. Hooks read `current` synchronously.
public final class TGHubGhostModeContext {
    let postbox: Postbox
    private let currentValue = Atomic<TGHubGhostModeSettings?>(value: nil)
    private let loadedPromise = ValuePromise<TGHubGhostModeSettings>(ignoreRepeated: true)
    private var disposable: Disposable?
    private var scheduledMessagesDisposable: Disposable?
    var paidReactionsDisposable: Disposable?
    var deliveredMessagesDisposable: Disposable?

    let network: Network
    let accountPeerId: PeerId
    /// TGHub: v1.1, "Hide read on my side": the marks of what was seen and what they hide (TGHubHiddenRead.swift).
    public let readMarks: TGHubReadMarksContext
    /// TGHub: per-chat exceptions to reading, typing and saving (TGHubChatExceptions.swift).
    public let chatExceptions: TGHubChatExceptionsContext
    /// "Go offline automatically"'s pending request (TGHubGhostActions.swift); main queue only.
    var offlineTimer: SwiftSignalKit.Timer?
    /// When it fires, by the system's uptime.
    var offlineTime: Double = 0.0

    // Ghost Mode was turned off from another device: "online" and "typing" stay held until the user does something
    // (Sync/TGHubSyncGhost.swift).
    let holdsOnline = ValuePromise<Bool>(false, ignoreRepeated: true)
    let holdsTyping = ValuePromise<Bool>(false, ignoreRepeated: true)
    private let isOnlineHeld = Atomic<Bool>(value: false)

    init(postbox: Postbox, network: Network, accountPeerId: PeerId, chatExceptions: TGHubChatExceptionsContext) {
        self.postbox = postbox
        self.network = network
        self.accountPeerId = accountPeerId
        self.chatExceptions = chatExceptions
        self.readMarks = TGHubReadMarksContext(postbox: postbox, accountPeerId: accountPeerId)

        let currentValue = self.currentValue
        let loadedPromise = self.loadedPromise
        self.disposable = self.settings().start(next: { [weak self] value in
            let previous = currentValue.swap(value)
            loadedPromise.set(value)
            // "Don't send online status" turned on while the app runs: upstream's presence manager sends one
            // offline (tghubFilterOnlinePresence), and the own profile shows it (TGHubOwnPresence.swift).
            // While "online" is still held, none was sent.
            if let self, let previous, !previous.dontSendOnline, value.dontSendOnline, !self.isOnlineHeld.with({ $0 }) {
                self.recordOwnOffline()
            }
        })
        self.scheduledMessagesDisposable = self.observeScheduledMessagesSent()
    }

    deinit {
        self.disposable?.dispose()
        self.scheduledMessagesDisposable?.dispose()
        self.paidReactionsDisposable?.dispose()
        self.deliveredMessagesDisposable?.dispose()
        self.offlineTimer?.invalidate()
    }

    func holdActions(online: Bool, typing: Bool) {
        if online {
            let _ = self.isOnlineHeld.swap(true)
            self.holdsOnline.set(true)
        }
        if typing {
            self.holdsTyping.set(true)
        }
    }

    /// The user has done something: from now on only the settings count.
    func releaseActions(online: Bool = true, typing: Bool = true) {
        if online {
            let _ = self.isOnlineHeld.swap(false)
            self.holdsOnline.set(false)
        }
        if typing {
            self.holdsTyping.set(false)
        }
    }

    /// The settings now. Before they are read, once right after the account starts, all off.
    public var current: TGHubGhostModeSettings {
        return self.currentValue.with { $0 } ?? .default
    }

    /// Whether the settings and the chat exceptions have been read since the account started.
    var isLoaded: Bool {
        return self.currentValue.with { $0 != nil } && self.chatExceptions.isLoaded
    }

    /// Whether views of stories are held: "Don't read stories", or the settings not read yet.
    var holdsStoryViews: Bool {
        return !self.isLoaded || self.current.dontReadStories
    }

    /// The settings, from the first time they are read: a hook built on this sends nothing the
    /// settings might forbid while the app starts.
    public var loaded: Signal<TGHubGhostModeSettings, NoError> {
        return self.loadedPromise.get()
    }

    /// The stored settings, for the settings screen.
    public func settings() -> Signal<TGHubGhostModeSettings, NoError> {
        return self.postbox.preferencesView(keys: [TGHubGhostModeKeys.account])
        |> map { view -> TGHubGhostModeSettings in
            return view.values[TGHubGhostModeKeys.account]?.get(TGHubGhostModeSettings.self) ?? .default
        }
        |> distinctUntilChanged
    }

    /// A change made by the user. `turnsOff`: where the options are turned off that `f` turns off. `repeatsOn`: with the
    /// "Ghost Mode" switch, which turns on every device whatever is on here already.
    public func updateSettings(_ f: @escaping (TGHubGhostModeSettings) -> TGHubGhostModeSettings, turnsOff scope: TGHubGhostModeScope = .thisDevice, repeatsOn: Bool = false) -> Signal<Never, NoError> {
        return self.postbox.transaction { transaction -> Void in
            var change: (TGHubGhostModeSettings, TGHubGhostModeSettings)?
            transaction.updatePreferencesEntry(key: TGHubGhostModeKeys.account, { entry in
                let current = entry?.get(TGHubGhostModeSettings.self) ?? .default
                let updated = f(current)
                change = (current, updated)
                return PreferencesEntry(updated)
            })
            if let change {
                // Whoever turns it off here means it at once.
                self.releaseActions(online: change.0.dontSendOnline && !change.1.dontSendOnline, typing: change.0.dontSendTyping && !change.1.dontSendTyping)
                tghubSyncGhostSettingsChanged(transaction: transaction, from: change.0, to: change.1, turnsOff: scope, repeatsOn: repeatsOn)
            }
        }
        |> ignoreValues
    }

    /// Whether automatic read marks are held back in this chat: "Don't read messages", or the chat's
    /// exception ("never read", "always read"). Secret chats too, as in AyuGram Android (owner, 2026-12-21):
    /// their self-destruct timers start only once they are read.
    /// Until the settings and exceptions are read, right after the account starts, reads are held: a read sent then
    /// could not be taken back.
    public func hidesAutomaticRead(peerId: PeerId) -> Bool {
        if !self.isLoaded {
            return true
        }
        return self.chatExceptions.current.holdsReads(peerId: peerId, dontReadMessages: self.current.dontReadMessages)
    }
}

/// TGHub's own strings, Russian or English: Telegram's server language packs have no TGHub keys.
public struct TGHubStrings {
    public let isRussian: Bool

    public init(languageCode: String) {
        self.isRussian = languageCode.lowercased().hasPrefix("ru")
    }

    init(isRussian: Bool) {
        self.isRussian = isRussian
    }

    func pick(_ ru: String, _ en: String) -> String {
        return self.isRussian ? ru : en
    }

    public var ghostMode: String { return self.pick("Режим призрака", "Ghost Mode") }
    public var dontReadMessages: String { return self.pick("Не читать сообщения", "Don't read messages") }
    /// In the menus of chats and topics, beside "Mark as Read".
    public var readOnlyForMe: String { return self.pick("Прочитать только у меня", "Mark as read only for me") }
    /// "Mark as Read" in those menus then: a real read.
    public var readForEveryone: String { return self.pick("Прочитать для всех", "Mark as read for everyone") }
    /// Beside "Read All".
    public var readAllOnlyForMe: String { return self.pick("Прочитать все только у меня", "Mark all as read only for me") }
    public var dontReadStories: String { return self.pick("Не читать истории", "Don't read stories") }
    public var dontSendOnline: String { return self.pick("Не отправлять «онлайн»", "Don't send online status") }
    public var dontSendTyping: String { return self.pick("Не отправлять «печатает»", "Don't send typing status") }
    public var ghostModeFooter: String { return self.pick("Настройки этого аккаунта. Чтобы прочитать сообщения вручную, нажмите на сообщение и выберите «Прочитать»: будут прочитаны оно и всё, что выше.", "Settings of this account. To mark messages as read, press a message and choose Read: it and everything above it is marked read.") }
    public var readMessage: String { return self.pick("Прочитать", "Read") }
    public var sendOfflineAfterOnline: String { return self.pick("Автоматический «офлайн»", "Go offline automatically") }
    public var lockHint: String { return self.pick("Зажмите любую опцию, чтобы зафиксировать её значение: переключатель «Режим призрака» её не меняет. «Автоматический «офлайн»» отправляет «не в сети» сразу после ваших сообщений и реакций и работает вместе с «Не отправлять «онлайн»».", "Press and hold an option to lock its value: the Ghost Mode switch leaves it alone. \"Go offline automatically\" sends \"offline\" right after your messages and reactions and works together with \"Don't send online status\".") }
    public var readAfterAction: String { return self.pick("Читать при действиях", "Read on interaction") }
    public var readAfterActionFooter: String { return self.pick("Чат читается, когда вы отправляете в него сообщение или реакцию. Действует, пока включено «Не читать сообщения».", "A chat is marked read when you send a message or a reaction to it. Works while \"Don't read messages\" is on.") }
    public var useScheduledMessages: String { return self.pick("Использовать отложку", "Use scheduled messages") }
    public var useScheduledMessagesFooter: String { return self.pick("Пока режим призрака включён, сообщения уходят отложенными на 12 секунд, с файлами дольше: сама отправка не показывает вас «в сети». Не действует в Избранном и секретных чатах.", "While Ghost Mode is on, messages go out scheduled 12 seconds ahead, longer with files, so sending them does not show you online. Not in Saved Messages or secret chats.") }
    public var sendWithoutSound: String { return self.pick("Отправлять без звука", "Send without sound") }
    public var sendWithoutSoundNever: String { return self.pick("Никогда", "Never") }
    public var sendWithoutSoundInGhostMode: String { return self.pick("В режиме призрака", "In Ghost Mode") }
    public var sendWithoutSoundAlways: String { return self.pick("Всегда", "Always") }
    public var suggestGhostModeForStories: String { return self.pick("Предлагать призрака для историй", "Suggest Ghost Mode for stories") }
    public var suggestGhostModeForStoriesFooter: String { return self.pick("Когда вы открываете истории, а «Не читать истории» выключено, спросить, отправлять ли просмотры.", "When you open stories while \"Don't read stories\" is off, ask whether to send the views.") }
    public var showGhostInTitle: String { return self.pick("Показывать призрака в заголовке", "Show the ghost in the title") }
    public var showGhostInTitleFooter: String { return self.pick("Значок рядом с TGHub в списке чатов, пока режим призрака включён.", "The icon next to TGHub in the chat list while Ghost Mode is on.") }
    public var storyPromptText: String { return self.pick("Не отправлять просмотры историй? Авторы не увидят вас среди зрителей. Это включит «Не читать истории».", "Don't send story views? Authors won't see you among the viewers. This turns \"Don't read stories\" on.") }
    public var storyPromptHide: String { return self.pick("Не отправлять", "Don't send") }
    public var storyPromptView: String { return self.pick("Смотреть открыто", "View normally") }
    public var turnGhostModeOn: String { return self.pick("Включить режим призрака", "Turn Ghost Mode on") }
    public var turnGhostModeOff: String { return self.pick("Выключить режим призрака", "Turn Ghost Mode off") }
    public var appIcon: String { return self.pick("Иконка приложения", "App icon") }
    public var appIconDefault: String { return self.pick("Основная", "Default") }
    public var appIconStreaks: String { return self.pick("Острые полосы", "Speed lines") }

    // The data of the accounts are newer than the application (Postbox's TGHubDataVersion.swift).
    public var newerDataTitle: String { return self.pick("Нужна более новая версия TGHub", "A newer version of TGHub is needed") }
    public var newerDataText: String { return self.pick("Данные на этом устройстве записаны более новой версией, эта их не открывает и ничего в них не меняет. Установите новую версию поверх этой: сообщения и настройки останутся. Не удаляйте приложение, вместе с ним удалятся и данные.", "The data on this device were written by a newer version. This one doesn't open them and changes nothing in them. Install the newer version over this one: your messages and settings will stay. Don't delete the app, its data would be deleted with it.") }

    // The history of deleted and edited messages (TGHubMessageHistory.swift).
    public var messageHistory: String { return self.pick("Сохранение сообщений", "Message saving") }
    public var saveDeleted: String { return self.pick("Сохранять удалённые сообщения", "Save deleted messages") }
    public var saveEdits: String { return self.pick("Сохранять историю изменений", "Save edit history") }
    public var inPrivateChats: String { return self.pick("Личные чаты", "Private chats") }
    public var inGroups: String { return self.pick("Группы", "Groups") }
    public var inChannels: String { return self.pick("Каналы", "Channels") }
    public var inPrivateGroups: String { return self.pick("Приватные группы", "Private groups") }
    public var inPublicGroups: String { return self.pick("Публичные группы", "Public groups") }
    public var inPrivateChannels: String { return self.pick("Приватные каналы", "Private channels") }
    public var inPublicChannels: String { return self.pick("Публичные каналы", "Public channels") }
    public var saveInBots: String { return self.pick("Сохранять в чатах с ботами", "Save in chats with bots") }
    public var saveMedia: String { return self.pick("Сохранять медиа", "Save media") }
    public var saveFormatting: String { return self.pick("Сохранять форматирование", "Save formatting") }
    public var saveReactions: String { return self.pick("Сохранять реакции", "Save reactions") }
    public var messageHistoryFooter: String { return self.pick("Настройки этого аккаунта. Всё сохранённое хранится только на этом устройстве, в зашифрованной базе аккаунта, и никуда не отправляется. Медиа сохраняется, только если файл уже был скачан.", "Settings of this account. What is saved stays on this device only, in the account's encrypted database, and is never sent. Media is saved only if the file was already downloaded.") }
    public var messageHistorySyncFooter: String { return self.pick("Настройки этого аккаунта. Всё сохранённое хранится в зашифрованной базе аккаунта и через Sync, в зашифрованном виде, попадает на остальные ваши устройства. Медиа сохраняется, только если файл уже был скачан.", "Settings of this account. What is saved stays in the account's encrypted database and goes through Sync, encrypted, to your other devices. Media is saved only if the file was already downloaded.") }
    public var appearance: String { return self.pick("Вид", "Appearance") }
    public var deletedMark: String { return self.pick("Метка удалённых", "Deleted mark") }
    public var chooseDeletedMark: String { return self.pick("Выбрать метку", "Choose a mark") }
    public var noDeletedMark: String { return self.pick("Нет", "None") }
    public var editedMark: String { return self.pick("Метка изменённых", "Edited mark") }
    public var editedMarkPlaceholder: String { return self.pick("изменено", "edited") }
    public var useIcons: String { return self.pick("Иконки вместо меток", "Icons instead of marks") }
    public var semiTransparent: String { return self.pick("Полупрозрачные удалённые", "Semi-transparent deleted") }
    public var editHistory: String { return self.pick("История изменений", "Edit history") }
    public var editHistoryEmpty: String { return self.pick("Прежних версий этого сообщения нет: оно изменилось раньше, чем TGHub начал их сохранять, или сохранение выключено.", "No previous versions of this message: it was edited before TGHub started saving them, or saving is off.") }
    public var currentVersion: String { return self.pick("ТЕКУЩАЯ", "CURRENT") }
    public var copyVersion: String { return self.pick("Копировать текст", "Copy Text") }
    public var deleteVersion: String { return self.pick("Удалить версию", "Delete Version") }
    public func versionHeader(_ date: String) -> String { return self.pick("ЗАМЕНЕНА \(date)", "REPLACED \(date)") }
    public func mediaCount(_ count: Int) -> String { return self.pick("Медиа: \(count)", "Media: \(count)") }
    public var deleteHere: String { return self.pick("Удалить у себя", "Delete here") }
    public var deleteForEveryoneKeepForMe: String { return self.pick("Удалить у всех, оставить у себя", "Delete for everyone, keep for me") }
    public func notKept(_ count: Int, lacksRoom: Bool) -> String {
        if lacksRoom {
            return self.pick("На устройстве мало места. Не удалось сохранить сообщений: \(count). У всех они не удалены.", "Not enough space on this device. Messages that could not be kept and were not deleted for everyone: \(count).")
        }
        if count == 1 {
            return self.pick("Одно сообщение не удалось сохранить, поэтому у всех оно не удалено.", "One message could not be kept, so it was not deleted for everyone.")
        }
        return self.pick("Не удалось сохранить сообщений: \(count). У всех они не удалены.", "\(count) messages could not be kept, so they were not deleted for everyone.")
    }
    public var keepingDownload: String { return self.pick("Загрузка медиа", "Downloading Media") }
    public func keepingProgress(received: String, total: String) -> String { return self.pick("\(received) из \(total)", "\(received) of \(total)") }
    public var keepingDownloadInfo: String { return self.pick("Сообщения удалятся у всех, когда их медиа сохранится на этом устройстве.", "The messages will be deleted for everyone once their media is saved on this device.") }
    public var keepingInterrupted: String { return self.pick("Загрузка прервана. У всех ничего не удалено.", "The download was interrupted. Nothing was deleted for everyone.") }
    public func mediaNotSaved(_ reason: TGHubUnsavedReason) -> String {
        if case .otherCopy = reason {
            return self.pick("Не всё удалось сохранить", "Not Everything Could Be Saved")
        }
        return self.pick("Не удалось сохранить медиа", "Media Could Not Be Saved")
    }
    public func mediaNotSavedInfo(_ count: Int, reason: TGHubUnsavedReason) -> String {
        let text: String
        switch reason {
        case .noNetwork:
            text = self.pick("Нет сети.", "No network.")
        case .noRoom:
            text = self.pick("На устройстве мало места.", "Not enough space on this device.")
        case .unavailable:
            text = self.pick("Файл недоступен.", "The file is unavailable.")
        case .otherCopy:
            return self.pick("Часть сообщений не удалось сохранить, пока ничего не удалено.", "Some of the messages could not be saved. Nothing has been deleted yet.")
        }
        return text + " " + self.pick("Сообщений: \(count). У всех они пока не удалены.", "Messages not deleted for everyone yet: \(count).")
    }
    public var retryKeeping: String { return self.pick("Повторить", "Retry") }
    public func deleteWithoutMedia(_ reason: TGHubUnsavedReason) -> String {
        if case .otherCopy = reason {
            return self.pick("Удалить остальные", "Delete the Others")
        }
        return self.pick("Удалить без медиа", "Delete Without Media")
    }
    public var storage: String { return self.pick("Хранение", "Storage") }
    public var retentionForever: String { return self.pick("Всегда", "Forever") }
    public var retentionYear: String { return self.pick("1 год", "1 year") }
    public var retentionThreeMonths: String { return self.pick("3 месяца", "3 months") }
    public var retentionMonth: String { return self.pick("1 месяц", "1 month") }
    public var retentionWeek: String { return self.pick("1 неделя", "1 week") }
    public var retentionFooter: String { return self.pick("Сколько хранить удалённые сообщения, считая от удаления. Старые копии очищаются сами раз в сутки.", "How long deleted messages are kept, counted from the deletion. Older copies are cleared once a day.") }
    public var storageUsage: String { return self.pick("Использование памяти", "Storage usage") }
    public var storageUsageEmpty: String { return self.pick("Удалённых сообщений пока нет.", "No deleted messages yet.") }
    public var storageUsageFooter: String { return self.pick("Очищается только то, что сохранил TGHub. Сообщения в самих чатах не затрагиваются.", "Only what TGHub kept is cleared. Messages in the chats themselves are not touched.") }
    public var storageAllChats: String { return self.pick("Все чаты", "All chats") }
    public var storageKinds: String { return self.pick("Что очистить", "What to clear") }
    public var kindPhotos: String { return self.pick("Фото", "Photos") }
    public var kindVideos: String { return self.pick("Видео", "Videos") }
    public var kindFiles: String { return self.pick("Файлы", "Files") }
    public var kindVoice: String { return self.pick("Голосовые и кружки", "Voice and video messages") }
    public var kindMusic: String { return self.pick("Музыка", "Music") }
    public var kindGifs: String { return self.pick("GIF", "GIFs") }
    public var kindText: String { return self.pick("Сообщения целиком", "Whole messages") }
    public var clearSelected: String { return self.pick("Очистить выбранное", "Clear selected") }
    public func clearConfirmation(_ title: String) -> String { return self.pick("Очистить выбранное в «\(title)»? Это нельзя отменить.", "Clear the selected items in \"\(title)\"? This cannot be undone.") }
    public func messagesCount(_ count: Int) -> String { return self.pick("Сообщений: \(count)", "Messages: \(count)") }
    public var deletedMessages: String { return self.pick("Удалённые сообщения", "Deleted messages") }
    public var deletedMessagesEmpty: String { return self.pick("В этом чате нет сохранённых удалённых сообщений.", "No deleted messages kept in this chat.") }
    public var kindTextAndVersions: String { return self.pick("Текст и версии изменений", "Text and edit versions") }
    public var storageTabPrivate: String { return self.pick("Личные", "Private") }
    public var storageTabGroups: String { return self.pick("Группы", "Groups") }
    public var storageTabChannels: String { return self.pick("Каналы", "Channels") }
    public var storageTotalTitle: String { return self.pick("Всего сохранено", "Total kept") }
    public var storageNoChatsInTab: String { return self.pick("В этой вкладке ничего не сохранено.", "Nothing is kept in this tab.") }
    public var deletedMessagesNotFound: String { return self.pick("Ничего не найдено.", "Nothing found.") }
    public var search: String { return self.pick("Поиск", "Search") }
    public var clearDeleted: String { return self.pick("Очистить удалённые", "Clear deleted") }
    public var clearDeletedConfirmation: String { return self.pick("Удалить все сохранённые удалённые сообщения этого чата? Это нельзя отменить.", "Delete all kept deleted messages of this chat? This cannot be undone.") }
    public var markAsViewed: String { return self.pick("Отметить просмотренным", "Mark as viewed") }
    public func absentMedia(_ absent: TGHubAbsentMedia) -> String {
        switch absent {
        case .removed:
            return self.pick("📎 медиа удалено из сохранённого", "📎 media removed from saved data")
        case .notHere:
            return self.pick("📎 медиа нет в сохранённом", "📎 media is not in saved data")
        }
    }
    public var partialPage: String { return self.pick("✂️ сохранено только начало сообщения", "✂️ only the beginning of the message is saved") }
    public var burntMark: String { return self.pick("сгорело", "burnt") }
    public var keptPhotoTooltip: String { return self.pick("Это фото можно смотреть сколько угодно.", "This photo can be viewed as many times as you like.") }
    public var keptVideoTooltip: String { return self.pick("Это видео можно смотреть сколько угодно.", "This video can be viewed as many times as you like.") }

    // Per-chat exceptions (TGHubChatExceptions.swift).
    public var exceptionSaving: String { return self.pick("Сохранение", "Saving") }
    public var exceptionReading: String { return self.pick("Чтение", "Reading") }
    public var exceptionTyping: String { return self.pick("Печатает", "Typing") }
    public var exceptionDefault: String { return self.pick("По умолчанию", "Default") }
    public var saveNever: String { return self.pick("Не сохранять", "Don't save") }
    public var saveAlways: String { return self.pick("Всегда сохранять", "Always save") }
    public var readNever: String { return self.pick("Никогда не читать", "Never read") }
    public var readAlways: String { return self.pick("Всегда читать", "Always read") }
    public var typingNever: String { return self.pick("Никогда не отправлять", "Never send") }
    public var typingAlways: String { return self.pick("Всегда отправлять", "Always send") }
}
