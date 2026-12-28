import Foundation
import Postbox
import SwiftSignalKit

// TGHub: per-chat exceptions, as AyuGram Android's chat menu has them: a chat can be taken out of saving
// deleted and edited messages, of Ghost Mode's reading and of its typing status, either way ("never" or
// "always"), over the account's settings. Stored per account in its own encrypted Postbox.
// Behaviour and tests: docs/spec/chat-exceptions.md in the TGHub repository.

public enum TGHubChatExceptionsKeys {
    /// "TGH" 06.
    public static let account: ValueBoxKey = {
        let key = ValueBoxKey(length: 4)
        key.setInt32(0, value: 0x5447_4806)
        return key
    }()
}

/// One exception's choice. "Never" holds back (no saving, no reading, no typing status) whatever the settings say;
/// "always" lets it happen whatever they say.
public enum TGHubExceptionMode: Int32, CaseIterable {
    case `default` = 0
    case never = 1
    case always = 2

    /// The setting with this exception applied: `holdsBack` is what the account's settings say.
    func holdsBack(_ holdsBack: Bool) -> Bool {
        switch self {
        case .default:
            return holdsBack
        case .never:
            return true
        case .always:
            return false
        }
    }
}

public struct TGHubChatException: Codable, Equatable {
    public var save: TGHubExceptionMode
    public var read: TGHubExceptionMode
    public var typing: TGHubExceptionMode

    public static let `default` = TGHubChatException(save: .default, read: .default, typing: .default)

    public init(save: TGHubExceptionMode, read: TGHubExceptionMode, typing: TGHubExceptionMode) {
        self.save = save
        self.read = read
        self.typing = typing
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: StringCodingKey.self)
        self.save = TGHubExceptionMode(rawValue: try container.decodeIfPresent(Int32.self, forKey: "s") ?? 0) ?? .default
        self.read = TGHubExceptionMode(rawValue: try container.decodeIfPresent(Int32.self, forKey: "r") ?? 0) ?? .default
        self.typing = TGHubExceptionMode(rawValue: try container.decodeIfPresent(Int32.self, forKey: "t") ?? 0) ?? .default
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: StringCodingKey.self)
        try container.encode(self.save.rawValue, forKey: "s")
        try container.encode(self.read.rawValue, forKey: "r")
        try container.encode(self.typing.rawValue, forKey: "t")
    }

    public var isDefault: Bool {
        return self == .default
    }
}

/// The exceptions of one account: only chats with at least one choice that is not "default".
public struct TGHubChatExceptions: Codable, Equatable {
    public private(set) var peers: [PeerId: TGHubChatException]

    public static let empty = TGHubChatExceptions(peers: [:])

    init(peers: [PeerId: TGHubChatException]) {
        self.peers = peers
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: StringCodingKey.self)
        let ids = try container.decodeIfPresent([Int64].self, forKey: "p") ?? []
        let values = try container.decodeIfPresent([TGHubChatException].self, forKey: "e") ?? []
        var peers: [PeerId: TGHubChatException] = [:]
        for (id, value) in zip(ids, values) where !value.isDefault {
            peers[PeerId(id)] = value
        }
        self.peers = peers
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: StringCodingKey.self)
        let peerIds = self.peers.keys.sorted()
        try container.encode(peerIds.map { $0.toInt64() }, forKey: "p")
        try container.encode(peerIds.map { self.peers[$0]! }, forKey: "e")
    }

    public func exception(_ peerId: PeerId) -> TGHubChatException {
        return self.peers[peerId] ?? .default
    }

    mutating func set(_ peerId: PeerId, _ exception: TGHubChatException) {
        if exception.isDefault {
            self.peers.removeValue(forKey: peerId)
        } else {
            self.peers[peerId] = exception
        }
    }

    /// Whether automatic reads of this chat are held back, when "Don't read messages" is `dontReadMessages`.
    public func holdsReads(peerId: PeerId, dontReadMessages: Bool) -> Bool {
        return self.exception(peerId).read.holdsBack(dontReadMessages)
    }

    /// Whether some chat holds its reads back whatever "Don't read messages" says.
    var hasNeverRead: Bool {
        return self.peers.values.contains(where: { $0.read == .never })
    }

    /// Whether some chat saves whatever the settings say.
    var hasAlwaysSaved: Bool {
        return self.peers.values.contains(where: { $0.save == .always })
    }
}

