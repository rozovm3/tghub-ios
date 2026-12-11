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

public struct TGHubGhostModeSettings: Codable, Equatable {
    /// Automatic read marks and voice/video message listens are not sent.
    public var dontReadMessages: Bool
    /// Story views are not sent.
    public var dontReadStories: Bool
    /// Opening the app does not set the account online.
    public var dontSendOnline: Bool
    /// No "typing…" style status is sent (typing, recording, uploading, choosing a sticker, emoji).
    public var dontSendTyping: Bool

    public static let `default` = TGHubGhostModeSettings()

    public init(dontReadMessages: Bool = false, dontReadStories: Bool = false, dontSendOnline: Bool = false, dontSendTyping: Bool = false) {
        self.dontReadMessages = dontReadMessages
        self.dontReadStories = dontReadStories
        self.dontSendOnline = dontSendOnline
        self.dontSendTyping = dontSendTyping
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: StringCodingKey.self)
        self.dontReadMessages = try container.decodeIfPresent(Bool.self, forKey: "read") ?? false
        self.dontReadStories = try container.decodeIfPresent(Bool.self, forKey: "stories") ?? false
        self.dontSendOnline = try container.decodeIfPresent(Bool.self, forKey: "online") ?? false
        self.dontSendTyping = try container.decodeIfPresent(Bool.self, forKey: "typing") ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: StringCodingKey.self)
        try container.encode(self.dontReadMessages, forKey: "read")
        try container.encode(self.dontReadStories, forKey: "stories")
        try container.encode(self.dontSendOnline, forKey: "online")
        try container.encode(self.dontSendTyping, forKey: "typing")
    }

    /// Whether a local "typing"-like activity is hidden. Speaking in a group call never is.
    func hides(_ activity: PeerInputActivity) -> Bool {
        if case .speakingInGroupCall = activity {
            return false
        }
        return self.dontSendTyping
    }
}

/// The live Ghost Mode settings of one account. Hooks read `current` synchronously.
public final class TGHubGhostModeContext {
    private let postbox: Postbox
    private let currentValue = Atomic<TGHubGhostModeSettings?>(value: nil)
    private let loadedPromise = ValuePromise<TGHubGhostModeSettings>(ignoreRepeated: true)
    private var disposable: Disposable?

    init(postbox: Postbox) {
        self.postbox = postbox

        let currentValue = self.currentValue
        let loadedPromise = self.loadedPromise
        self.disposable = self.settings().start(next: { value in
            let _ = currentValue.swap(value)
            loadedPromise.set(value)
        })
    }

    deinit {
        self.disposable?.dispose()
    }

    /// The settings now. Before they are read, once right after the account starts, all off.
    public var current: TGHubGhostModeSettings {
        return self.currentValue.with { $0 } ?? .default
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

    public func updateSettings(_ f: @escaping (TGHubGhostModeSettings) -> TGHubGhostModeSettings) -> Signal<Never, NoError> {
        return self.postbox.transaction { transaction -> Void in
            transaction.updatePreferencesEntry(key: TGHubGhostModeKeys.account, { entry in
                let current = entry?.get(TGHubGhostModeSettings.self) ?? .default
                return PreferencesEntry(f(current))
            })
        }
        |> ignoreValues
    }

    /// Whether automatic read marks are held back in this chat. Secret chats read as usual:
    /// reading starts their self-destruct timers.
    public func hidesAutomaticRead(peerId: PeerId) -> Bool {
        if peerId.namespace == Namespaces.Peer.SecretChat {
            return false
        }
        return self.current.dontReadMessages
    }
}

/// TGHub's own strings, Russian or English: Telegram's server language packs have no TGHub keys.
public struct TGHubStrings {
    public let isRussian: Bool

    public init(languageCode: String) {
        self.isRussian = languageCode.lowercased().hasPrefix("ru")
    }

    private func pick(_ ru: String, _ en: String) -> String {
        return self.isRussian ? ru : en
    }

    public var ghostMode: String { return self.pick("Режим призрака", "Ghost Mode") }
    public var dontReadMessages: String { return self.pick("Не читать сообщения", "Don't read messages") }
    public var dontReadStories: String { return self.pick("Не читать истории", "Don't read stories") }
    public var dontSendOnline: String { return self.pick("Не отправлять «онлайн»", "Don't send online status") }
    public var dontSendTyping: String { return self.pick("Не отправлять «печатает»", "Don't send typing status") }
    public var ghostModeFooter: String { return self.pick("Настройки этого аккаунта. Чтобы прочитать сообщения вручную, нажмите на сообщение и выберите «Прочитать»: будут прочитаны оно и всё, что выше. Секретные чаты читаются как обычно.", "Settings of this account. To mark messages as read, press a message and choose Read: it and everything above it is marked read. Secret chats are read as usual.") }
    public var readMessage: String { return self.pick("Прочитать", "Read") }
    public var appIcon: String { return self.pick("Иконка приложения", "App icon") }
    public var appIconDefault: String { return self.pick("Основная", "Default") }
    public var appIconStreaks: String { return self.pick("Острые полосы", "Speed lines") }
}
