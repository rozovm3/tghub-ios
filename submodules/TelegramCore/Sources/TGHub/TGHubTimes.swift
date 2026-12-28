import Foundation
import Postbox

// TGHub: "Save Read Time" and "Save Last Seen", what is known of when the other person read my messages and was there, for
// the cases in which Telegram does not say it (docs/spec/read-date-last-seen.md in the TGHub repository). Here is what
// needs neither the database nor the network. How it is collected and kept: TGHubTimesContext.swift.

/// The messages after `minId` up to `maxId` were read at `date`, or between `after` and it.
public struct TGHubReadTime: Equatable {
    /// For `after`: the time is exact.
    static let exact: Int32 = -1
    /// How long a packet that comes at once is under way.
    static let packetDelay: Int32 = 2

    public let minId: Int32
    public let maxId: Int32
    public let after: Int32
    public let date: Int32

    init(minId: Int32, maxId: Int32, after: Int32, date: Int32) {
        self.minId = minId
        self.maxId = maxId
        self.after = after
        self.date = date
    }

    /// What an update says that my messages up to `maxId` are read; nil: nothing certain.
    /// `before`: up to where they were read until now. `packetDate`: the date of the packets it came with, unless it was
    /// fetched later. Of several packets that waited for each other that is the date of the first, so only a fresh one is
    /// that of the read; of another it is known that the read is not older.
    /// `contact`: the last moment up to which everything had come, 0 if there is none.
    static func read(maxId: Int32, before: Int32?, packetDate: Int32?, contact: Int32, now: Int32) -> TGHubReadTime? {
        // Without the mark before, only of the last message is it known that it was not read earlier.
        let minId = before.flatMap { $0 > 0 ? $0 : nil } ?? (maxId - 1)
        guard maxId > 0, minId < maxId else {
            return nil
        }
        if let packetDate {
            if abs(now - packetDate) <= TGHubReadTime.packetDelay {
                return TGHubReadTime(minId: minId, maxId: maxId, after: TGHubReadTime.exact, date: packetDate)
            }
            return TGHubReadTime(minId: minId, maxId: maxId, after: max(contact, packetDate), date: max(contact, packetDate, now))
        }
        guard contact > 0, contact <= now else {
            return nil
        }
        return TGHubReadTime(minId: minId, maxId: maxId, after: contact, date: now)
    }

    /// One record per person: only one that reaches further takes its place.
    func isReplaced(by other: TGHubReadTime) -> Bool {
        return other.maxId > self.maxId
    }

    public func contains(_ id: Int32) -> Bool {
        return id > self.minId && id <= self.maxId
    }

    public enum Moment: Equatable {
        /// To the second.
        case exact(Int32)
        /// To the minute.
        case minute(Int32)
        case between(Int32, Int32)
    }

    /// When a message sent at `timestamp` was read.
    public func moment(sentAt timestamp: Int32) -> Moment {
        if self.after == TGHubReadTime.exact {
            return .exact(max(self.date, timestamp))
        }
        let from = max(self.after, timestamp)
        if from / 60 >= self.date / 60 {
            return .minute(self.date)
        }
        return .between(from, self.date)
    }
}

/// By what it is known that a person was there. The numbers are kept, so none is ever given another meaning.
public enum TGHubSeenReason: Int32, CaseIterable {
    case message = 1
    case edit = 2
    case reaction = 3
    case typing = 4
    case recording = 5
    case read = 6
    case online = 7
    case story = 8
    case called = 9
    case answered = 10
    case declined = 11
    case videoChat = 12
    case joined = 13
    case left = 14
    case pinned = 15
    case theme = 16
    case timer = 17
    case screenshot = 18
    case photo = 19
    case name = 20
    case emojiStatus = 21
    case storyView = 22
    case vote = 23
    case groupRead = 24
    case gift = 25
    case payment = 26
    case game = 27
}

/// The last moment at which a person who hides the time certainly used Telegram.
public struct TGHubSeenTime: Equatable {
    public let date: Int32
    /// nil: a reason of a later version.
    public let reason: TGHubSeenReason?

    init(date: Int32, reason: TGHubSeenReason?) {
        self.date = date
        self.reason = reason
    }

    /// To the minute, as it is shown: typing comes every few seconds.
    func isReplaced(by date: Int32) -> Bool {
        return date / 60 > self.date / 60
    }
}

/// Whether Telegram gives no time for the person: "recently", "within a week", "within a month", "long ago".
func tghubHidesTime(_ presence: TelegramUserPresence?) -> Bool {
    if let presence, case .present = presence.status {
        return false
    }
    return true
}

/// How many days ago at most the person was there by this status; nil: it does not say.
func tghubDaysOfStatus(_ status: UserPresenceStatus?) -> Int32? {
    switch status {
    case .recently:
        return 3
    case .lastWeek:
        return 7
    case .lastMonth:
        return 31
    case .some(.none), .present, nil:
        return nil
    }
}

/// Whether a record of this date is shown in place of Telegram's status: not if that gives the time itself, speaks of a
/// later one, or says "online".
func tghubShowsSeen(date: Int32, presence: TelegramUserPresence?, now: Int32) -> Bool {
    guard tghubHidesTime(presence) else {
        return false
    }
    if let presence, presence.lastActivity + 30 >= now, case .recently = presence.status {
        return false
    }
    if let days = tghubDaysOfStatus(presence?.status) {
        return date >= now - days * 24 * 60 * 60
    }
    return true
}

/// People only: no bots, service or support accounts, deleted ones, and not the user.
func tghubIsPersonWithTimes(_ user: TelegramUser, accountPeerId: PeerId) -> Bool {
    return user.id.namespace == Namespaces.Peer.CloudUser && user.id != accountPeerId && user.botInfo == nil && !user.isDeleted && !user.flags.contains(.isSupport) && !isServicePeer(user) && !user.id.isAnonymousSavedMessages
}

