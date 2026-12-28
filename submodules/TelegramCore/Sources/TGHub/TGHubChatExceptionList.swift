import Foundation
import Postbox
import SwiftSignalKit

// TGHub: the list of the chats that have exceptions: which are shown, in what order, and what resetting them means.
// Behaviour and texts: docs/spec/chat-exceptions.md in the TGHub repository, "Список исключений".

public enum TGHubExceptionKind: CaseIterable {
    case saving
    case reading
    case typing

    public var keyPath: WritableKeyPath<TGHubChatException, TGHubExceptionMode> {
        switch self {
        case .saving:
            return \.save
        case .reading:
            return \.read
        case .typing:
            return \.typing
        }
    }
}

public extension TGHubChatException {
    /// Whether it has an exception of this kind; with nil, of any.
    func has(_ kind: TGHubExceptionKind?) -> Bool {
        guard let kind else {
            return !self.isDefault
        }
        return self[keyPath: kind.keyPath] != .default
    }

    /// Without the exception of this kind; with nil, without any.
    func without(_ kind: TGHubExceptionKind?) -> TGHubChatException {
        guard let kind else {
            return .default
        }
        var exception = self
        exception[keyPath: kind.keyPath] = .default
        return exception
    }
}

/// A chat of the list.
public struct TGHubExceptionChat: Equatable {
    public let peerId: PeerId
    public let exception: TGHubChatException
    /// Nil: the chat is not known on this device.
    public let name: String?
    public let usernames: [String]

    public init(peerId: PeerId, exception: TGHubChatException, name: String?, usernames: [String]) {
        self.peerId = peerId
        self.exception = exception
        self.name = name
        self.usernames = usernames
    }

    fileprivate func matches(_ text: String) -> Bool {
        let names = self.name.map { [$0] } ?? [true, false].map { TGHubStrings(isRussian: $0).unknownChat(self.peerId) }
        return (names + self.usernames).contains(where: { $0.range(of: text, options: .caseInsensitive) != nil })
    }
}

/// By name; those without one at the end.
public func tghubSortedExceptionChats(_ chats: [TGHubExceptionChat]) -> [TGHubExceptionChat] {
    return chats.sorted(by: { lhs, rhs in
        guard let first = lhs.name, let second = rhs.name else {
            if (lhs.name == nil) != (rhs.name == nil) {
                return rhs.name == nil
            }
            return lhs.peerId < rhs.peerId
        }
        let order = first.localizedCaseInsensitiveCompare(second)
        return order == .orderedSame ? lhs.peerId < rhs.peerId : order == .orderedAscending
    })
}

/// Those with an exception of this kind that the search finds.
public func tghubFilteredExceptionChats(_ chats: [TGHubExceptionChat], kind: TGHubExceptionKind?, query: String) -> [TGHubExceptionChat] {
    var text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.hasPrefix("@") {
        text.removeFirst()
    }
    return chats.filter { $0.exception.has(kind) && (text.isEmpty || $0.matches(text)) }
}

/// In how many chats the others would see more after a reset than now. It counts what is in effect, the exception together
/// with the settings, not what the choice is called.
public struct TGHubWeakerChats: Equatable {
    /// Whatever I do there: once the chat is opened, or while I type.
    public var always = 0
    /// Only once I send a message or a reaction there ("Read on interaction").
    public var onAction = 0

    public init(_ chats: [TGHubExceptionChat], kind: TGHubExceptionKind?, settings: TGHubGhostModeSettings) {
        for chat in chats {
            let left = chat.exception.without(kind)
            let reads = chat.exception.read == .never && left.read == .default
            let types = chat.exception.typing == .never && left.typing == .default
            if (reads && !settings.dontReadMessages) || (types && !settings.dontSendTyping) {
                self.always += 1
            }
            // As in tghubReadAfterAction.
            if reads && settings.dontReadMessages && settings.readAfterAction && !settings.useScheduledMessages {
                self.onAction += 1
            }
        }
    }

    public var isEmpty: Bool {
        return self.always == 0 && self.onAction == 0
    }
}

/// Whether the other devices keep something of what is reset here: less privacy never travels through TGHub Sync by itself.
public func tghubExceptionsStayElsewhere(_ chats: [TGHubExceptionChat], kind: TGHubExceptionKind?, accountPeerId: PeerId) -> Bool {
    return chats.contains(where: { chat in
        guard tghubSyncShares(chat.peerId, accountPeerId: accountPeerId) else {
            return false
        }
        let left = chat.exception.without(kind)
        return (chat.exception.read == .never && left.read != .never) || (chat.exception.typing == .never && left.typing != .never)
    })
}