func tghubChatExceptions(_ entry: PreferencesEntry?) -> TGHubChatExceptions {
    return entry?.get(TGHubChatExceptions.self) ?? .empty
}

extension TGHubMessageHistorySettings {
    /// The settings as they apply to a chat with this saving exception.
    func forChat(_ mode: TGHubExceptionMode) -> TGHubMessageHistorySettings {
        var settings = self
        switch mode {
        case .default:
            break
        case .never:
            settings.saveDeleted = false
            settings.saveEdits = false
        case .always:
            // Saved whatever the switches say; media still only with "Save media" on.
            settings.saveDeleted = true
            settings.deletedIn = Set(TGHubChatKind.allCases.map(\.rawValue))
            settings.saveEdits = true
            settings.editsIn = Set(TGHubChatKind.allCases.map(\.rawValue))
            settings.saveInBots = true
            settings.mediaIn = Set(TGHubMediaChatKind.allCases.map(\.rawValue))
        }
        return settings
    }
}

/// The live exceptions of one account (`TGHubGhostModeContext.chatExceptions`). Hooks read `current` synchronously.
public final class TGHubChatExceptionsContext {
    private let postbox: Postbox
    private let currentValue = Atomic<TGHubChatExceptions?>(value: nil)
    private let loadedPromise = ValuePromise<TGHubChatExceptions>(ignoreRepeated: true)
    private var disposable: Disposable?

    init(postbox: Postbox) {
        self.postbox = postbox
        let currentValue = self.currentValue
        let loadedPromise = self.loadedPromise
        self.disposable = self.exceptions().start(next: { value in
            let _ = currentValue.swap(value)
            loadedPromise.set(value)
        })
    }

    deinit {
        self.disposable?.dispose()
    }

    /// The exceptions now; none before they are first read.
    public var current: TGHubChatExceptions {
        return self.currentValue.with { $0 } ?? .empty
    }

    /// Whether the exceptions have been read since the account started.
    var isLoaded: Bool {
        return self.currentValue.with { $0 != nil }
    }

    /// The exceptions, from the first time they are read.
    public var loaded: Signal<TGHubChatExceptions, NoError> {
        return self.loadedPromise.get()
    }

    public func exceptions() -> Signal<TGHubChatExceptions, NoError> {
        return self.postbox.preferencesView(keys: [TGHubChatExceptionsKeys.account])
        |> map { view -> TGHubChatExceptions in
            return tghubChatExceptions(view.values[TGHubChatExceptionsKeys.account])
        }
        |> distinctUntilChanged
    }

    public func update(peerId: PeerId, _ f: @escaping (TGHubChatException) -> TGHubChatException) -> Signal<Never, NoError> {
        return self.postbox.transaction { transaction -> Void in
            var change: (TGHubChatException, TGHubChatException)?
            transaction.updatePreferencesEntry(key: TGHubChatExceptionsKeys.account, { entry in
                var exceptions = tghubChatExceptions(entry)
                let current = exceptions.exception(peerId)
                let updated = f(current)
                change = (current, updated)
                exceptions.set(peerId, updated)
                return PreferencesEntry(exceptions)
            })
            if let change {
                tghubSyncExceptionChanged(transaction: transaction, peerId: peerId, from: change.0, to: change.1)
            }
        }
        |> ignoreValues
    }

    /// The same for several chats at once; `f` gets what is given here of a chat, and what it has now.
    func update<T>(_ values: [PeerId: T], _ f: @escaping (T, TGHubChatException) -> TGHubChatException) -> Signal<Never, NoError> {
        return self.postbox.transaction { transaction -> Void in
            var changes: [(peerId: PeerId, from: TGHubChatException, to: TGHubChatException)] = []
            transaction.updatePreferencesEntry(key: TGHubChatExceptionsKeys.account, { entry in
                var exceptions = tghubChatExceptions(entry)
                changes = []
                for (peerId, value) in values.sorted(by: { $0.key < $1.key }) {
                    let current = exceptions.exception(peerId)
                    let updated = f(value, current)
                    changes.append((peerId: peerId, from: current, to: updated))
                    exceptions.set(peerId, updated)
                }
                return PreferencesEntry(exceptions)
            })
            for change in changes {
                tghubSyncExceptionChanged(transaction: transaction, peerId: change.peerId, from: change.from, to: change.to)
            }
        }
        |> ignoreValues
    }
}