// MARK: - Signs

/// The person certainly used Telegram at `date`.
struct TGHubSeenSign: Equatable {
    let peerId: PeerId
    let date: Int32
    let reason: TGHubSeenReason
    /// The chat it comes from; nil: not from one, or not known.
    let chatId: PeerId?

    init(peerId: PeerId, date: Int32, reason: TGHubSeenReason, chatId: PeerId?) {
        self.peerId = peerId
        self.date = date
        self.reason = reason
        self.chatId = chatId
    }
}

/// What a message that is being stored tells: who wrote, edited and reacted, each with the date of the event, so that an
/// old message loaded now says nothing of today.
func tghubSeenSigns(_ message: TGHubStoredMessage, accountPeerId: PeerId) -> [TGHubSeenSign] {
    guard message.id.namespace == Namespaces.Message.Cloud || message.id.namespace == Namespaces.Message.SecretIncoming else {
        return []
    }
    let chatId = message.id.peerId
    var result: [TGHubSeenSign] = []
    var action: TelegramMediaActionType?
    // Edited without the author: a live location, a poll or a list that others change, a game's score.
    var isEditedByOthers = false
    for media in message.media {
        if let media = media as? TelegramMediaAction {
            action = media.action
            isEditedByOthers = true
        } else if let media = media as? TelegramMediaMap {
            if media.liveBroadcastingTimeout != nil {
                isEditedByOthers = true
            }
        } else if media is TelegramMediaPoll || media is TelegramMediaTodo || media is TelegramMediaGame {
            isEditedByOthers = true
        }
    }
    var isWrittenByHand = !message.flags.contains(.WasScheduled) && !(message.forwardInfo?.flags.contains(.isImported) ?? false)
    var editDate: Int32?
    for attribute in message.attributes {
        if let attribute = attribute as? EditedMessageAttribute {
            if !attribute.isHidden && attribute.date > message.timestamp {
                editDate = attribute.date
            }
        } else if attribute is InlineBusinessBotMessageAttribute {
            isWrittenByHand = false
        } else if attribute is InlineBotMessageAttribute {
            isEditedByOthers = true
        } else if let attribute = attribute as? NotificationInfoMessageAttribute {
            if attribute.flags.contains(.automaticMessage) {
                isWrittenByHand = false
            }
        } else if let attribute = attribute as? ReactionsMessageAttribute {
            for recent in attribute.recentPeers {
                if !recent.isMy, recent.peerId.namespace == Namespaces.Peer.CloudUser, let date = recent.timestamp {
                    result.append(TGHubSeenSign(peerId: recent.peerId, date: date, reason: .reaction, chatId: chatId))
                }
            }
        }
    }
    if !message.flags.contains(.Incoming) {
        // My call: an unanswered one says nothing, and "hung up" without a duration may be me.
        if case let .phoneCall(_, discardReason, duration, _) = action, chatId.namespace == Namespaces.Peer.CloudUser {
            if (duration ?? 0) > 0 {
                result.append(TGHubSeenSign(peerId: chatId, date: message.timestamp, reason: .answered, chatId: chatId))
            } else if discardReason == .busy {
                result.append(TGHubSeenSign(peerId: chatId, date: message.timestamp, reason: .declined, chatId: chatId))
            }
        }
        return result.filter { $0.peerId != accountPeerId }
    }
    if isWrittenByHand, let authorId = message.authorId, authorId.namespace == Namespaces.Peer.CloudUser {
        if let action {
            if let reason = tghubSeenReason(action, authorId: authorId) {
                result.append(TGHubSeenSign(peerId: authorId, date: message.timestamp, reason: reason, chatId: chatId))
            }
        } else {
            result.append(TGHubSeenSign(peerId: authorId, date: message.timestamp, reason: .message, chatId: chatId))
        }
        if let editDate, !isEditedByOthers {
            result.append(TGHubSeenSign(peerId: authorId, date: editDate, reason: .edit, chatId: chatId))
        }
    }
    return result.filter { $0.peerId != accountPeerId }
}

/// What the author of a service message did with their own hand; nil for all else, also for what this version does not know.
private func tghubSeenReason(_ action: TelegramMediaActionType, authorId: PeerId) -> TGHubSeenReason? {
    switch action {
    case .phoneCall, .conferenceCall:
        return .called
    case let .addedMembers(peerIds):
        return peerIds == [authorId] ? .joined : nil
    case .joinedByLink, .joinedViaCommunity:
        // Not "by request": that is when an admin let the person in.
        return .joined
    case let .removedMembers(peerIds):
        return peerIds == [authorId] ? .left : nil
    case .pinnedMessageUpdated:
        return .pinned
    case .setChatTheme, .setChatWallpaper, .setSameChatWallpaper:
        return .theme
    case let .messageAutoremoveTimeoutUpdated(_, autoSettingSource):
        return autoSettingSource == nil ? .timer : nil
    case .historyScreenshot:
        return .screenshot
    case let .giftCode(_, fromGiveaway, _, _, _, _, _, _, _, _, _):
        return fromGiveaway ? nil : .gift
    case let .starGift(_, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, isAuctionAcquired, _, _):
        // Won, whenever the auction ended.
        return isAuctionAcquired ? nil : .gift
    case .giftPremium, .giftStars, .giftTon, .starGiftUnique:
        return .gift
    case let .paymentSent(_, _, _, _, isRecurringUsed):
        return isRecurringUsed ? nil : .payment
    case .gramTransfer:
        return .payment
    case .gameScore:
        return .game
    default:
        return nil
    }
}