public extension TGHubChatExceptionsContext {
    /// Resets these chats as if each had been chosen in the chat's menu, in one go; of one that has changed since it was
    /// shown, only what is as it was. Nothing is sent to Telegram: a chat is read once it is opened.
    func reset(_ chats: [TGHubExceptionChat], kind: TGHubExceptionKind?) -> Signal<Never, NoError> {
        return self.update(Dictionary(chats.map { ($0.peerId, $0.exception) }, uniquingKeysWith: { first, _ in first })) { shown, current in
            var updated = current
            for one in TGHubExceptionKind.allCases where kind == nil || kind == one {
                if current[keyPath: one.keyPath] == shown[keyPath: one.keyPath] {
                    updated[keyPath: one.keyPath] = .default
                }
            }
            return updated
        }
    }
}

// MARK: - Texts

public extension TGHubStrings {
    var chatExceptions: String { return self.pick("Исключения чатов", "Chat Exceptions") }
    var exceptionsAll: String { return self.pick("Все", "All") }
    var exceptionsNone: String { return self.pick("Исключений нет. Они задаются в самом чате: меню → «TGHub».", "No exceptions. They are set in the chat itself: menu → “TGHub”.") }
    var exceptionReset: String { return self.pick("Вернуть «По умолчанию»", "Reset to Default") }
    var exceptionsResetAll: String { return self.pick("Сбросить все", "Reset All") }
    var exceptionOpenChat: String { return self.pick("Открыть чат", "Open Chat") }

    func unknownChat(_ peerId: PeerId) -> String {
        return "\(self.pick("Неизвестный чат", "Unknown Chat")) \(tghubPeerIdText(peerId, botApi: false))"
    }

    func exceptionTitle(_ kind: TGHubExceptionKind) -> String {
        switch kind {
        case .saving:
            return self.exceptionSaving
        case .reading:
            return self.exceptionReading
        case .typing:
            return self.exceptionTyping
        }
    }

    func exceptionMode(_ kind: TGHubExceptionKind, _ mode: TGHubExceptionMode) -> String {
        switch mode {
        case .default:
            return self.exceptionDefault
        case .never:
            return kind == .saving ? self.saveNever : kind == .reading ? self.readNever : self.typingNever
        case .always:
            return kind == .saving ? self.saveAlways : kind == .reading ? self.readAlways : self.typingAlways
        }
    }

    /// "Не сохранять · Никогда не читать".
    func exceptionSummary(_ exception: TGHubChatException) -> String {
        return TGHubExceptionKind.allCases.filter({ exception.has($0) }).map({ self.exceptionMode($0, exception[keyPath: $0.keyPath]) }).joined(separator: " · ")
    }

    func exceptionsResetQuestion(_ count: Int) -> String {
        return self.pick("Сбросить исключения чатов: \(count)?", count == 1 ? "Reset the exceptions of 1 chat?" : "Reset the exceptions of \(count) chats?")
    }

    /// What the reset does, with a warning only if somebody will see more than now.
    func exceptionsResetText(_ weaker: TGHubWeakerChats, staysElsewhere: Bool) -> String {
        var parts = [self.pick("Для этих чатов снова будут действовать общие настройки «Сохранения сообщений» и «Режима призрака».", "The general settings of Message Saving and Ghost Mode will apply to these chats again.")]
        if weaker.always > 0 {
            parts.append(self.pick("После сброса чаты, которые вы открываете, снова будут отмечаться прочитанными, а «печатает» — отправляться: \(weaker.always).", "After the reset, chats you open will be marked as read again, or “typing” will be sent: \(weaker.always)."))
        }
        if weaker.onAction > 0 {
            parts.append(self.pick("После сброса ваше сообщение или реакция снова отметит чат прочитанным («Читать при действиях»): \(weaker.onAction).", "After the reset, your message or reaction will mark the chat as read again (“Read on interaction”): \(weaker.onAction)."))
        }
        if staysElsewhere {
            parts.append(self.pick("На других ваших устройствах исключения «Чтение» и «Печатает» останутся.", "On your other devices the Reading and Typing exceptions stay."))
        }
        return parts.joined(separator: "\n\n")
    }
}
