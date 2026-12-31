import Foundation
import Postbox
import SwiftSignalKit

// TGHub Ghost Mode v1.1, "Hide read on my side": while automatic reads are held back, the user's own UI shows
// what was already on screen as read; the server and the other side still see it unread.
//
// Display only. Where v1 holds an automatic read back (`tghubHoldsAutomaticRead`, the interactive read action), the
// message it would have read is kept here as a local mark per chat (and per topic or comment thread). The UI treats
// incoming messages up to the mark as read. `PeerReadState` and every synchronization stay untouched; nothing is sent.
// Behaviour and tests: docs/spec/ghost-mode.md («Поведение v1.1», test 13) in the TGHub repository.
//
// The same state adds what counts here only: deleted messages whose kept copies have not been seen
// (TGHubUnseenCopies.swift), with Ghost Mode or without.

public enum TGHubReadMarksKeys {
    // "TGH" 02, next to the Ghost Mode settings ("TGH" 01). Local only: preferences are never synchronized.
    public static let account: ValueBoxKey = {
        let key = ValueBoxKey(length: 4)
        key.setInt32(0, value: 0x5447_4802)
        return key
    }()
}

public struct TGHubReadMarkKey: Hashable {
    public let peerId: PeerId
    public let threadId: Int64?

    public init(peerId: PeerId, threadId: Int64?) {
        self.peerId = peerId
        self.threadId = threadId
    }
}

/// For each chat (and topic or comment thread), the id of the newest incoming message shown on screen while reads were
/// held back. Marks only grow; one is dropped once the server's own read reaches it.
public struct TGHubReadMarks: Codable, Equatable {
    /// More than this and the oldest recorded go first.
    static let maxCount = 1000

    public private(set) var marks: [TGHubReadMarkKey: Int32]
    /// The keys in the order they were first recorded.
    private var order: [TGHubReadMarkKey]

    public init() {
        self.marks = [:]
        self.order = []
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: StringCodingKey.self)
        let peerIds: [Int64] = (try? container.decodeIfPresent([Int64].self, forKey: "p")) ?? []
        let threadIds: [Int64] = (try? container.decodeIfPresent([Int64].self, forKey: "t")) ?? []
        let ids: [Int32] = (try? container.decodeIfPresent([Int32].self, forKey: "i")) ?? []
        var marks: [TGHubReadMarkKey: Int32] = [:]
        var order: [TGHubReadMarkKey] = []
        if peerIds.count == threadIds.count && peerIds.count == ids.count {
            for i in 0 ..< peerIds.count {
                let key = TGHubReadMarkKey(peerId: PeerId(peerIds[i]), threadId: threadIds[i] == 0 ? nil : threadIds[i])
                if let current = marks[key] {
                    marks[key] = max(current, ids[i])
                } else {
                    order.append(key)
                    marks[key] = ids[i]
                }
            }
        }
        self.marks = marks
        self.order = order
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: StringCodingKey.self)
        try container.encode(self.order.map { $0.peerId.toInt64() }, forKey: "p")
        try container.encode(self.order.map { $0.threadId ?? 0 }, forKey: "t")
        try container.encode(self.order.map { self.marks[$0] ?? 0 }, forKey: "i")
    }

    public func mark(peerId: PeerId, threadId: Int64?) -> Int32? {
        return self.marks[TGHubReadMarkKey(peerId: peerId, threadId: threadId)]
    }

    /// Every key with a mark (chats, topics and threads), in the order they were first recorded.
    public var keys: [TGHubReadMarkKey] {
        return self.order
    }

    /// The chats (not topics or threads) with a mark. A secret chat's mark is a date, not a message id: its read state
    /// is by date (`tghubSecretChatReadState`).
    public var chatPeerIds: [PeerId] {
        return self.order.filter({ $0.threadId == nil }).map(\.peerId)
    }

    /// Whether a message of a chat (not a secret one), `threadId`: its topic, was seen while reads were held back, here or on
    /// another device with Sync. What Ghost Mode hides does not matter here: seen stays seen after it has been turned off.
    public func isSeen(peerId: PeerId, threadId: Int64?, id: Int32) -> Bool {
        if let mark = self.mark(peerId: peerId, threadId: nil), id <= mark {
            return true
        }
        if let threadId, let mark = self.mark(peerId: peerId, threadId: threadId), id <= mark {
            return true
        }
        return false
    }

    func isSeen(_ message: Message) -> Bool {
        guard message.flags.contains(.Incoming) else {
            return false
        }
        if message.id.peerId.namespace == Namespaces.Peer.SecretChat {
            guard let mark = self.mark(peerId: message.id.peerId, threadId: nil) else {
                return false
            }
            return message.timestamp <= mark
        }
        guard message.id.namespace == Namespaces.Message.Cloud else {
            return false
        }
        return self.isSeen(peerId: message.id.peerId, threadId: message.threadId, id: message.id.id)
    }

    mutating func set(_ key: TGHubReadMarkKey, id: Int32) {
        if self.marks[key] == nil {
            self.order.append(key)
        }
        self.marks[key] = id
    }

    /// What was seen in a chat shown whole has been seen in each of these topics of it as well (`tghubMarksWithTopics`).
    mutating func raiseTopics(peerId: PeerId, threadIds: [Int64]) {
        guard let mark = self.mark(peerId: peerId, threadId: nil) else {
            return
        }
        for threadId in threadIds {
            let key = TGHubReadMarkKey(peerId: peerId, threadId: threadId)
            if (self.marks[key] ?? 0) < mark {
                self.set(key, id: mark)
            }
        }
    }

    mutating func remove(where f: (TGHubReadMarkKey, Int32) -> Bool) {
        var removed = Set<TGHubReadMarkKey>()
        for key in self.order {
            if let id = self.marks[key], f(key, id) {
                removed.insert(key)
            }
        }
        if removed.isEmpty {
            return
        }
        self.order.removeAll(where: { removed.contains($0) })
        for key in removed {
            self.marks.removeValue(forKey: key)
        }
    }

    mutating func limit(to count: Int) {
        if self.order.count <= count {
            return
        }
        let dropCount = self.order.count - count
        for key in self.order.prefix(dropCount) {
            self.marks.removeValue(forKey: key)
        }
        self.order.removeFirst(dropCount)
    }

    /// The same where the marks that were there stay: the first of `added`, which have just been recorded, go instead. The
    /// result: those that went.
    mutating func limit(to count: Int, dropping added: [TGHubReadMarkKey]) -> Set<TGHubReadMarkKey> {
        let dropCount = self.order.count - count
        if dropCount <= 0 {
            return Set()
        }
        let dropped = Set(added.filter({ self.marks[$0] != nil }).prefix(dropCount))
        self.remove(where: { key, _ in dropped.contains(key) })
        return dropped
    }
}

/// What the UI hides of one chat, or of one topic or comment thread, and what it adds.
public struct TGHubHiddenReadPeer: Equatable {
    public let mark: Int32
    /// The server's read edge when this was counted.
    public let maxIncomingReadId: Int32
    /// The server's unread count when this was counted.
    public let serverCount: Int32
    /// How many of those unread messages are at or below the mark: the UI does not show them.
    public let hiddenCount: Int32
    /// The chat list group the chat is counted in, nil when it is in none.
    public let groupId: PeerGroupId?
    public let summaryTags: PeerSummaryCounterTags
    public let isRemovedFromTotalUnreadCount: Bool
    /// A topic's or thread's incoming messages after the mark, counted from the stored history; nil when that cannot be
    /// told (a hole, too many messages).
    public let visibleUnreadCount: Int32?
    /// The unseen mentions and reactions the counters hold, and how many of them are at or below the mark.
    public let mentionCount: Int32
    public let hiddenMentionCount: Int32
    public let reactionCount: Int32
    public let hiddenReactionCount: Int32
    /// A forum's: how many of the unread topics its row counts show as read. Nil for a chat, whose row counts messages.
    public let hiddenTopicCount: Int32?
    /// Where the row counts topics: how many unread messages the chat shown whole hides (a bot's "All").
    let hiddenMessageCount: Int32
    /// How many kept copies of deleted messages have not been seen. A forum's: in the topics its row counts.
    public let copyCount: Int32
    /// A topic's: the messages after the mark that Telegram's count of it lacks (`tghubUncountedUnread`). Apart from the
    /// copies: a chat's own count has these messages.
    let uncountedCount: Int32
    /// A forum's: how many topics its row counts besides, for such copies or messages alone.
    let addedTopicCount: Int32
    /// A forum's: whether only muted topics are unread as its row shows it. Nil for a chat, and when no topic is unread.
    let isRowMuted: Bool?
    /// Only such copies make it unread as the UI shows it: "Mark as read" has nothing to tell Telegram.
    let isUnreadOnlyByCopies: Bool
    /// What the chat's part in its group's totals changes by: unread messages (a forum counts as one), unread chats.
    let messageDelta: Int32
    let chatDelta: Int32

    /// Without the deltas they follow from what is hidden.
    init(mark: Int32, maxIncomingReadId: Int32, serverCount: Int32, hiddenCount: Int32, groupId: PeerGroupId?, summaryTags: PeerSummaryCounterTags, isRemovedFromTotalUnreadCount: Bool, visibleUnreadCount: Int32? = nil, mentionCount: Int32 = 0, hiddenMentionCount: Int32 = 0, reactionCount: Int32 = 0, hiddenReactionCount: Int32 = 0, hiddenTopicCount: Int32? = nil, hiddenMessageCount: Int32 = 0, copyCount: Int32 = 0, uncountedCount: Int32 = 0, addedTopicCount: Int32 = 0, isRowMuted: Bool? = nil, isUnreadOnlyByCopies: Bool = false, messageDelta: Int32? = nil, chatDelta: Int32? = nil) {
        self.mark = mark
        self.maxIncomingReadId = maxIncomingReadId
        self.serverCount = serverCount
        self.hiddenCount = hiddenCount
        self.groupId = groupId
        self.summaryTags = summaryTags
        self.isRemovedFromTotalUnreadCount = isRemovedFromTotalUnreadCount
        self.visibleUnreadCount = visibleUnreadCount
        self.mentionCount = mentionCount
        self.hiddenMentionCount = hiddenMentionCount
        self.reactionCount = reactionCount
        self.hiddenReactionCount = hiddenReactionCount
        self.hiddenTopicCount = hiddenTopicCount
        self.hiddenMessageCount = hiddenMessageCount
        self.copyCount = copyCount
        self.uncountedCount = uncountedCount
        self.addedTopicCount = addedTopicCount
        self.isRowMuted = isRowMuted
        self.isUnreadOnlyByCopies = isUnreadOnlyByCopies
        self.messageDelta = messageDelta ?? -hiddenCount
        self.chatDelta = chatDelta ?? (serverCount > 0 && hiddenCount >= serverCount ? -1 : 0)
    }

    /// How much the count of the chat's row loses: messages, for a forum topics.
    fileprivate var hiddenRowCount: Int32 {
        return self.hiddenTopicCount ?? self.hiddenCount
    }

    /// What the count of the chat's row gains.
    fileprivate var addedRowCount: Int32 {
        return self.hiddenTopicCount != nil ? self.addedTopicCount : self.copyCount + self.uncountedCount
    }

    /// Everything unread is at or below the mark, and no copy is unseen: the chat shows as read.
    public var isFullyHidden: Bool {
        return self.chatDelta < 0
    }

    /// Unread, although Telegram has it as read.
    fileprivate var isUnreadByCopies: Bool {
        return self.chatDelta > 0
    }

    /// Every unseen mention is at or below the mark.
    public var hidesMentions: Bool {
        return self.hiddenMentionCount > 0 && self.hiddenMentionCount >= self.mentionCount
    }

    /// Every unseen reaction is at or below the mark.
    public var hidesReactions: Bool {
        return self.hiddenReactionCount > 0 && self.hiddenReactionCount >= self.reactionCount
    }

    /// `combinedState` as the UI shows it: read up to the mark, with the unseen copies. Nil when nothing changes (the
    /// server read reached the mark, the chat is marked unread by hand, nothing is unread).
    func apply(_ combinedState: CombinedPeerReadState) -> CombinedPeerReadState? {
        // The list of topics gives one that was never read the group's read position: at the mark, or after it when there is
        // only an unseen copy and no mark. While the count is the one counted, that is not a read.
        let isCountedTopic = self.visibleUnreadCount != nil && combinedState.count == self.serverCount
        // Only a topic hides something at the read position itself (`tghubHiddenThreadReadCount`).
        let isAtReadPosition = self.maxIncomingReadId == self.mark || isCountedTopic
        let isNeverRead = isCountedTopic && self.maxIncomingReadId == 0 && self.mark == 0
        let hidden = tghubApplyHiddenRead(combinedState, mark: self.mark, allowsReadPosition: isAtReadPosition, ignoresReadPosition: isNeverRead, hiddenCount: { _ in self.hiddenRowCount })
        if self.addedRowCount <= 0 {
            return hidden
        }
        return tghubAddingUnread(hidden ?? combinedState, count: self.addedRowCount) ?? hidden
    }
}

/// The read state with `count` more unread messages. Nil when it has no incoming messages to count.
func tghubAddingUnread(_ combinedState: CombinedPeerReadState, count added: Int32) -> CombinedPeerReadState? {
    guard let index = combinedState.states.firstIndex(where: { $0.0 == Namespaces.Message.Cloud || $0.0 == Namespaces.Message.SecretIncoming }) else {
        return nil
    }
    var states = combinedState.states
    switch states[index].1 {
    case let .idBased(maxIncomingReadId, maxOutgoingReadId, maxKnownId, count, markedUnread):
        states[index].1 = .idBased(maxIncomingReadId: maxIncomingReadId, maxOutgoingReadId: maxOutgoingReadId, maxKnownId: maxKnownId, count: max(0, count) + added, markedUnread: markedUnread)
    case let .indexBased(maxIncomingReadIndex, maxOutgoingReadIndex, count, markedUnread):
        states[index].1 = .indexBased(maxIncomingReadIndex: maxIncomingReadIndex, maxOutgoingReadIndex: maxOutgoingReadIndex, count: max(0, count) + added, markedUnread: markedUnread)
    }
    return CombinedPeerReadState(states: states)
}

/// What a chat's part in its group's totals changes by. Telegram counts a chat marked unread by hand with nothing unread in
/// it as one message. `shown`: the unread messages the UI shows.
func tghubTotalsDelta(count: Int32, isMarkedUnread: Bool, shown: Int32) -> (messages: Int32, chats: Int32) {
    let part: (Int32) -> Int32 = { value in
        return isMarkedUnread ? max(1, value) : max(0, value)
    }
    return (part(shown) - part(count), (part(shown) > 0 ? 1 : 0) - (part(count) > 0 ? 1 : 0))
}

/// A secret chat's read state of incoming messages: by date (index), not by id. Nil for other chats.
private func tghubSecretChatReadState(_ combinedState: CombinedPeerReadState) -> (position: Int, maxIncomingReadIndex: MessageIndex, maxOutgoingReadIndex: MessageIndex, count: Int32, markedUnread: Bool)? {
    guard let position = combinedState.states.firstIndex(where: { $0.0 == Namespaces.Message.SecretIncoming }), case let .indexBased(maxIncomingReadIndex, maxOutgoingReadIndex, count, markedUnread) = combinedState.states[position].1 else {
        return nil
    }
    return (position, maxIncomingReadIndex, maxOutgoingReadIndex, count, markedUnread)
}

/// `allowsReadPosition`: a mark right at the read position hides something as well, which only a wrong count can have.
/// `ignoresReadPosition`: the read position is not the topic's own (`TGHubHiddenReadPeer.apply`).
private func tghubApplyHiddenRead(_ combinedState: CombinedPeerReadState, mark: Int32, allowsReadPosition: Bool = false, ignoresReadPosition: Bool = false, hiddenCount: (Int32) -> Int32) -> CombinedPeerReadState? {
    if combinedState.markedUnread {
        return nil
    }
    // A secret chat: the mark is the date of the newest message seen; everything up to that date reads as read.
    if let secret = tghubSecretChatReadState(combinedState) {
        if secret.count <= 0 || secret.maxIncomingReadIndex.timestamp >= mark {
            return nil
        }
        let visibleCount = max(0, secret.count - hiddenCount(secret.count))
        if visibleCount == secret.count {
            return nil
        }
        let peerId = secret.maxIncomingReadIndex.id.peerId
        var states = combinedState.states
        states[secret.position] = (Namespaces.Message.SecretIncoming, .indexBased(maxIncomingReadIndex: MessageIndex.upperBound(peerId: peerId, timestamp: mark, namespace: Namespaces.Message.SecretIncoming), maxOutgoingReadIndex: secret.maxOutgoingReadIndex, count: visibleCount, markedUnread: secret.markedUnread))
        return CombinedPeerReadState(states: states)
    }
    guard let index = combinedState.states.firstIndex(where: { $0.0 == Namespaces.Message.Cloud }), case let .idBased(maxIncomingReadId, maxOutgoingReadId, maxKnownId, count, markedUnread) = combinedState.states[index].1 else {
        return nil
    }
    if count <= 0 {
        return nil
    }
    if !ignoresReadPosition && (maxIncomingReadId > mark || (maxIncomingReadId == mark && !allowsReadPosition)) {
        return nil
    }
    let visibleCount = max(0, count - hiddenCount(count))
    if visibleCount == count {
        return nil
    }
    var states = combinedState.states
    states[index] = (Namespaces.Message.Cloud, .idBased(maxIncomingReadId: max(maxIncomingReadId, mark), maxOutgoingReadId: maxOutgoingReadId, maxKnownId: max(maxKnownId, mark), count: visibleCount, markedUnread: markedUnread))
    return CombinedPeerReadState(states: states)
}

/// What the UI hides now, for every chat, topic and thread with a mark, and the unseen copies it adds. While "Don't read
/// messages" is off there are only those.
public struct TGHubHiddenReadState: Equatable {
    public static let empty = TGHubHiddenReadState(peers: [:])

    /// The chats. A forum is one too: its row reads as read when every unmuted unread topic the chat list looks at is.
    public let peers: [PeerId: TGHubHiddenReadPeer]
    /// The forum topics and the comment (reply) threads.
    public let threads: [TGHubReadMarkKey: TGHubHiddenReadPeer]
    /// The channel posts whose comments are all at or below the mark, with the mark: the post's id in its channel.
    public let commentMarks: [MessageId: Int32]

    public init(peers: [PeerId: TGHubHiddenReadPeer], threads: [TGHubReadMarkKey: TGHubHiddenReadPeer] = [:], commentMarks: [MessageId: Int32] = [:]) {
        self.peers = peers
        self.threads = threads
        self.commentMarks = commentMarks
    }

    public var isEmpty: Bool {
        return self.peers.isEmpty && self.threads.isEmpty && self.commentMarks.isEmpty
    }

    public func isFullyHidden(peerId: PeerId) -> Bool {
        return self.peers[peerId]?.isFullyHidden ?? false
    }

    /// Whether a chat or topic shows as read although Telegram has it as unread.
    public func isFullyHidden(peerId: PeerId, threadId: Int64?) -> Bool {
        return self.entry(peerId: peerId, threadId: threadId)?.isFullyHidden ?? false
    }

    /// Whether a chat Telegram has as `isUnread` shows as unread.
    public func isUnread(peerId: PeerId, isUnread: Bool) -> Bool {
        guard let peer = self.peers[peerId] else {
            return isUnread
        }
        return peer.isUnreadByCopies || (isUnread && !peer.isFullyHidden)
    }

    /// Whether the chat's row counts something as unread that Telegram's count of it lacks: "Read" has something to do. Also
    /// where only muted topics have it, which `isUnread` leaves out, as Telegram does in its totals.
    public func hasAddedUnread(peerId: PeerId) -> Bool {
        return (self.peers[peerId]?.addedRowCount ?? 0) > 0
    }

    /// `hasAddedUnread` of any chat in a chat list group.
    public func hasAddedUnread(groupId: PeerGroupId) -> Bool {
        return self.peers.values.contains(where: { $0.groupId == groupId && $0.addedRowCount > 0 })
    }

    /// The chats that show as unread although Telegram has them as read: a folder without read chats is to have them too.
    public var unreadOnlyHerePeerIds: Set<PeerId> {
        return Set(self.peers.filter({ $0.value.isUnreadByCopies }).map { $0.key })
    }

    /// The chats of `hasAddedUnread`.
    var addedUnreadPeerIds: [PeerId] {
        return self.peers.filter({ $0.value.addedRowCount > 0 }).map { $0.key }
    }

    /// Whether only unseen copies of deleted messages make the chat or topic unread as the UI shows it.
    func isUnreadOnlyByCopies(peerId: PeerId, threadId: Int64?) -> Bool {
        return self.entry(peerId: peerId, threadId: threadId)?.isUnreadOnlyByCopies ?? false
    }

    private func entry(peerId: PeerId, threadId: Int64?) -> TGHubHiddenReadPeer? {
        if let threadId {
            return self.threads[TGHubReadMarkKey(peerId: peerId, threadId: threadId)]
        } else {
            return self.peers[peerId]
        }
    }

    /// A chat's unread count as the UI shows it.
    public func unreadCount(peerId: PeerId, count: Int) -> Int {
        guard let peer = self.peers[peerId] else {
            return count
        }
        return max(0, count - Int(peer.hiddenRowCount)) + Int(peer.addedRowCount)
    }

    /// A chat's unread count as the UI shows it.
    public func unreadCount(peerId: PeerId, count: Int32) -> Int32 {
        guard let peer = self.peers[peerId] else {
            return count
        }
        return max(0, count - peer.hiddenRowCount) + peer.addedRowCount
    }

    /// The unread messages of a chat shown whole, also of one whose row counts topics.
    public func messageCount(peerId: PeerId, count: Int) -> Int {
        guard let peer = self.peers[peerId], peer.hiddenTopicCount != nil else {
            return self.unreadCount(peerId: peerId, count: count)
        }
        return max(0, count - Int(peer.hiddenMessageCount)) + Int(peer.copyCount)
    }

    /// The unread badges of chats (the count, whether the chat is muted) as the UI shows them: none when nothing is left.
    public func unreadBadges(_ badges: [PeerId: (Int32, Bool)]) -> [PeerId: (Int32, Bool)] {
        if self.peers.isEmpty {
            return badges
        }
        var result = badges
        for (peerId, badge) in badges where badge.0 > 0 {
            let count: Int32 = self.unreadCount(peerId: peerId, count: badge.0)
            if count > 0 {
                result[peerId] = (count, badge.1)
            } else {
                result.removeValue(forKey: peerId)
            }
        }
        // Read for Telegram, so not among them.
        for (peerId, peer) in self.peers where peer.addedRowCount > 0 && (badges[peerId]?.0 ?? 0) <= 0 {
            result[peerId] = (peer.addedRowCount, peer.isRemovedFromTotalUnreadCount)
        }
        return result
    }

    /// A topic's or comment thread's unread count as the UI shows it: not more than what lies after the mark, the messages
    /// Telegram's count lacks and the unseen copies.
    public func unreadCount(peerId: PeerId, threadId: Int64, count: Int32) -> Int32 {
        guard let thread = self.threads[TGHubReadMarkKey(peerId: peerId, threadId: threadId)] else {
            return count
        }
        guard let visibleUnreadCount = thread.visibleUnreadCount else {
            return count + thread.addedRowCount
        }
        return max(0, min(count, visibleUnreadCount)) + thread.addedRowCount
    }

    /// A chat's or topic's unseen mention and reaction counts as the UI shows them: without those at or below the mark.
    public func unseenCounts(peerId: PeerId, threadId: Int64?, mentionCount: Int32, reactionCount: Int32) -> (mentionCount: Int32, reactionCount: Int32) {
        guard let entry = self.entry(peerId: peerId, threadId: threadId) else {
            return (mentionCount, reactionCount)
        }
        return (max(0, mentionCount - entry.hiddenMentionCount), max(0, reactionCount - entry.hiddenReactionCount))
    }

    /// Whether the comments of a channel post, whose newest comment is `maxMessageId`, are all at or below the mark.
    public func areCommentsSeen(postId: MessageId, maxMessageId: Int32) -> Bool {
        guard let mark = self.commentMarks[postId] else {
            return false
        }
        return mark >= maxMessageId
    }

    /// A chat's read counters as the UI shows them, where `isMuted` is that of the chat's own settings: then it stays, whatever
    /// is unread in its topics.
    public func readCounters(peerId: PeerId, _ readCounters: EnginePeerReadCounters) -> EnginePeerReadCounters {
        var result = self.readCounters(entry: self.peers[peerId], readCounters)
        result.isMuted = result.isMuted || readCounters.isMuted
        return result
    }

    /// Of a row of the chat list: there `isMuted` is only that of a forum's topics.
    func readCounters(entry: TGHubHiddenReadPeer?, _ readCounters: EnginePeerReadCounters) -> EnginePeerReadCounters {
        guard let entry, let state = readCounters._asReadCounters(), let updatedState = entry.apply(state) else {
            return readCounters
        }
        return EnginePeerReadCounters(state: updatedState, isMuted: entry.isRowMuted ?? readCounters.isMuted)
    }

    /// A chat list group's totals (folder tabs, the Chats tab, the app icon) without what is hidden and with what is added.
    public func totalUnreadState(_ state: ChatListTotalUnreadState, groupId: PeerGroupId) -> ChatListTotalUnreadState {
        if self.peers.isEmpty {
            return state
        }
        var result = state
        for (_, peer) in self.peers {
            guard peer.groupId == groupId, peer.messageDelta != 0 || peer.chatDelta != 0 else {
                continue
            }
            let changed: (ChatListTotalUnreadCounters?) -> ChatListTotalUnreadCounters = { value in
                return ChatListTotalUnreadCounters(messageCount: max(0, (value?.messageCount ?? 0) + peer.messageDelta), chatCount: max(0, (value?.chatCount ?? 0) + peer.chatDelta))
            }
            for tag in peer.summaryTags {
                result.absoluteCounters[tag] = changed(result.absoluteCounters[tag])
                if !peer.isRemovedFromTotalUnreadCount {
                    result.filteredCounters[tag] = changed(result.filteredCounters[tag])
                }
            }
        }
        return result
    }

    /// The main chat list's totals (`TotalReadCounters`) without what is hidden.
    public func totalReadCounters(_ counters: EngineTotalReadCounters) -> EngineTotalReadCounters {
        if self.peers.isEmpty {
            return counters
        }
        return EngineTotalReadCounters(state: self.totalUnreadState(counters._asCounters(), groupId: .root))
    }

    /// A topic of a forum's row as the UI shows it: read when everything unread in it is at or below the mark, unread
    /// while there is an unseen copy in it.
    private func forumTopicData(peerId: PeerId, _ data: EngineChatList.ForumTopicData) -> EngineChatList.ForumTopicData {
        guard let topic = self.threads[TGHubReadMarkKey(peerId: peerId, threadId: data.id)] else {
            return data
        }
        let isUnread = topic.isUnreadByCopies || (data.isUnread && !topic.isFullyHidden)
        if isUnread == data.isUnread {
            return data
        }
        return EngineChatList.ForumTopicData(id: data.id, title: data.title, iconFileId: data.iconFileId, iconColor: data.iconColor, maxOutgoingReadMessageId: data.maxOutgoingReadMessageId, isUnread: isUnread, threadPeer: data.threadPeer)
    }

    /// A monoforum's list of chats (a channel's direct messages, one row per user, `peerId` the monoforum) as the
    /// admin sees it: a row reads as read when everything unread in it is at or below its mark.
    public func monoforumChatList(peerId: PeerId, _ list: EngineChatList) -> EngineChatList {
        if self.threads.isEmpty {
            return list
        }
        var changed = false
        let items = list.items.map { item -> EngineChatList.Item in
            guard case let .chatList(threadPeerId) = item.id, let readCounters = item.readCounters, let entry = self.threads[TGHubReadMarkKey(peerId: peerId, threadId: threadPeerId.toInt64())] else {
                return item
            }
            let updatedReadCounters = self.readCounters(entry: entry, readCounters)
            if updatedReadCounters == readCounters {
                return item
            }
            changed = true
            return item.tghubWith(readCounters: updatedReadCounters, hasUnseenMentions: item.hasUnseenMentions, hasUnseenReactions: item.hasUnseenReactions, forumTopicData: item.forumTopicData, topForumTopicItems: item.topForumTopicItems)
        }
        if !changed {
            return list
        }
        return EngineChatList(items: items, groupItems: list.groupItems, additionalItems: list.additionalItems, hasEarlier: list.hasEarlier, hasLater: list.hasLater, isLoading: list.isLoading)
    }

    /// A chat list page as the UI shows it: chat rows, the rows of a forum's topics and the archive row.
    public func chatList(_ list: EngineChatList) -> EngineChatList {
        if self.peers.isEmpty && self.threads.isEmpty {
            return list
        }
        var changed = false
        let items = list.items.map { item -> EngineChatList.Item in
            let entry: TGHubHiddenReadPeer?
            let peerId = item.renderedPeer.peerId
            switch item.id {
            case let .chatList(chatPeerId):
                entry = self.peers[chatPeerId]
            case let .forum(threadId):
                entry = self.threads[TGHubReadMarkKey(peerId: peerId, threadId: threadId)]
            }
            var updatedReadCounters = item.readCounters
            if let readCounters = item.readCounters {
                updatedReadCounters = self.readCounters(entry: entry, readCounters)
            }
            let hasUnseenMentions = item.hasUnseenMentions && !(entry?.hidesMentions ?? false)
            let hasUnseenReactions = item.hasUnseenReactions && !(entry?.hidesReactions ?? false)
            var forumTopicData = item.forumTopicData
            if let data = item.forumTopicData {
                forumTopicData = self.forumTopicData(peerId: peerId, data)
            }
            let topForumTopicItems = item.topForumTopicItems.map { self.forumTopicData(peerId: peerId, $0) }
            var topicsChanged = forumTopicData !== item.forumTopicData
            if !topicsChanged {
                for index in 0 ..< min(topForumTopicItems.count, item.topForumTopicItems.count) {
                    if topForumTopicItems[index] !== item.topForumTopicItems[index] {
                        topicsChanged = true
                        break
                    }
                }
            }
            if updatedReadCounters == item.readCounters && hasUnseenMentions == item.hasUnseenMentions && hasUnseenReactions == item.hasUnseenReactions && !topicsChanged {
                return item
            }
            changed = true
            return item.tghubWith(readCounters: updatedReadCounters, hasUnseenMentions: hasUnseenMentions, hasUnseenReactions: hasUnseenReactions, forumTopicData: forumTopicData, topForumTopicItems: topForumTopicItems)
        }
        let groupItems = list.groupItems.map { groupItem -> EngineChatList.GroupItem in
            let groupId = groupItem.id._asGroup()
            var changedPeerIds = Set<PeerId>()
            var chatDelta = 0
            for (peerId, peer) in self.peers {
                if peer.groupId == groupId && peer.chatDelta != 0 {
                    changedPeerIds.insert(peerId)
                    chatDelta += Int(peer.chatDelta)
                }
            }
            if changedPeerIds.isEmpty {
                return groupItem
            }
            changed = true
            return EngineChatList.GroupItem(
                id: groupItem.id,
                topMessage: groupItem.topMessage,
                items: groupItem.items.map { item -> EngineChatList.GroupItem.Item in
                    let isUnread = self.isUnread(peerId: item.peer.peerId, isUnread: item.isUnread)
                    if isUnread != item.isUnread && changedPeerIds.contains(item.peer.peerId) {
                        return EngineChatList.GroupItem.Item(peer: item.peer, isUnread: isUnread)
                    }
                    return item
                },
                unreadCount: max(0, groupItem.unreadCount + chatDelta)
            )
        }
        if !changed {
            return list
        }
        return EngineChatList(
            items: items,
            groupItems: groupItems,
            additionalItems: list.additionalItems,
            hasEarlier: list.hasEarlier,
            hasLater: list.hasLater,
            isLoading: list.isLoading
        )
    }
}

extension EngineChatList.Item {
    func tghubWith(readCounters: EnginePeerReadCounters?, hasUnseenMentions: Bool, hasUnseenReactions: Bool, forumTopicData: EngineChatList.ForumTopicData?, topForumTopicItems: [EngineChatList.ForumTopicData]) -> EngineChatList.Item {
        return EngineChatList.Item(
            id: self.id,
            index: self.index,
            messages: self.messages,
            readCounters: readCounters,
            isMuted: self.isMuted,
            draft: self.draft,
            threadData: self.threadData,
            renderedPeer: self.renderedPeer,
            presence: self.presence,
            hasUnseenMentions: hasUnseenMentions,
            hasUnseenReactions: hasUnseenReactions,
            hasUnseenPollVotes: self.hasUnseenPollVotes,
            forumTopicData: forumTopicData,
            topForumTopicItems: topForumTopicItems,
            hasFailed: self.hasFailed,
            isContact: self.isContact,
            autoremoveTimeout: self.autoremoveTimeout,
            storyStats: self.storyStats,
            displayAsTopicList: self.displayAsTopicList,
            isPremiumRequiredToMessage: self.isPremiumRequiredToMessage,
            mediaDraftContentType: self.mediaDraftContentType,
            isSpam: self.isSpam
        )
    }
}

/// Where a chat's history opens while something is hidden, and the read state it is drawn with (the "Unread messages"
/// separator after the mark, none when everything is hidden).
public struct TGHubHiddenReadHistoryAnchor {
    public let index: MessageHistoryAnchorIndex
    public let readStates: MessageHistoryViewReadState
}

private struct TGHubHiddenReadCount {
    let maxIncomingReadId: Int32
    let serverCount: Int32
    let hiddenCount: Int32
    let state: CombinedPeerReadState
}

/// Unread messages after the mark, counted from the stored history. The server's count when that history has a gap
/// or is too long to count: then nothing is hidden. `known`: the newest message the server has told of.
private func tghubVisibleUnreadCount(transaction: Transaction, peerId: PeerId, mark: Int32, known: Int32, serverCount: Int32) -> Int32 {
    guard let topId = transaction.getTopPeerMessageId(peerId: peerId, namespace: Namespaces.Message.Cloud)?.id else {
        return tghubIsSeenWithoutMessages(mark: mark, known: known) ? 0 : serverCount
    }
    guard let range = tghubCountedThreadRange(mark: mark, top: topId, known: known) else {
        return 0
    }
    if !transaction.getHoles(peerId: peerId, threadId: nil, namespace: Namespaces.Message.Cloud, space: .everywhere, in: range).isEmpty {
        return serverCount
    }
    if topId <= mark {
        // The newer ones have been deleted.
        return 0
    }
    let limit = 300
    let ids = transaction.messageIdsInRange(peerId: peerId, namespace: Namespaces.Message.Cloud, range: range, limit: limit)
    if ids.count >= limit {
        return serverCount
    }
    var count: Int32 = 0
    for id in ids {
        if let message = transaction.getMessage(id), !message.flags.intersection(.IsIncomingMask).isEmpty {
            count += 1
        }
    }
    return min(serverCount, count)
}

/// A secret chat's unread messages after the mark (a date), counted from its newest incoming messages. The stored count
/// when there are too many to count.
private func tghubSecretChatVisibleUnreadCount(transaction: Transaction, peerId: PeerId, mark: Int32, count: Int32) -> Int32 {
    guard let topId = transaction.getTopPeerMessageId(peerId: peerId, namespace: Namespaces.Message.SecretIncoming)?.id else {
        return count
    }
    let limit = 300
    let ids = transaction.messageIdsInRange(peerId: peerId, namespace: Namespaces.Message.SecretIncoming, range: 1 ... max(1, topId), limit: limit, fromUpperBound: true)
    var visible: Int32 = 0
    var reachedMark = false
    for id in ids {
        guard let message = transaction.getMessage(id) else {
            continue
        }
        if message.timestamp > mark {
            visible += 1
        } else {
            reachedMark = true
        }
    }
    if !reachedMark && ids.count >= limit {
        return count
    }
    return min(count, visible)
}

/// Whether a chat reads by its topics: a forum, or a monoforum (a channel's direct messages) seen by the channel's
/// admin, as a list of chats with users. A user writing to a channel sees its monoforum as one chat, read as a whole.
func tghubReadsByTopic(transaction: Transaction, peer: Peer) -> Bool {
    guard let channel = peer as? TelegramChannel else {
        return false
    }
    if channel.isForum {
        return true
    }
    if channel.isMonoForum {
        if let linkedId = channel.linkedMonoforumId, let mainChannel = transaction.getPeer(linkedId) as? TelegramChannel {
            return mainChannel.hasPermission(.manageDirect)
        }
        return false
    }
    return false
}

/// A bot with topics: read by topic, and also whole, in "All".
func tghubIsBotWithTopics(_ peer: Peer) -> Bool {
    return peer is TelegramUser && peer.isForum
}

/// The marks with those of the topics of a bot raised to what was seen in "All": the ids are common to its topics.
func tghubMarksWithTopics(transaction: Transaction, marks: TGHubReadMarks, peerId: PeerId) -> TGHubReadMarks {
    guard marks.mark(peerId: peerId, threadId: nil) != nil, let peer = transaction.getPeer(peerId), tghubIsBotWithTopics(peer) else {
        return marks
    }
    var result = marks
    // As many as Telegram's own read of a whole chat reaches.
    result.raiseTopics(peerId: peerId, threadIds: transaction.getMessageHistoryThreadIndex(peerId: peerId, limit: 100).map { $0.threadId })
    return result
}

/// The mark a topic gets from "All" seen up to `seen`: its `newest` message up to there. Nil when it is no news: this much of
/// the topic is read for Telegram (`read`) or has a mark (`own`).
func tghubTopicMarkOfAll(seen: Int32, newest: Int32, own: Int32?, read: Int32) -> Int32? {
    if newest > seen || newest <= max(own ?? 0, read) {
        return nil
    }
    return newest
}

/// Whether what was seen up to `id` changes nothing. `mark`: the one there is. A group may have topics that were not known when
/// their messages were seen: it is looked through once more after each change in it. `checked`: up to where it has been since
/// the last one.
func tghubIsSeenRecorded(id: Int32, mark: Int32?, mayHaveTopics: Bool, checked: Int32?) -> Bool {
    guard let mark, mark >= id else {
        return false
    }
    return !mayHaveTopics || (checked ?? 0) >= mark
}

/// The marks the unread topics of a chat get from its "All" seen up to `seen`, each a message of its topic: other devices know
/// no mark of "All". Not more than `limit`.
func tghubTopicMarksOfAll(transaction: Transaction, marks: TGHubReadMarks, peerId: PeerId, seen: Int32, limit: Int) -> [(key: TGHubReadMarkKey, id: Int32)] {
    if seen <= 0 {
        return []
    }
    // The message seen last, or the one before it if it is not stored any more.
    guard let lastId = transaction.messageIdsInRange(peerId: peerId, namespace: Namespaces.Message.Cloud, range: 1 ... seen, limit: 1, fromUpperBound: true).first, let last = transaction.getMessage(lastId)?.index else {
        return []
    }
    let groupReadId = tghubReadEdge(transaction: transaction, key: TGHubReadMarkKey(peerId: peerId, threadId: nil)) ?? 0
    var result: [(key: TGHubReadMarkKey, id: Int32)] = []
    var topics = Set<Int64>()
    for item in transaction.getMessageHistoryThreadIndex(peerId: peerId, limit: min(100, limit)) {
        topics.insert(item.threadId)
        guard let data = item.info.data.get(MessageHistoryThreadData.self) else {
            continue
        }
        let key = TGHubReadMarkKey(peerId: peerId, threadId: item.threadId)
        // Telegram's count may lack messages of one with a mark, and of one that was never read.
        if item.info.summary.totalUnreadCount <= 0 && marks.marks[key] == nil && !tghubThreadHasStoredUnread(transaction: transaction, peerId: peerId, threadId: item.threadId, after: max(groupReadId, data.maxIncomingReadId)) {
            continue
        }
        guard let top = transaction.getMessageHistoryThreadTopMessage(peerId: peerId, threadId: item.threadId, namespaces: Set([Namespaces.Message.Cloud])) else {
            continue
        }
        var newest = top.id.id
        if newest > seen {
            guard let message = transaction.getMessagesWithThreadId(peerId: peerId, namespace: Namespaces.Message.Cloud, threadId: item.threadId, from: last, includeFrom: true, to: MessageIndex.lowerBound(peerId: peerId, namespace: Namespaces.Message.Cloud), limit: 1).first else {
                continue
            }
            newest = message.id.id
        }
        if let id = tghubTopicMarkOfAll(seen: seen, newest: newest, own: marks.marks[key], read: data.maxIncomingReadId) {
            result.append((key: key, id: id))
        }
    }
    if groupReadId >= seen || topics.count >= limit {
        return result
    }
    // Shown as one chat, a group may never have loaded its topics: those of the newest unread messages.
    let isForum = transaction.getPeer(peerId)?.isForum ?? false
    var newest: [TGHubReadMarkKey: Int32] = [:]
    for id in transaction.messageIdsInRange(peerId: peerId, namespace: Namespaces.Message.Cloud, range: (max(0, groupReadId) + 1) ... seen, limit: 100, fromUpperBound: true) {
        guard let message = transaction.tghubMessageOutline(id), message.isIncoming else {
            continue
        }
        // A message of no topic is one of "General".
        guard let threadId = message.threadId ?? (isForum && peerId.namespace == Namespaces.Peer.CloudChannel ? 1 : nil), !topics.contains(threadId) else {
            continue
        }
        let key = TGHubReadMarkKey(peerId: peerId, threadId: threadId)
        newest[key] = max(newest[key] ?? 0, id.id)
    }
    for (key, id) in newest.sorted(by: { $0.value < $1.value }).suffix(limit - topics.count) {
        // One that is known, but not among the newest topics, may have been read.
        let read = tghubReadEdge(transaction: transaction, key: key) ?? 0
        if let id = tghubTopicMarkOfAll(seen: seen, newest: id, own: marks.marks[key], read: read) {
            result.append((key: key, id: id))
        }
    }
    return result
}

/// How many of these messages of a group show as unread: the incoming ones after what was seen of their topic (`seen`).
func tghubUnseenCount(_ messages: [(id: Int32, isIncoming: Bool, seen: Int32)]) -> Int32 {
    return Int32(clamping: messages.filter({ $0.isIncoming && $0.id > $0.seen }).count)
}

/// Up to where all of these messages of a group, oldest first, show as read: to the one before the first unseen one, or to
/// `last` if there is none. `edge`: everything up to it is seen.
func tghubSeenId(_ messages: [(id: Int32, isIncoming: Bool, seen: Int32)], edge: Int32, last: Int32) -> Int32 {
    var result = edge
    for message in messages {
        if message.isIncoming && message.id > message.seen {
            return result
        }
        result = max(result, message.id)
    }
    return max(result, last)
}

/// The messages of a group with topics after what was seen of it in "All" (`edge`), oldest first, each with what was seen or
/// read of its topic. `last`: the last one looked at. `isAll`: there are no more. Nil when there may be others that are not
/// stored, and with `onlyAll` also when there are too many to look at.
private func tghubGroupMessages(transaction: Transaction, peerId: PeerId, marks: TGHubReadMarks, edge: Int32, known: Int32, onlyAll: Bool = false) -> (messages: [(id: Int32, isIncoming: Bool, seen: Int32)], last: Int32, isAll: Bool)? {
    guard let topId = transaction.getTopPeerMessageId(peerId: peerId, namespace: Namespaces.Message.Cloud)?.id else {
        return tghubIsSeenWithoutMessages(mark: edge, known: known) ? (messages: [], last: edge, isAll: true) : nil
    }
    // A channel the account is not a member of "knows" all there may be.
    guard let range = tghubCountedThreadRange(mark: edge, top: topId, known: known < Int32.max - 1 ? known : 0) else {
        return (messages: [], last: edge, isAll: true)
    }
    if !transaction.getHoles(peerId: peerId, threadId: nil, namespace: Namespaces.Message.Cloud, space: .everywhere, in: range).isEmpty {
        return nil
    }
    let limit = 300
    let ids = transaction.messageIdsInRange(peerId: peerId, namespace: Namespaces.Message.Cloud, range: range, limit: limit)
    let isAll = ids.count < limit
    if onlyAll && !isAll {
        return nil
    }
    var seen: [Int64: Int32] = [:]
    var messages: [(id: Int32, isIncoming: Bool, seen: Int32)] = []
    for id in ids {
        guard let message = transaction.tghubMessageOutline(id) else {
            continue
        }
        // A message of no topic is one of "General"; with a bot it has only what was seen in "All" (`edge`).
        guard let threadId = message.threadId ?? (peerId.namespace == Namespaces.Peer.CloudChannel ? 1 : nil) else {
            messages.append((id: id.id, isIncoming: message.isIncoming, seen: 0))
            continue
        }
        let threadSeen: Int32
        if let value = seen[threadId] {
            threadSeen = value
        } else {
            let key = TGHubReadMarkKey(peerId: peerId, threadId: threadId)
            threadSeen = max(marks.marks[key] ?? 0, tghubReadEdge(transaction: transaction, key: key) ?? 0)
            seen[threadId] = threadSeen
        }
        messages.append((id: id.id, isIncoming: message.isIncoming, seen: threadSeen))
    }
    return (messages: messages, last: isAll ? range.upperBound : (ids.last?.id ?? edge), isAll: isAll)
}

/// The unread messages of a group with topics that is shown as one chat: those after what was seen of it in "All" and after
/// what was seen or read of their topics. Nil when that cannot be told (`tghubVisibleUnreadCount`).
private func tghubGroupVisibleUnreadCount(transaction: Transaction, peerId: PeerId, marks: TGHubReadMarks, readId: Int32, known: Int32) -> Int32? {
    let edge = max(0, readId, marks.mark(peerId: peerId, threadId: nil) ?? 0)
    guard let found = tghubGroupMessages(transaction: transaction, peerId: peerId, marks: marks, edge: edge, known: known, onlyAll: true) else {
        return nil
    }
    return tghubUnseenCount(found.messages)
}

/// Telegram's read position in a chat that is not secret, and the newest message it has told of.
private func tghubCloudReadState(_ state: CombinedPeerReadState?) -> (readId: Int32, known: Int32) {
    for (namespace, value) in state?.states ?? [] {
        if namespace == Namespaces.Message.Cloud, case let .idBased(maxIncomingReadId, _, maxKnownId, _, _) = value {
            return (readId: maxIncomingReadId, known: maxKnownId)
        }
    }
    return (readId: 0, known: 0)
}

/// `tghubHasVisibleUnread` for "All" of a chat that is read by topic, or of a bot with topics.
private func tghubGroupHasVisibleUnread(transaction: Transaction, peerId: PeerId, marks: TGHubReadMarks, before copy: TGHubUnseenCopy) -> Bool {
    guard let state = transaction.getCombinedPeerReadState(peerId), state.count > 0 else {
        return false
    }
    let cloud = tghubCloudReadState(state)
    let edge = max(0, cloud.readId, marks.mark(peerId: peerId, threadId: nil) ?? 0)
    if edge >= copy.position - 1 {
        return false
    }
    guard let found = tghubGroupMessages(transaction: transaction, peerId: peerId, marks: marks, edge: edge, known: cloud.known) else {
        return true
    }
    if !found.isAll && found.last < copy.position {
        return true
    }
    return found.messages.contains(where: { $0.isIncoming && $0.id > $0.seen && $0.id < copy.position })
}

/// Up to where "All" of a chat that is read by topic was seen, there or in its topics, here or on another device: Sync passes
/// on only the marks of topics. Nil without a mark.
private func tghubGroupMark(transaction: Transaction, peerId: PeerId, marks: TGHubReadMarks) -> Int32? {
    let mark = marks.mark(peerId: peerId, threadId: nil)
    guard let peer = transaction.getPeer(peerId), tghubReadsByTopic(transaction: transaction, peer: peer), marks.keys.contains(where: { $0.peerId == peerId && $0.threadId != nil }) else {
        return mark
    }
    let cloud = tghubCloudReadState(transaction.getCombinedPeerReadState(peerId))
    let edge = max(0, cloud.readId, mark ?? 0)
    guard let found = tghubGroupMessages(transaction: transaction, peerId: peerId, marks: marks, edge: edge, known: cloud.known) else {
        return mark
    }
    let seen = tghubSeenId(found.messages, edge: edge, last: found.last)
    return seen > edge ? seen : mark
}

/// What the mark hides in a chat now, by its messages: of one that is read by topic, in "All". Nil when it hides nothing.
private func tghubHiddenReadCount(transaction: Transaction, peer: Peer, mark: Int32) -> TGHubHiddenReadCount? {
    let peerId = peer.id
    if peerId.namespace == Namespaces.Peer.SecretChat {
        guard let combinedState = transaction.getCombinedPeerReadState(peerId), let secret = tghubSecretChatReadState(combinedState) else {
            return nil
        }
        var hiddenCount: Int32 = 0
        guard let state = tghubApplyHiddenRead(combinedState, mark: mark, hiddenCount: { count in
            hiddenCount = count - tghubSecretChatVisibleUnreadCount(transaction: transaction, peerId: peerId, mark: mark, count: count)
            return hiddenCount
        }) else {
            return nil
        }
        return TGHubHiddenReadCount(maxIncomingReadId: secret.maxIncomingReadIndex.timestamp, serverCount: secret.count, hiddenCount: hiddenCount, state: state)
    }
    guard let combinedState = transaction.getCombinedPeerReadState(peerId) else {
        return nil
    }
    var serverCount: Int32 = 0
    var maxIncomingReadId: Int32 = 0
    var maxKnownId: Int32 = 0
    var hiddenCount: Int32 = 0
    for (namespace, value) in combinedState.states {
        if namespace == Namespaces.Message.Cloud, case let .idBased(maxIncomingReadIdValue, _, maxKnownIdValue, _, _) = value {
            maxIncomingReadId = maxIncomingReadIdValue
            maxKnownId = maxKnownIdValue
        }
    }
    guard let state = tghubApplyHiddenRead(combinedState, mark: mark, hiddenCount: { count in
        serverCount = count
        hiddenCount = count - tghubVisibleUnreadCount(transaction: transaction, peerId: peerId, mark: mark, known: maxKnownId, serverCount: count)
        return hiddenCount
    }) else {
        return nil
    }
    return TGHubHiddenReadCount(maxIncomingReadId: maxIncomingReadId, serverCount: serverCount, hiddenCount: hiddenCount, state: state)
}

/// The part of a topic or chat after the mark that has to be stored without a gap for its messages to be counted: up to the newest
/// stored one (`top`) and to the newest one Telegram has told of (`known`), whose record may come before the message, or
/// without it. Nil when nothing is after the mark.
func tghubCountedThreadRange(mark: Int32, top: Int32, known: Int32) -> ClosedRange<Int32>? {
    let last = max(top, known)
    return last > mark ? (mark + 1) ... last : nil
}

/// Whether nothing is unread in a chat or topic of which no message is stored (any more): it is seen up to the newest one
/// Telegram has told of (`known`, 0: it has not).
func tghubIsSeenWithoutMessages(mark: Int32, known: Int32) -> Bool {
    return known > 0 && mark >= known
}

/// Up to where "Read" reads a topic: to its newest stored message (`top`), or to the newest one Telegram has told of (`known`),
/// which may not be stored (any more). Nil when neither is known.
func tghubTopicReadId(top: Int32?, known: Int32) -> Int32? {
    let id = max(top ?? 0, known)
    return id > 0 ? id : nil
}

/// `tghubTopicReadId` as the index of a message of the topic.
func tghubTopicReadIndex(transaction: Transaction, peerId: PeerId, threadId: Int64, data: MessageHistoryThreadData) -> MessageIndex? {
    let top = transaction.getMessageHistoryThreadTopMessage(peerId: peerId, threadId: threadId, namespaces: Set([Namespaces.Message.Cloud]))
    guard let id = tghubTopicReadId(top: top?.id.id, known: data.maxKnownMessageId) else {
        return nil
    }
    return MessageIndex(id: MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: id), timestamp: top?.timestamp ?? 0)
}

/// A topic's or thread's incoming messages after the mark, counted from the stored thread. Nil when that cannot be told
/// (the newest message is unknown, a hole lies after the mark, the thread is too long to count): then nothing is hidden.
/// `known`: the newest message of a topic that Telegram has told of.
private func tghubThreadVisibleUnreadCount(transaction: Transaction, peerId: PeerId, threadId: Int64, mark: Int32, known: Int32) -> Int32? {
    guard let top = transaction.getMessageHistoryThreadTopMessage(peerId: peerId, threadId: threadId, namespaces: Set([Namespaces.Message.Cloud])) else {
        return tghubIsSeenWithoutMessages(mark: mark, known: known) ? 0 : nil
    }
    guard let range = tghubCountedThreadRange(mark: mark, top: top.id.id, known: known) else {
        return 0
    }
    if !transaction.getHoles(peerId: peerId, threadId: threadId, namespace: Namespaces.Message.Cloud, space: .everywhere, in: range).isEmpty {
        return nil
    }
    if top.id.id <= mark {
        // The newer ones have been deleted.
        return 0
    }
    let limit = 300
    let messages = tghubThreadMessages(transaction: transaction, peerId: peerId, threadId: threadId, limit: limit)
    var count: Int32 = 0
    var reachedMark = false
    for message in messages {
        if message.id.id > mark {
            if !message.flags.intersection(.IsIncomingMask).isEmpty {
                count += 1
            }
        } else {
            reachedMark = true
        }
    }
    if !reachedMark && messages.count >= limit {
        return nil
    }
    return count
}

/// A topic's stored incoming messages after `edge`: at least so many are unread there. None when its newest message is not
/// known: nothing says then that there is a newer one.
private func tghubThreadStoredUnreadCount(transaction: Transaction, peerId: PeerId, threadId: Int64, after edge: Int32) -> Int32 {
    guard let top = transaction.getMessageHistoryThreadTopMessage(peerId: peerId, threadId: threadId, namespaces: Set([Namespaces.Message.Cloud])), top.id.id > edge else {
        return 0
    }
    var count: Int32 = 0
    for message in tghubThreadMessages(transaction: transaction, peerId: peerId, threadId: threadId, limit: 300) {
        if message.id.id > edge && !message.flags.intersection(.IsIncomingMask).isEmpty {
            count += 1
        }
    }
    return count
}

/// Whether `tghubThreadStoredUnreadCount` finds any, for many topics at once: it reads no more than it needs, which mostly is
/// the newest message.
func tghubThreadHasStoredUnread(transaction: Transaction, peerId: PeerId, threadId: Int64, after edge: Int32) -> Bool {
    guard let top = transaction.getMessageHistoryThreadTopMessage(peerId: peerId, threadId: threadId, namespaces: Set([Namespaces.Message.Cloud])), top.id.id > edge else {
        return false
    }
    let end = MessageIndex.lowerBound(peerId: peerId, namespace: Namespaces.Message.Cloud)
    var from = MessageIndex.upperBound(peerId: peerId, namespace: Namespaces.Message.Cloud)
    var includeFrom = true
    var limit = 1
    var count = 0
    while count < 300 {
        let messages = transaction.getMessagesWithThreadId(peerId: peerId, namespace: Namespaces.Message.Cloud, threadId: threadId, from: from, includeFrom: includeFrom, to: end, limit: limit)
        if let result = tghubHasUnread(messages.map { (id: $0.id.id, isIncoming: !$0.flags.intersection(.IsIncomingMask).isEmpty) }, after: edge) {
            return result
        }
        guard let last = messages.last else {
            return false
        }
        count += messages.count
        from = last.index
        includeFrom = false
        limit = 20
    }
    return false
}

/// Whether one of these messages (newest first) is incoming and after `edge`. Nil when older ones may be.
func tghubHasUnread(_ messages: [(id: Int32, isIncoming: Bool)], after edge: Int32) -> Bool? {
    for message in messages {
        if message.id <= edge {
            return false
        }
        if message.isIncoming {
            return true
        }
    }
    return nil
}

/// How many messages after the mark a topic's stored count lacks. Telegram counts a new message of a topic here only where the
/// topic or its group has been read (`StateReplay+Messages`): in one never read the count stands still, as long as reads are
/// held back, and would hide what came since, also when it is read or its count comes from the server later. `unread`: the
/// messages that are certainly unread.
func tghubUncountedUnread(unread: Int32, count: Int32) -> Int32 {
    return max(0, unread - max(0, count))
}

/// How many unseen copies show besides Telegram's count of a topic. If that count cannot be checked (`isChecked`: the messages
/// after the mark are known), most likely it still holds them, but not the messages that are there (`unread`).
func tghubCopiesBesidesCount(_ copyCount: Int32, isChecked: Bool, unread: Int32, count: Int32) -> Int32 {
    if isChecked {
        return copyCount
    }
    return min(copyCount, max(0, copyCount + unread - max(0, count)))
}

/// Up to where nothing in a topic is unread, nil when nothing in it is. A read of its group is one of the topic, but does not
/// lower the topic's own count: only the messages missing in it go by that.
func tghubTopicReadEdge(count: Int32, readId: Int32, mark: Int32?, groupReadId: Int32) -> Int32? {
    if count > 0 {
        return max(readId, mark ?? 0)
    }
    guard let mark, mark > 0 else {
        return nil
    }
    return max(readId, mark, groupReadId)
}

/// What the switch of the unread mark does (nil: the other of the two). What is unread by our own count it reads: Telegram has it
/// as read, and would mark it as unread, on the server too.
func tghubUnreadMarkValue(_ setToValue: Bool?, hasUncountedUnread: Bool) -> Bool? {
    return setToValue ?? (hasUncountedUnread ? false : nil)
}

/// What is unread in a topic by our own count.
private struct TGHubTopicUnread {
    /// The messages after the mark, nil when that cannot be told.
    let visible: Int32?
    /// The messages that are certainly unread. None without a mark: then Telegram's count stands.
    let unread: Int32
    /// Those of them that Telegram's count lacks.
    let uncounted: Int32
    /// Up to where these are read.
    let edge: Int32
}

/// `heldMark`: the topic's mark while its reads are held back, 0 without one.
private func tghubTopicUnread(transaction: Transaction, peerId: PeerId, threadId: Int64, data: MessageHistoryThreadData?, heldMark: Int32) -> TGHubTopicUnread {
    let mark = max(heldMark, data?.maxIncomingReadId ?? 0)
    let visible = tghubThreadVisibleUnreadCount(transaction: transaction, peerId: peerId, threadId: threadId, mark: mark, known: data?.maxKnownMessageId ?? 0)
    guard let data, heldMark > 0 else {
        return TGHubTopicUnread(visible: visible, unread: 0, uncounted: 0, edge: mark)
    }
    let edge = max(mark, tghubReadEdge(transaction: transaction, key: TGHubReadMarkKey(peerId: peerId, threadId: nil)) ?? 0)
    let unread: Int32
    if let visible, edge == mark {
        unread = visible
    } else {
        unread = tghubThreadStoredUnreadCount(transaction: transaction, peerId: peerId, threadId: threadId, after: edge)
    }
    return TGHubTopicUnread(visible: visible, unread: unread, uncounted: tghubUncountedUnread(unread: unread, count: data.incomingUnreadCount), edge: edge)
}

/// Whether a topic has unread messages that Telegram's count of it lacks, so that only our own count shows it as unread.
/// Reading it by hand reads it for Telegram as well.
func tghubHasUncountedUnread(transaction: Transaction, peerId: PeerId, threadId: Int64) -> Bool {
    guard let marks = tghubCurrentHeldReadMarks(transaction: transaction), let mark = tghubMarksWithTopics(transaction: transaction, marks: marks, peerId: peerId).mark(peerId: peerId, threadId: threadId), mark > 0 else {
        return false
    }
    guard let data = transaction.getMessageHistoryThreadInfo(peerId: peerId, threadId: threadId)?.data.get(MessageHistoryThreadData.self) else {
        return false
    }
    return tghubTopicUnread(transaction: transaction, peerId: peerId, threadId: threadId, data: data, heldMark: mark).uncounted > 0
}

/// A thread's stored messages, newest first.
private func tghubThreadMessages(transaction: Transaction, peerId: PeerId, threadId: Int64, limit: Int) -> [Message] {
    return transaction.getMessagesWithThreadId(peerId: peerId, namespace: Namespaces.Message.Cloud, threadId: threadId, from: MessageIndex.upperBound(peerId: peerId, namespace: Namespaces.Message.Cloud), includeFrom: true, to: MessageIndex.lowerBound(peerId: peerId, namespace: Namespaces.Message.Cloud), limit: limit)
}

/// What the mark hides in a forum topic now. Nil when it hides nothing. Telegram does not lower a topic's count when unread
/// messages of it are deleted, only when it is read: so a mark at the read position itself may hide something as well.
private func tghubHiddenThreadReadCount(transaction: Transaction, peerId: PeerId, threadId: Int64, mark: Int32) -> TGHubHiddenReadCount? {
    guard let data = transaction.getMessageHistoryThreadInfo(peerId: peerId, threadId: threadId)?.data.get(MessageHistoryThreadData.self) else {
        return nil
    }
    let combinedState = CombinedPeerReadState(states: [(Namespaces.Message.Cloud, .idBased(maxIncomingReadId: data.maxIncomingReadId, maxOutgoingReadId: data.maxOutgoingReadId, maxKnownId: data.maxKnownMessageId, count: data.incomingUnreadCount, markedUnread: data.isMarkedUnread))])
    var serverCount: Int32 = 0
    var hiddenCount: Int32 = 0
    guard let state = tghubApplyHiddenRead(combinedState, mark: mark, allowsReadPosition: true, hiddenCount: { count in
        serverCount = count
        let visibleCount = tghubThreadVisibleUnreadCount(transaction: transaction, peerId: peerId, threadId: threadId, mark: mark, known: data.maxKnownMessageId) ?? count
        hiddenCount = count - min(count, visibleCount)
        return hiddenCount
    }) else {
        return nil
    }
    return TGHubHiddenReadCount(maxIncomingReadId: data.maxIncomingReadId, serverCount: serverCount, hiddenCount: hiddenCount, state: state)
}

/// The newest stored message of a topic up to `edge`, however many came after it. The message `edge` itself may be of another
/// topic, or not stored.
func tghubLastThreadMessage(transaction: Transaction, peerId: PeerId, threadId: Int64, upTo edge: Int32) -> Message? {
    guard edge >= 1, let lastId = transaction.messageIdsInRange(peerId: peerId, namespace: Namespaces.Message.Cloud, range: 1 ... edge, limit: 1, fromUpperBound: true).first, let last = transaction.getMessage(lastId)?.index else {
        return nil
    }
    return transaction.getMessagesWithThreadId(peerId: peerId, namespace: Namespaces.Message.Cloud, threadId: threadId, from: last, includeFrom: true, to: MessageIndex.lowerBound(peerId: peerId, namespace: Namespaces.Message.Cloud), limit: 1).first
}

/// The newest stored message of a chat, or of one of its topics, up to `edge`.
func tghubLastStoredMessage(transaction: Transaction, peerId: PeerId, threadId: Int64?, upTo edge: Int32) -> Message? {
    if let threadId {
        return tghubLastThreadMessage(transaction: transaction, peerId: peerId, threadId: threadId, upTo: edge)
    }
    guard edge >= 1 else {
        return nil
    }
    return transaction.messageIdsInRange(peerId: peerId, namespace: Namespaces.Message.Cloud, range: 1 ... edge, limit: 1, fromUpperBound: true).first.flatMap { transaction.getMessage($0) }
}

/// After which message a topic opens whose count hides nothing: after what was seen, if it has unread messages that Telegram's
/// count lacks (`uncountedEdge`), or more was seen than was read for Telegram, which would open it there or at its first
/// message. Nil when Telegram's place is right.
func tghubSeenTopicEdge(uncounted: Int32, uncountedEdge: Int32, count: Int32, readId: Int32, mark: Int32) -> Int32? {
    if uncounted > 0 {
        return uncountedEdge
    }
    return count > 0 && mark > max(1, readId) ? mark : nil
}

/// Where such a topic opens.
private func tghubSeenTopicAnchor(transaction: Transaction, peerId: PeerId, threadId: Int64, mark: Int32) -> TGHubHiddenReadHistoryAnchor? {
    guard let data = transaction.getMessageHistoryThreadInfo(peerId: peerId, threadId: threadId)?.data.get(MessageHistoryThreadData.self) else {
        return nil
    }
    let unread = tghubTopicUnread(transaction: transaction, peerId: peerId, threadId: threadId, data: data, heldMark: mark)
    guard let edge = tghubSeenTopicEdge(uncounted: unread.uncounted, uncountedEdge: unread.edge, count: data.incomingUnreadCount, readId: data.maxIncomingReadId, mark: mark) else {
        return nil
    }
    let message: Message
    if let last = tghubLastThreadMessage(transaction: transaction, peerId: peerId, threadId: threadId, upTo: edge) {
        message = last
    } else if unread.uncounted == 0 && data.maxIncomingReadId > 1 {
        // Nothing up to the mark is stored: Telegram's own place is before what is missing.
        return nil
    } else if let oldest = tghubThreadMessages(transaction: transaction, peerId: peerId, threadId: threadId, limit: 300).last {
        message = oldest
    } else {
        return nil
    }
    let state = CombinedPeerReadState(states: [(Namespaces.Message.Cloud, .idBased(maxIncomingReadId: edge, maxOutgoingReadId: data.maxOutgoingReadId, maxKnownId: max(data.maxKnownMessageId, edge), count: max(0, data.incomingUnreadCount) + unread.uncounted, markedUnread: false))])
    return TGHubHiddenReadHistoryAnchor(index: .message(message.index), readStates: .peer([peerId: state]))
}

/// Whether the chat or topic shows an unread message that lies before this unseen copy. In doubt (a gap in the stored
/// history, too many messages) it does: then the history opens as without the copy. `mark`: what is hidden.
private func tghubHasVisibleUnread(transaction: Transaction, key: TGHubReadMarkKey, mark: Int32?, before copy: TGHubUnseenCopy) -> Bool {
    let peerId = key.peerId
    let limit = 300
    if let threadId = key.threadId {
        guard let data = transaction.getMessageHistoryThreadInfo(peerId: peerId, threadId: threadId)?.data.get(MessageHistoryThreadData.self) else {
            return false
        }
        let groupReadId = tghubReadEdge(transaction: transaction, key: TGHubReadMarkKey(peerId: peerId, threadId: nil)) ?? 0
        guard let edge = tghubTopicReadEdge(count: data.incomingUnreadCount, readId: data.maxIncomingReadId, mark: mark, groupReadId: groupReadId), edge < copy.id - 1 else {
            return false
        }
        // Where Telegram counts nothing there is no doubt: only the messages that are there count.
        if data.incomingUnreadCount > 0 && !transaction.getHoles(peerId: peerId, threadId: threadId, namespace: Namespaces.Message.Cloud, space: .everywhere, in: (edge + 1) ... (copy.id - 1)).isEmpty {
            return true
        }
        let messages = tghubThreadMessages(transaction: transaction, peerId: peerId, threadId: threadId, limit: limit)
        if messages.contains(where: { $0.id.id > edge && $0.id.id < copy.id && !$0.flags.intersection(.IsIncomingMask).isEmpty }) {
            return true
        }
        return data.incomingUnreadCount > 0 && messages.count >= limit && !messages.contains(where: { $0.id.id <= edge })
    }
    guard let combinedState = transaction.getCombinedPeerReadState(peerId), combinedState.count > 0 else {
        return false
    }
    if let secret = tghubSecretChatReadState(combinedState) {
        let edge = max(secret.maxIncomingReadIndex.timestamp, mark ?? 0)
        guard let topId = transaction.getTopPeerMessageId(peerId: peerId, namespace: Namespaces.Message.SecretIncoming)?.id else {
            return false
        }
        for id in transaction.messageIdsInRange(peerId: peerId, namespace: Namespaces.Message.SecretIncoming, range: 1 ... max(1, topId), limit: limit, fromUpperBound: true) {
            if let message = transaction.getMessage(id), message.timestamp > edge && message.index < copy.index {
                return true
            }
        }
        return false
    }
    guard let edge = combinedState.states.compactMap({ namespace, state -> Int32? in
        if namespace == Namespaces.Message.Cloud, case let .idBased(maxIncomingReadId, _, _, _, _) = state {
            return max(maxIncomingReadId, mark ?? 0)
        }
        return nil
    }).first, edge + 1 <= copy.id - 1 else {
        return false
    }
    let range: ClosedRange<Int32> = (edge + 1) ... (copy.id - 1)
    if !transaction.getHoles(peerId: peerId, threadId: nil, namespace: Namespaces.Message.Cloud, space: .everywhere, in: range).isEmpty {
        return true
    }
    let ids = transaction.messageIdsInRange(peerId: peerId, namespace: Namespaces.Message.Cloud, range: range, limit: limit)
    return ids.count >= limit || ids.contains(where: { id in
        guard let message = transaction.getMessage(id) else {
            return false
        }
        return !message.flags.intersection(.IsIncomingMask).isEmpty
    })
}

/// How many unseen mentions or reactions a counter key holds, and how many of its known members `isHidden` takes out.
/// Members it does not know of (a hole, too many) count as visible.
private func tghubCounterHiddenCount(transaction: Transaction, peerId: PeerId, threadId: Int64?, kind: MessageCounterKind, isHidden: (MessageId.Id) -> Bool) -> (count: Int32, hidden: Int32) {
    let key = MessageCounterKey(peerId: peerId, threadId: threadId, kind: kind)
    guard let stats = transaction.getMessageCounterStats(key), stats.count > 0, stats.knownMembers > 0 else {
        return (0, 0)
    }
    var hidden: Int32 = 0
    for id in transaction.getMessageCounterMembers(key, from: 0, limit: 200) {
        if isHidden(id) {
            hidden += 1
        }
    }
    return (stats.count, min(hidden, stats.count))
}

/// Whether the chat's unread count is a count of its topics (a forum shown as a topic list), as the chat list takes it.
private func tghubIsThreadBasedPeer(transaction: Transaction, seedConfiguration: SeedConfiguration, peer: Peer) -> Bool {
    let associatedPeer = peer.associatedPeerId.flatMap({ transaction.getPeer($0) })
    if !seedConfiguration.peerSummaryIsThreadBased(peer, associatedPeer).value {
        return false
    }
    if let cachedData = transaction.getPeerCachedData(peerId: peer.id), seedConfiguration.decodeDisplayPeerAsRegularChat(cachedData) {
        return false
    }
    return true
}

/// Whether all unread topics of a group that counts messages (its topics are tabs, or it is shown as one chat) have been seen:
/// then nothing of its `count` shows. `topics`: what is hidden of each unread one, also of one that is unread although
/// Telegram counts nothing in it. The list of topics may not have been loaded to its end (`isComplete`), and one that is not
/// known may be unread: then the seen ones have to make up the count.
func tghubAreTopicsSeen(_ topics: [TGHubHiddenReadPeer?], isComplete: Bool, count: Int32) -> Bool {
    var hiddenCount: Int64 = 0
    for topic in topics {
        guard let topic, topic.serverCount > 0, topic.hiddenCount >= topic.serverCount, topic.uncountedCount == 0 else {
            return false
        }
        hiddenCount += Int64(topic.hiddenCount)
    }
    return hiddenCount > 0 && (isComplete || hiddenCount >= Int64(count))
}

/// Whether one of the newest unread messages of a group is in a topic the list does not have: a new topic may come only after
/// its first message.
private func tghubHasUnknownTopic(transaction: Transaction, peerId: PeerId, after readId: Int32, topics: Set<Int64>) -> Bool {
    guard readId >= 0 && readId < Int32.max - 1 else {
        return true
    }
    for id in transaction.messageIdsInRange(peerId: peerId, namespace: Namespaces.Message.Cloud, range: (readId + 1) ... (Int32.max - 1), limit: 100, fromUpperBound: true) {
        guard let message = transaction.tghubMessageOutline(id), message.isIncoming else {
            continue
        }
        if !topics.contains(message.threadId ?? 1) {
            return true
        }
    }
    return false
}

/// Whether a mention or reaction among those of all topics is hidden: by the mark of its topic, or by that of "All".
private func tghubIsHiddenByTopic(transaction: Transaction, peer: Peer, marks: TGHubReadMarks) -> (MessageId.Id) -> Bool {
    let seen = marks.mark(peerId: peer.id, threadId: nil) ?? 0
    return { id in
        if id <= seen {
            return true
        }
        guard let message = transaction.getMessage(MessageId(peerId: peer.id, namespace: Namespaces.Message.Cloud, id: id)), let threadId = message.threadId, let mark = marks.mark(peerId: peer.id, threadId: threadId) else {
            return false
        }
        return id <= mark
    }
}

/// `marks`: those of the chats whose reads are held back. `copies`: the unseen copies that count.
private func tghubComputeHiddenRead(transaction: Transaction, marks: TGHubReadMarks, copies: [TGHubReadMarkKey: [TGHubUnseenCopy]], seedConfiguration: SeedConfiguration) -> TGHubHiddenReadState {
    var marks = marks
    for peerId in marks.chatPeerIds {
        marks = tghubMarksWithTopics(transaction: transaction, marks: marks, peerId: peerId)
    }
    var peers: [PeerId: TGHubHiddenReadPeer] = [:]
    var threads: [TGHubReadMarkKey: TGHubHiddenReadPeer] = [:]
    var commentMarks: [MessageId: Int32] = [:]
    let globalSettings = transaction.getGlobalNotificationSettings()
    let summaryTags = seedConfiguration.peerSummaryCounterTags

    // The chats. Those with topics are below: a forum's own mark is that of "All".
    var chatPeerIds = marks.chatPeerIds
    for key in copies.keys {
        if key.threadId == nil && marks.marks[key] == nil {
            chatPeerIds.append(key.peerId)
        }
    }
    for peerId in chatPeerIds {
        guard let peer = transaction.getPeer(peerId) else {
            continue
        }
        if tghubReadsByTopic(transaction: transaction, peer: peer) || tghubIsBotWithTopics(peer) {
            continue
        }
        // Without a mark nothing is hidden: no message has the id 0 or less.
        let mark = marks.mark(peerId: peerId, threadId: nil) ?? 0
        let copyCount = Int32(clamping: copies[TGHubReadMarkKey(peerId: peerId, threadId: nil)]?.count ?? 0)
        let count = tghubHiddenReadCount(transaction: transaction, peer: peer, mark: mark)
        let mentions = tghubCounterHiddenCount(transaction: transaction, peerId: peerId, threadId: nil, kind: .mention, isHidden: { $0 <= mark })
        let reactions = tghubCounterHiddenCount(transaction: transaction, peerId: peerId, threadId: nil, kind: .reaction, isHidden: { $0 <= mark })
        if count == nil && mentions.hidden == 0 && reactions.hidden == 0 && copyCount == 0 {
            continue
        }
        let state = transaction.getCombinedPeerReadState(peerId)
        let stateCount = state?.count ?? 0
        let isMarkedUnread = state?.markedUnread ?? false
        let visibleCount = max(0, stateCount - (count?.hiddenCount ?? 0))
        let delta = tghubTotalsDelta(count: stateCount, isMarkedUnread: isMarkedUnread, shown: visibleCount + copyCount)
        // A secret chat has the settings of its user, and is counted with them.
        let settingsPeerId = peer.notificationSettingsPeerId ?? peerId
        peers[peerId] = TGHubHiddenReadPeer(
            mark: mark,
            maxIncomingReadId: count?.maxIncomingReadId ?? 0,
            serverCount: count?.serverCount ?? 0,
            hiddenCount: count?.hiddenCount ?? 0,
            groupId: transaction.getPeerChatListIndex(peerId)?.0,
            summaryTags: summaryTags(peer, transaction.isPeerContact(peerId: settingsPeerId)),
            isRemovedFromTotalUnreadCount: resolvedIsRemovedFromTotalUnreadCount(globalSettings: globalSettings, peer: peer, peerSettings: transaction.getPeerNotificationSettings(id: settingsPeerId)),
            mentionCount: mentions.count,
            hiddenMentionCount: mentions.hidden,
            reactionCount: reactions.count,
            hiddenReactionCount: reactions.hidden,
            copyCount: copyCount,
            isUnreadOnlyByCopies: copyCount > 0 && visibleCount == 0 && !isMarkedUnread,
            messageDelta: delta.messages,
            chatDelta: delta.chats
        )
    }

    // The forum topics and the comment threads.
    var forumPeerIds: [PeerId] = marks.chatPeerIds.filter { peerId -> Bool in
        return transaction.getPeer(peerId).flatMap({ tghubReadsByTopic(transaction: transaction, peer: $0) }) ?? false
    }
    for key in marks.keys + copies.keys.filter({ marks.marks[$0] == nil }) {
        guard let threadId = key.threadId, let peer = transaction.getPeer(key.peerId) else {
            continue
        }
        if peer.isForumOrMonoForum {
            if !forumPeerIds.contains(key.peerId) {
                forumPeerIds.append(key.peerId)
            }
            let data = transaction.getMessageHistoryThreadInfo(peerId: key.peerId, threadId: threadId)?.data.get(MessageHistoryThreadData.self)
            // At least the read position: Telegram's count may still hold the messages these copies are of.
            let mark = max(marks.marks[key] ?? 0, data?.maxIncomingReadId ?? 0)
            // Mentions and reactions are hidden by a mark alone.
            let heldMark = marks.marks[key] ?? 0
            let topicCount = data?.incomingUnreadCount ?? 0
            let unread = tghubTopicUnread(transaction: transaction, peerId: key.peerId, threadId: threadId, data: data, heldMark: heldMark)
            let copyCount = tghubCopiesBesidesCount(Int32(clamping: copies[key]?.count ?? 0), isChecked: unread.visible != nil, unread: unread.unread, count: topicCount)
            // They are shown the same way: besides what Telegram counts.
            let addedCount = copyCount + unread.uncounted
            let count = tghubHiddenThreadReadCount(transaction: transaction, peerId: key.peerId, threadId: threadId, mark: mark)
            let mentions = tghubCounterHiddenCount(transaction: transaction, peerId: key.peerId, threadId: threadId, kind: .mention, isHidden: { $0 <= heldMark })
            let reactions = tghubCounterHiddenCount(transaction: transaction, peerId: key.peerId, threadId: threadId, kind: .reaction, isHidden: { $0 <= heldMark })
            if count == nil && mentions.hidden == 0 && reactions.hidden == 0 && addedCount == 0 {
                continue
            }
            let isMarkedUnread = data?.isMarkedUnread ?? false
            let visibleCount = max(0, topicCount - (count?.hiddenCount ?? 0))
            let delta = tghubTotalsDelta(count: topicCount, isMarkedUnread: isMarkedUnread, shown: visibleCount + addedCount)
            threads[key] = TGHubHiddenReadPeer(
                mark: mark,
                maxIncomingReadId: count?.maxIncomingReadId ?? 0,
                serverCount: count?.serverCount ?? 0,
                hiddenCount: count?.hiddenCount ?? 0,
                groupId: nil,
                summaryTags: PeerSummaryCounterTags(rawValue: 0),
                isRemovedFromTotalUnreadCount: false,
                visibleUnreadCount: unread.visible,
                mentionCount: mentions.count,
                hiddenMentionCount: mentions.hidden,
                reactionCount: reactions.count,
                hiddenReactionCount: reactions.hidden,
                copyCount: copyCount,
                uncountedCount: unread.uncounted,
                isUnreadOnlyByCopies: copyCount > 0 && unread.uncounted == 0 && visibleCount == 0 && !isMarkedUnread,
                messageDelta: delta.messages,
                chatDelta: delta.chats
            )
        } else if let mark = marks.marks[key] {
            // A reply thread: a channel post's comments or a group's thread.
            threads[key] = TGHubHiddenReadPeer(
                mark: mark,
                maxIncomingReadId: 0,
                serverCount: 0,
                hiddenCount: 0,
                groupId: nil,
                summaryTags: PeerSummaryCounterTags(rawValue: 0),
                isRemovedFromTotalUnreadCount: false,
                visibleUnreadCount: tghubThreadVisibleUnreadCount(transaction: transaction, peerId: key.peerId, threadId: threadId, mark: mark, known: 0)
            )
            // The channel post the thread belongs to, found by its root in the discussion group.
            if let root = transaction.getMessage(MessageId(peerId: key.peerId, namespace: Namespaces.Message.Cloud, id: Int32(clamping: threadId))) {
                for attribute in root.attributes {
                    if let attribute = attribute as? SourceReferenceMessageAttribute {
                        commentMarks[attribute.messageId] = mark
                        break
                    }
                }
            }
        }
    }

    // A forum shown as a topic list counts as one unread chat when one of the newest topics, which the chat list looks
    // at, is unread and not muted: it reads as read when every such topic does.
    for peerId in forumPeerIds {
        guard let peer = transaction.getPeer(peerId) else {
            continue
        }
        if !tghubIsThreadBasedPeer(transaction: transaction, seedConfiguration: seedConfiguration, peer: peer) {
            // A forum shown as one chat counts its messages: those after what was seen, or, where that cannot be told, all of
            // them until every topic has been seen. (Telegram's counts of the topics do not add up to it, so there is no part
            // of it to take off.)
            var copyCount: Int32 = 0
            for (key, copies) in copies where key.peerId == peerId {
                copyCount += Int32(clamping: copies.count)
            }
            let state = transaction.getCombinedPeerReadState(peerId)
            let stateCount = max(0, state?.count ?? 0)
            let isMarkedUnread = state?.markedUnread ?? false
            var hiddenCount: Int32 = 0
            // At least the group's own read position: the marks are those of its topics.
            let readId = tghubReadEdge(transaction: transaction, key: TGHubReadMarkKey(peerId: peerId, threadId: nil)) ?? 0
            var peerMark = readId
            for key in marks.keys where key.peerId == peerId {
                peerMark = max(peerMark, marks.marks[key] ?? 0)
            }
            if stateCount > 0 && !isMarkedUnread && peerMark > readId && tghubReadsByTopic(transaction: transaction, peer: peer) {
                let limit = 100
                let index = transaction.getMessageHistoryThreadIndex(peerId: peerId, limit: limit)
                var topics: [TGHubHiddenReadPeer?] = []
                for item in index {
                    let key = TGHubReadMarkKey(peerId: peerId, threadId: item.threadId)
                    let topic = threads[key]
                    if item.info.summary.totalUnreadCount > 0 || (topic?.uncountedCount ?? 0) > 0 {
                        topics.append(topic)
                    }
                }
                // 1: there are no more topics.
                let isComplete = index.count < limit && transaction.getPeerThreadCombinedState(peerId: peerId)?.validIndexBoundary?.messageId == 1
                // A new message in a topic that was never read, and that has no mark either, is only in the group's count.
                let hasUnmarkedUnread: () -> Bool = {
                    return index.contains(where: { item in
                        if item.info.summary.totalUnreadCount > 0 || (marks.marks[TGHubReadMarkKey(peerId: peerId, threadId: item.threadId)] ?? 0) > 0 {
                            return false
                        }
                        let edge = max(readId, item.info.data.get(MessageHistoryThreadData.self)?.maxIncomingReadId ?? 0)
                        return tghubThreadHasStoredUnread(transaction: transaction, peerId: peerId, threadId: item.threadId, after: edge)
                    })
                }
                if tghubAreTopicsSeen(topics, isComplete: isComplete, count: stateCount) && !hasUnmarkedUnread() && !tghubHasUnknownTopic(transaction: transaction, peerId: peerId, after: readId, topics: Set(index.map { $0.threadId })) {
                    hiddenCount = stateCount
                } else {
                    if let visible = tghubGroupVisibleUnreadCount(transaction: transaction, peerId: peerId, marks: marks, readId: readId, known: tghubCloudReadState(state).known) {
                        hiddenCount = stateCount - min(stateCount, visible)
                    }
                }
            }
            let isHidden = tghubIsHiddenByTopic(transaction: transaction, peer: peer, marks: marks)
            let mentions = tghubCounterHiddenCount(transaction: transaction, peerId: peerId, threadId: nil, kind: .mention, isHidden: isHidden)
            let reactions = tghubCounterHiddenCount(transaction: transaction, peerId: peerId, threadId: nil, kind: .reaction, isHidden: isHidden)
            if hiddenCount == 0 && mentions.hidden == 0 && reactions.hidden == 0 && copyCount == 0 {
                continue
            }
            let visibleCount = stateCount - hiddenCount
            let delta = tghubTotalsDelta(count: stateCount, isMarkedUnread: isMarkedUnread, shown: visibleCount + copyCount)
            peers[peerId] = TGHubHiddenReadPeer(
                mark: peerMark,
                maxIncomingReadId: readId,
                serverCount: hiddenCount > 0 ? stateCount : 0,
                hiddenCount: hiddenCount,
                groupId: transaction.getPeerChatListIndex(peerId)?.0,
                summaryTags: summaryTags(peer, transaction.isPeerContact(peerId: peerId)),
                isRemovedFromTotalUnreadCount: resolvedIsRemovedFromTotalUnreadCount(globalSettings: globalSettings, peer: peer, peerSettings: transaction.getPeerNotificationSettings(id: peerId)),
                mentionCount: mentions.count,
                hiddenMentionCount: mentions.hidden,
                reactionCount: reactions.count,
                hiddenReactionCount: reactions.hidden,
                copyCount: copyCount,
                isUnreadOnlyByCopies: copyCount > 0 && visibleCount == 0 && !isMarkedUnread,
                messageDelta: delta.messages,
                chatDelta: delta.chats
            )
            continue
        }
        var unreadTopicCount = 0
        var visibleTopicCount = 0
        // The row's count has the muted topics too.
        var hiddenTopicCount: Int32 = 0
        var addedTopicCount: Int32 = 0
        var copyCount: Int32 = 0
        var hasOtherUnread = false
        var hasVisibleTopic = false
        for item in transaction.getMessageHistoryThreadIndex(peerId: peerId, limit: 20) {
            let topic = threads[TGHubReadMarkKey(peerId: peerId, threadId: item.threadId)]
            copyCount += topic?.copyCount ?? 0
            let isUnread = item.info.summary.totalUnreadCount > 0
            let isVisible: Bool
            if isUnread {
                isVisible = !(topic?.isFullyHidden ?? false)
                if !isVisible {
                    hiddenTopicCount += 1
                } else if !(topic?.isUnreadOnlyByCopies ?? false) {
                    hasOtherUnread = true
                }
            } else {
                isVisible = (topic?.addedRowCount ?? 0) > 0
                if isVisible {
                    addedTopicCount += 1
                }
                if (topic?.uncountedCount ?? 0) > 0 {
                    hasOtherUnread = true
                }
            }
            if isVisible {
                hasVisibleTopic = true
            }
            if item.info.summary.mutedUntil == nil {
                if isUnread {
                    unreadTopicCount += 1
                }
                if isVisible {
                    visibleTopicCount += 1
                }
            }
        }
        let isFullyHidden = unreadTopicCount > 0 && visibleTopicCount == 0
        // The forum's own counters hold the mentions and reactions of all its topics.
        let isHidden = tghubIsHiddenByTopic(transaction: transaction, peer: peer, marks: marks)
        let mentions = tghubCounterHiddenCount(transaction: transaction, peerId: peerId, threadId: nil, kind: .mention, isHidden: isHidden)
        let reactions = tghubCounterHiddenCount(transaction: transaction, peerId: peerId, threadId: nil, kind: .reaction, isHidden: isHidden)
        var hiddenMessageCount: Int32 = 0
        let messageState = transaction.getCombinedPeerReadState(peerId)
        let cloud = tghubCloudReadState(messageState)
        if let messageCount = messageState?.count, messageCount > 0, marks.keys.contains(where: { $0.peerId == peerId }), tghubReadsByTopic(transaction: transaction, peer: peer), let visible = tghubGroupVisibleUnreadCount(transaction: transaction, peerId: peerId, marks: marks, readId: cloud.readId, known: cloud.known) {
            // As "All" opens: by the marks of the topics too.
            hiddenMessageCount = messageCount - min(messageCount, visible)
        } else if let mark = marks.mark(peerId: peerId, threadId: nil) {
            hiddenMessageCount = tghubHiddenReadCount(transaction: transaction, peer: peer, mark: mark)?.hiddenCount ?? 0
        }
        if hiddenTopicCount == 0 && addedTopicCount == 0 && hiddenMessageCount == 0 && mentions.hidden == 0 && reactions.hidden == 0 && copyCount == 0 {
            continue
        }
        // Above the read position of a count of topics, which is 1.
        var peerMark: Int32 = 2
        for key in marks.keys where key.peerId == peerId && key.threadId != nil {
            peerMark = max(peerMark, marks.marks[key] ?? 0)
        }
        peers[peerId] = TGHubHiddenReadPeer(
            mark: peerMark,
            maxIncomingReadId: 0,
            serverCount: isFullyHidden ? 1 : 0,
            hiddenCount: isFullyHidden ? 1 : 0,
            groupId: transaction.getPeerChatListIndex(peerId)?.0,
            summaryTags: summaryTags(peer, transaction.isPeerContact(peerId: peerId)),
            isRemovedFromTotalUnreadCount: resolvedIsRemovedFromTotalUnreadCount(globalSettings: globalSettings, peer: peer, peerSettings: transaction.getPeerNotificationSettings(id: peerId)),
            mentionCount: mentions.count,
            hiddenMentionCount: mentions.hidden,
            reactionCount: reactions.count,
            hiddenReactionCount: reactions.hidden,
            hiddenTopicCount: hiddenTopicCount,
            hiddenMessageCount: hiddenMessageCount,
            copyCount: copyCount,
            addedTopicCount: addedTopicCount,
            isRowMuted: hasVisibleTopic ? visibleTopicCount == 0 : nil,
            isUnreadOnlyByCopies: copyCount > 0 && !hasOtherUnread,
            messageDelta: (visibleTopicCount > 0 ? 1 : 0) - (unreadTopicCount > 0 ? 1 : 0),
            chatDelta: (visibleTopicCount > 0 ? 1 : 0) - (unreadTopicCount > 0 ? 1 : 0)
        )
    }
    return TGHubHiddenReadState(peers: peers, threads: threads, commentMarks: commentMarks)
}

/// The marks of the chats whose reads are held back now, which are the ones it hides: with "Don't read messages",
/// as in AyuGram (no switch of its own, owner 2026-12-14), and the chat's exception ("never read", "always read").
/// Nil while no chat's reads are held back.
private func tghubHeldReadMarks(ghost: PreferencesEntry?, exceptions: PreferencesEntry?, marks: PreferencesEntry?) -> TGHubReadMarks? {
    let dontReadMessages = ghost?.get(TGHubGhostModeSettings.self)?.dontReadMessages ?? false
    let exceptions = tghubChatExceptions(exceptions)
    if !dontReadMessages && !exceptions.hasNeverRead {
        return nil
    }
    var result = marks?.get(TGHubReadMarks.self) ?? TGHubReadMarks()
    result.remove(where: { key, _ in
        return !exceptions.holdsReads(peerId: key.peerId, dontReadMessages: dontReadMessages)
    })
    return result
}

/// Whether automatic reads of the chat are held back now.
func tghubHoldsReads(transaction: Transaction, peerId: PeerId) -> Bool {
    return tghubHoldsReads(transaction: transaction)(peerId)
}

/// The same for many chats: the settings are looked up only once.
func tghubHoldsReads(transaction: Transaction) -> (PeerId) -> Bool {
    return tghubHoldsReads(ghost: transaction.getPreferencesEntry(key: TGHubGhostModeKeys.account), exceptions: transaction.getPreferencesEntry(key: TGHubChatExceptionsKeys.account))
}

func tghubHoldsReads(ghost: PreferencesEntry?, exceptions: PreferencesEntry?) -> (PeerId) -> Bool {
    let dontReadMessages = ghost?.get(TGHubGhostModeSettings.self)?.dontReadMessages ?? false
    let exceptions = tghubChatExceptions(exceptions)
    return { peerId in
        return exceptions.holdsReads(peerId: peerId, dontReadMessages: dontReadMessages)
    }
}

func tghubCurrentHeldReadMarks(transaction: Transaction) -> TGHubReadMarks? {
    return tghubHeldReadMarks(ghost: transaction.getPreferencesEntry(key: TGHubGhostModeKeys.account), exceptions: transaction.getPreferencesEntry(key: TGHubChatExceptionsKeys.account), marks: transaction.getPreferencesEntry(key: TGHubReadMarksKeys.account))
}

/// The first unseen mention or reaction of a counter key that "Hide read on my side" leaves visible.
enum TGHubVisibleCounterMember {
    /// Nothing of the key is hidden: the jump goes as upstream's.
    case notHidden
    /// Every member is hidden.
    case allHidden
    /// It cannot be told (a hole, too many members): the jump goes as upstream's.
    case unknown
    /// The first visible member. A hole above `holesFloor` and below it may hide an earlier one.
    case member(id: MessageId.Id, holesFloor: MessageId.Id)
}

/// The key's first unseen member after what the mark hides, for the jump buttons. Reads the held marks itself: no
/// marks held, nothing hidden.
func tghubFirstVisibleCounterMember(transaction: Transaction, key: MessageCounterKey) -> TGHubVisibleCounterMember {
    guard let marks = tghubCurrentHeldReadMarks(transaction: transaction), let peer = transaction.getPeer(key.peerId) else {
        return .notHidden
    }
    var holesFloor: MessageId.Id = 0
    let isHidden: (MessageId.Id) -> Bool
    if key.threadId == nil, tghubReadsByTopic(transaction: transaction, peer: peer) || tghubIsBotWithTopics(peer) {
        // A forum's own key holds the members of all its topics, each hidden by its own topic's mark or that of "All".
        let topicMarks = tghubMarksWithTopics(transaction: transaction, marks: marks, peerId: key.peerId)
        if !topicMarks.keys.contains(where: { $0.peerId == key.peerId }) {
            return .notHidden
        }
        isHidden = tghubIsHiddenByTopic(transaction: transaction, peer: peer, marks: topicMarks)
    } else {
        guard let mark = tghubMarksWithTopics(transaction: transaction, marks: marks, peerId: key.peerId).mark(peerId: key.peerId, threadId: key.threadId) else {
            return .notHidden
        }
        holesFloor = mark
        isHidden = { id in
            return id <= mark
        }
    }
    let limit = 300
    let members = transaction.getMessageCounterMembers(key, from: 0, limit: limit)
    for id in members {
        if !isHidden(id) {
            return .member(id: id, holesFloor: holesFloor)
        }
    }
    if members.count >= limit || !transaction.getMessageCounterHoles(key).isEmpty {
        return .unknown
    }
    return .allHidden
}

/// What the UI hides and adds, counted inside a transaction: for the extensions (the widget), which have no running
/// account.
public func tghubHiddenRead(postbox: Postbox, transaction: Transaction) -> TGHubHiddenReadState {
    let marks = tghubCurrentHeldReadMarks(transaction: transaction)
    let copies = tghubStoredUnseenCopies(transaction: transaction)
    if marks == nil && copies.isEmpty {
        return .empty
    }
    let counted = tghubCountedCopies(transaction: transaction, copies: copies.copies, marks: tghubStoredReadMarks(transaction: transaction))
    return tghubComputeHiddenRead(transaction: transaction, marks: marks ?? TGHubReadMarks(), copies: counted, seedConfiguration: postbox.seedConfiguration)
}

/// A chat list group's totals as the UI shows them, read inside a transaction: for the
/// notification service's app badge, which has no running account.
public func tghubVisibleTotalUnreadState(postbox: Postbox, transaction: Transaction, groupId: PeerGroupId) -> ChatListTotalUnreadState {
    let state = transaction.getTotalUnreadState(groupId: groupId)
    return tghubHiddenRead(postbox: postbox, transaction: transaction).totalUnreadState(state, groupId: groupId)
}

/// Whether a topic's mark stays that Telegram's own read has reached: while there is, or may be, an unread message after it
/// (`hasUnread`), or it hides what a wrong count has too much after the read position. `visible`: the unread messages there are, if known.
/// Also while Telegram's count has that message: the next list of topics, or a read that is taken off the count, may set the
/// count to 0 again, and without a mark nothing would be counted here.
func tghubKeepsReachedTopicMark(visible: Int32?, hasUnread: Bool, count: Int32) -> Bool {
    if hasUnread {
        return true
    }
    guard count > 0, let visible else {
        return false
    }
    return visible < count
}

/// Whether an unread message may still come to a topic in which none is stored after `edge`: Telegram has told of a newer one
/// (`known`), and the history up to there has a gap. If that newest one is my own (`isKnownOwn`; it has to be stored for that)
/// and nothing is counted, there is none.
func tghubMayMissUnread(edge: Int32, known: Int32, hasGap: Bool, isKnownOwn: Bool, count: Int32) -> Bool {
    return known > edge && hasGap && (count > 0 || !isKnownOwn)
}

/// Whether a topic has an unread message after its mark and what was read of it or of its group: a stored one, or one that may
/// be missing (`tghubMayMissUnread`).
private func tghubTopicHasUnread(transaction: Transaction, peerId: PeerId, threadId: Int64, data: MessageHistoryThreadData, mark: Int32) -> Bool {
    let edge = max(mark, data.maxIncomingReadId, tghubReadEdge(transaction: transaction, key: TGHubReadMarkKey(peerId: peerId, threadId: nil)) ?? 0)
    if tghubThreadHasStoredUnread(transaction: transaction, peerId: peerId, threadId: threadId, after: edge) {
        return true
    }
    let known = data.maxKnownMessageId
    if known <= edge {
        return false
    }
    let hasGap = !transaction.getHoles(peerId: peerId, threadId: threadId, namespace: Namespaces.Message.Cloud, space: .everywhere, in: (edge + 1) ... known).isEmpty
    var isKnownOwn = false
    if hasGap, let message = transaction.getMessage(MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: known)) {
        isKnownOwn = message.flags.intersection(.IsIncomingMask).isEmpty
    }
    return tghubMayMissUnread(edge: edge, known: known, hasGap: hasGap, isKnownOwn: isKnownOwn, count: data.incomingUnreadCount)
}

/// Raises marks inside a transaction and drops the marks the server's own read has reached. A topic's stays while Telegram's
/// count has more than what is there after the read position (`tghubHiddenThreadReadCount`): reading it will not put the
/// count right while reads are held back. So does one that was reached while the topic has unread messages, or may have
/// one that is not stored yet: those that Telegram's count lacks, now or later, are counted from the mark. It goes when they
/// have been read.
/// Of several at once: the other marks are looked through only once. `keepsOthers`: where there is no room for all, the marks
/// that were there stay, and the first of these go. The result: those that went.
@discardableResult
func tghubRecordReadMarks(transaction: Transaction, _ raised: [(key: TGHubReadMarkKey, id: Int32)], keepsOthers: Bool = false) -> Set<TGHubReadMarkKey> {
    var marks = transaction.getPreferencesEntry(key: TGHubReadMarksKeys.account)?.get(TGHubReadMarks.self) ?? TGHubReadMarks()
    var isRaised = false
    var added: [TGHubReadMarkKey] = []
    for (key, id) in raised {
        if let current = marks.marks[key] {
            if current >= id {
                continue
            }
        } else {
            added.append(key)
        }
        marks.set(key, id: id)
        isRaised = true
    }
    if !isRaised {
        return Set()
    }
    tghubRemoveReachedMarks(transaction: transaction, &marks)
    var dropped = Set<TGHubReadMarkKey>()
    if keepsOthers {
        dropped = marks.limit(to: TGHubReadMarks.maxCount, dropping: added)
    }
    marks.limit(to: TGHubReadMarks.maxCount)
    transaction.setPreferencesEntry(key: TGHubReadMarksKeys.account, value: PreferencesEntry(marks))
    return dropped
}

/// Takes out the marks Telegram's own read has reached (`tghubRecordReadMarks`).
func tghubRemoveReachedMarks(transaction: Transaction, _ marks: inout TGHubReadMarks) {
    let allMarks = marks
    marks.remove(where: { key, mark in
        if let threadId = key.threadId {
            guard let data = transaction.getMessageHistoryThreadInfo(peerId: key.peerId, threadId: threadId)?.data.get(MessageHistoryThreadData.self), data.maxIncomingReadId >= mark else {
                return false
            }
            if tghubTopicHasUnread(transaction: transaction, peerId: key.peerId, threadId: threadId, data: data, mark: mark) {
                return !tghubKeepsReachedTopicMark(visible: nil, hasUnread: true, count: data.incomingUnreadCount)
            }
            var visible: Int32?
            if data.incomingUnreadCount > 0 {
                visible = tghubThreadVisibleUnreadCount(transaction: transaction, peerId: key.peerId, threadId: threadId, mark: data.maxIncomingReadId, known: data.maxKnownMessageId)
            }
            return !tghubKeepsReachedTopicMark(visible: visible, hasUnread: false, count: data.incomingUnreadCount)
        } else {
            if let combinedState = transaction.getCombinedPeerReadState(key.peerId), let cloudState = combinedState.states.first(where: { $0.0 == Namespaces.Message.Cloud }), case let .idBased(maxIncomingReadId, _, _, _, _) = cloudState.1 {
                if maxIncomingReadId >= mark, let peer = transaction.getPeer(key.peerId), tghubIsBotWithTopics(peer) {
                    // Reading the whole chat on another device leaves the counts of its topics: the mark still hides them, and
                    // what these counts lack is counted from it.
                    let topicMarks = tghubMarksWithTopics(transaction: transaction, marks: allMarks, peerId: key.peerId)
                    return !transaction.getMessageHistoryThreadIndex(peerId: key.peerId, limit: 100).contains(where: { item in
                        if item.info.summary.totalUnreadCount > 0 {
                            return true
                        }
                        guard let data = item.info.data.get(MessageHistoryThreadData.self) else {
                            return false
                        }
                        return tghubTopicHasUnread(transaction: transaction, peerId: key.peerId, threadId: item.threadId, data: data, mark: topicMarks.mark(peerId: key.peerId, threadId: item.threadId) ?? mark)
                    })
                }
                return maxIncomingReadId >= mark
            }
            if let combinedState = transaction.getCombinedPeerReadState(key.peerId), let secret = tghubSecretChatReadState(combinedState) {
                return secret.maxIncomingReadIndex.timestamp >= mark
            }
            return false
        }
    })
}

/// The chat list group each of these chats is in, none for one that is in no list, such as a group that was left: what is
/// hidden or added there counts in the totals of its group alone, and leaving or archiving a chat changes no count.
private func tghubChatListGroups(postbox: Postbox, peerIds: Set<PeerId>) -> Signal<[PeerId: PeerGroupId], NoError> {
    var viewKeys: [PeerId: PostboxViewKey] = [:]
    for peerId in peerIds {
        viewKeys[peerId] = .chatListIndex(id: peerId)
    }
    if viewKeys.isEmpty {
        return .single([:])
    }
    return postbox.combinedView(keys: Array(viewKeys.values))
    |> map { views -> [PeerId: PeerGroupId] in
        var groups: [PeerId: PeerGroupId] = [:]
        for (peerId, viewKey) in viewKeys {
            if let view = views.views[viewKey] as? ChatListIndexView, view.chatListIndex != nil, let groupId = view.inclusion.groupId {
                groups[peerId] = groupId
            }
        }
        return groups
    }
    |> distinctUntilChanged
}

/// Which topics are muted, of those the rows of these forums count as unread. Telegram's count of a forum stays the same when
/// one is muted, but what a hidden or added topic does to the totals changes. `chatPeerIds`: the chats with a mark of their
/// own. The bots with topics among them have that mark in each topic, so there also topics Telegram counts nothing in.
private func tghubMutedTopics(postbox: Postbox, forumPeerIds: Set<PeerId>, chatPeerIds: Set<PeerId>) -> Signal<Set<TGHubReadMarkKey>, NoError> {
    return postbox.transaction { transaction -> Set<PeerId> in
        return chatPeerIds.filter { peerId -> Bool in
            guard peerId.namespace == Namespaces.Peer.CloudUser, let peer = transaction.getPeer(peerId) else {
                return false
            }
            return tghubIsBotWithTopics(peer)
        }
    }
    |> mapToSignal { botPeerIds -> Signal<Set<TGHubReadMarkKey>, NoError> in
        return tghubMutedTopics(postbox: postbox, peerIds: forumPeerIds.union(botPeerIds), botPeerIds: botPeerIds)
    }
}

private func tghubMutedTopics(postbox: Postbox, peerIds: Set<PeerId>, botPeerIds: Set<PeerId>) -> Signal<Set<TGHubReadMarkKey>, NoError> {
    if peerIds.isEmpty {
        return .single(Set())
    }
    var items: [UnreadMessageCountsItem] = []
    for peerId in peerIds {
        items.append(.peer(id: peerId, handleThreads: true))
        if botPeerIds.contains(peerId) {
            items.append(.peer(id: peerId, handleThreads: false))
        }
    }
    return postbox.combinedView(keys: [.unreadCounts(items: items)])
    |> mapToSignal { _ -> Signal<Set<TGHubReadMarkKey>, NoError> in
        return postbox.transaction { transaction -> Set<TGHubReadMarkKey> in
            var topics = Set<TGHubReadMarkKey>()
            for peerId in peerIds {
                for item in transaction.getMessageHistoryThreadIndex(peerId: peerId, limit: 20) {
                    if item.info.summary.totalUnreadCount > 0 || botPeerIds.contains(peerId) {
                        topics.insert(TGHubReadMarkKey(peerId: peerId, threadId: item.threadId))
                    }
                }
            }
            return topics
        }
    }
    |> distinctUntilChanged
    |> mapToSignal { topics -> Signal<Set<TGHubReadMarkKey>, NoError> in
        var viewKeys: [TGHubReadMarkKey: PostboxViewKey] = [:]
        for topic in topics {
            if let threadId = topic.threadId {
                viewKeys[topic] = .messageHistoryThreadInfo(peerId: topic.peerId, threadId: threadId)
            }
        }
        if viewKeys.isEmpty {
            return .single(Set())
        }
        return postbox.combinedView(keys: Array(viewKeys.values))
        |> map { views -> Set<TGHubReadMarkKey> in
            var muted = Set<TGHubReadMarkKey>()
            for (topic, viewKey) in viewKeys {
                if let view = views.views[viewKey] as? MessageHistoryThreadInfoView, view.info?.summary.mutedUntil != nil {
                    muted.insert(topic)
                }
            }
            return muted
        }
    }
    |> distinctUntilChanged
}

/// What the count of `TGHubReadMarksContext.hiddenRead` begins with.
private struct TGHubHiddenReadInput: Equatable {
    /// The marks of the chats whose reads are held back.
    let held: TGHubReadMarks
    let copies: TGHubUnseenCopies
    /// All marks, while there are copies: what was seen stays seen after Ghost Mode has been turned off.
    let stored: TGHubReadMarks
}

/// The unseen copies that have been on the screen, among all that there are.
private struct TGHubShownUnseenCopies: Equatable {
    let key: TGHubReadMarkKey
    let shown: Set<MessageId>
    let unseen: TGHubUnseenCopies
}

/// A transaction that is left out if nobody waits for its result any more when its turn comes. (The Postbox runs one whose
/// signal has been disposed all the same.)
private func tghubWantedTransaction<T>(_ postbox: Postbox, _ f: @escaping (Transaction) -> T) -> Signal<T, NoError> {
    return Signal { subscriber in
        let isUnwanted = Atomic<Bool>(value: false)
        let disposable = postbox.transaction({ transaction -> T? in
            if isUnwanted.with({ $0 }) {
                return nil
            }
            return f(transaction)
        }).start(next: { value in
            if let value {
                subscriber.putNext(value)
            }
        }, completed: {
            subscriber.putCompletion()
        })
        return ActionDisposable {
            let _ = isUnwanted.swap(true)
            disposable.dispose()
        }
    }
}

/// The read marks of one account, what they hide, and the unseen copies of deleted messages
/// (`TGHubGhostModeContext.readMarks`).
public final class TGHubReadMarksContext {
    private let postbox: Postbox
    let accountPeerId: PeerId
    private let currentMarks = Atomic<TGHubReadMarks?>(value: nil)
    /// Nil until they have been read at the start.
    private let currentCopies = Atomic<TGHubUnseenCopies?>(value: nil)
    /// What was last passed on of the copies that have been on the screen.
    private let lastShownCopies = Atomic<TGHubShownUnseenCopies?>(value: nil)
    /// Marks that wait for their transaction.
    private let waitingMarks = Atomic<[TGHubReadMarkKey: Int32]>(value: [:])
    /// Up to where "All" of a group was last looked through for its topics, while nothing in the group has changed since.
    private let checkedGroups = Atomic<[PeerId: Int32]>(value: [:])
    private let recountNumber = Atomic<Int>(value: 0)
    private let recountPromise = ValuePromise<Int>(0)
    private let currentHiddenReadValue = Atomic<TGHubHiddenReadState>(value: .empty)
    private let hiddenReadPromise = ValuePromise<TGHubHiddenReadState>(.empty, ignoreRepeated: true)
    private var marksDisposable: Disposable?
    private var hiddenReadDisposable: Disposable?

    init(postbox: Postbox, accountPeerId: PeerId) {
        self.postbox = postbox
        self.accountPeerId = accountPeerId

        let checkedGroups = self.checkedGroups
        postbox.tghubSetTopicChangeObserver { peerIds in
            if checkedGroups.with({ $0.isEmpty }) {
                return
            }
            let _ = checkedGroups.modify { value in
                return value.filter { !peerIds.contains($0.key) }
            }
        }

        let currentMarks = self.currentMarks
        let currentCopies = self.currentCopies
        self.marksDisposable = (postbox.preferencesView(keys: [TGHubReadMarksKeys.account, TGHubUnseenCopiesKeys.account])
        |> map { view -> (TGHubReadMarks, TGHubUnseenCopies) in
            return (view.values[TGHubReadMarksKeys.account]?.get(TGHubReadMarks.self) ?? TGHubReadMarks(), view.values[TGHubUnseenCopiesKeys.account]?.get(TGHubUnseenCopies.self) ?? TGHubUnseenCopies())
        }).start(next: { marks, copies in
            let _ = currentMarks.swap(marks)
            let _ = currentCopies.swap(copies)
        })

        let currentHiddenReadValue = self.currentHiddenReadValue
        let hiddenReadPromise = self.hiddenReadPromise
        let seedConfiguration = postbox.seedConfiguration
        let recounts = self.recountPromise.get()
        let hiddenRead: Signal<TGHubHiddenReadState, NoError> = postbox.preferencesView(keys: [TGHubGhostModeKeys.account, TGHubChatExceptionsKeys.account, TGHubReadMarksKeys.account, TGHubUnseenCopiesKeys.account])
        |> map { view -> TGHubHiddenReadInput in
            let held = tghubHeldReadMarks(ghost: view.values[TGHubGhostModeKeys.account], exceptions: view.values[TGHubChatExceptionsKeys.account], marks: view.values[TGHubReadMarksKeys.account])
            let copies = view.values[TGHubUnseenCopiesKeys.account]?.get(TGHubUnseenCopies.self) ?? TGHubUnseenCopies()
            let stored = copies.isEmpty ? nil : view.values[TGHubReadMarksKeys.account]?.get(TGHubReadMarks.self)
            return TGHubHiddenReadInput(held: held ?? TGHubReadMarks(), copies: copies, stored: stored ?? TGHubReadMarks())
        }
        |> distinctUntilChanged
        |> mapToSignal { input -> Signal<(TGHubHiddenReadInput, Set<TGHubReadMarkKey>), NoError> in
            if input.copies.isEmpty {
                return .single((input, Set()))
            }
            // What the copies are read with.
            return postbox.transaction { transaction -> (TGHubHiddenReadInput, Set<TGHubReadMarkKey>) in
                var keys = Set<TGHubReadMarkKey>()
                for (peerId, copies) in Dictionary(grouping: input.copies.copies, by: { $0.peerId }) {
                    guard let peer = transaction.getPeer(peerId) else {
                        continue
                    }
                    for threadId in Set(copies.map { $0.threadId }) {
                        if let key = tghubReadKey(transaction: transaction, peer: peer, threadId: threadId) {
                            keys.insert(key)
                        }
                    }
                }
                return (input, keys)
            }
        }
        |> mapToSignal { input, copyKeys -> Signal<TGHubHiddenReadState, NoError> in
            let marks = input.held
            let allKeys = Set(marks.keys).union(copyKeys)
            let peerIds = allKeys.filter({ $0.threadId == nil }).map { $0.peerId }
            let threadKeys = allKeys.filter { $0.threadId != nil }
            if peerIds.isEmpty && threadKeys.isEmpty {
                return .single(.empty)
            }
            // The peers whose topics have marks: their unread count is a count of topics.
            var threadPeerIds = Set<PeerId>()
            for key in threadKeys {
                threadPeerIds.insert(key.peerId)
            }
            var counterKeys = Set<MessageCounterKey>()
            for peerId in Set(peerIds).union(threadPeerIds) {
                counterKeys.insert(MessageCounterKey(peerId: peerId, threadId: nil, kind: .mention))
                counterKeys.insert(MessageCounterKey(peerId: peerId, threadId: nil, kind: .reaction))
            }
            for key in threadKeys {
                counterKeys.insert(MessageCounterKey(peerId: key.peerId, threadId: key.threadId, kind: .mention))
                counterKeys.insert(MessageCounterKey(peerId: key.peerId, threadId: key.threadId, kind: .reaction))
            }
            // Recounted whenever one of these chats' read state or count, one of these topics' or threads' read state
            // or newest message, their unseen mentions and reactions, their notification settings or the global ones
            // change, one of their unread topics is muted, one of them leaves its chat list group, and after messages of a topic
            // have been deleted (`recount`).
            var unreadCountItems: [UnreadMessageCountsItem] = []
            // Both counts of each: a bot with topics has marks of either kind.
            for peerId in Set(peerIds).union(threadPeerIds) {
                unreadCountItems.append(UnreadMessageCountsItem.peer(id: peerId, handleThreads: false))
                unreadCountItems.append(UnreadMessageCountsItem.peer(id: peerId, handleThreads: true))
            }
            var keys: [PostboxViewKey] = [
                .unreadCounts(items: unreadCountItems),
                .peerNotificationSettings(peerIds: Set(peerIds).union(threadPeerIds)),
                .preferences(keys: Set([PreferencesKeys.globalNotifications])),
                .messageCounterStats(keys: counterKeys)
            ]
            for key in threadKeys {
                if let threadId = key.threadId {
                    keys.append(.messageHistoryThreadInfo(peerId: key.peerId, threadId: threadId))
                    keys.append(.messageHistoryThreadHoles(peerId: key.peerId, threadId: threadId, namespace: Namespaces.Message.Cloud))
                }
            }
            return combineLatest(
                postbox.combinedView(keys: keys),
                recounts,
                tghubMutedTopics(postbox: postbox, forumPeerIds: threadPeerIds, chatPeerIds: Set(peerIds)),
                tghubChatListGroups(postbox: postbox, peerIds: Set(peerIds).union(threadPeerIds))
            )
            |> mapToSignal { _, _, _, _ -> Signal<TGHubHiddenReadState, NoError> in
                // Only the last of several changes is counted.
                return tghubWantedTransaction(postbox) { transaction -> TGHubHiddenReadState in
                    var copies: [TGHubReadMarkKey: [TGHubUnseenCopy]] = [:]
                    if !input.copies.isEmpty {
                        copies = tghubCountedCopies(transaction: transaction, copies: input.copies.copies, marks: input.stored)
                        tghubDropSeenCopies(transaction: transaction)
                    }
                    return tghubComputeHiddenRead(transaction: transaction, marks: marks, copies: copies, seedConfiguration: seedConfiguration)
                }
            }
        }
        self.hiddenReadDisposable = hiddenRead.start(next: { value in
            let _ = currentHiddenReadValue.swap(value)
            hiddenReadPromise.set(value)
        })
    }

    deinit {
        self.marksDisposable?.dispose()
        self.hiddenReadDisposable?.dispose()
    }

    /// The marks as stored.
    public var marks: Signal<TGHubReadMarks, NoError> {
        return self.postbox.preferencesView(keys: [TGHubReadMarksKeys.account])
        |> map { view -> TGHubReadMarks in
            return view.values[TGHubReadMarksKeys.account]?.get(TGHubReadMarks.self) ?? TGHubReadMarks()
        }
        |> distinctUntilChanged
    }

    /// `marks` now; none before they have been read at the start.
    var currentStoredMarks: TGHubReadMarks {
        return self.currentMarks.with { $0 } ?? TGHubReadMarks()
    }

    /// What the UI hides and adds now; empty (the real state) while no chat's reads are held back and no copy is unseen.
    public var hiddenRead: Signal<TGHubHiddenReadState, NoError> {
        return self.hiddenReadPromise.get()
    }

    /// `hiddenRead` now, for code that reads it synchronously.
    public var currentHiddenRead: TGHubHiddenReadState {
        return self.currentHiddenReadValue.with { $0 }
    }

    /// The mark's key and value for a held-back read up to `index`: the message id, or in a secret chat (read by date)
    /// the message's date.
    private func mark(index: MessageIndex, threadId: Int64?) -> (key: TGHubReadMarkKey, id: Int32)? {
        let messageId = index.id
        if messageId.peerId == self.accountPeerId {
            return nil
        }
        if messageId.peerId.namespace == Namespaces.Peer.SecretChat {
            return (TGHubReadMarkKey(peerId: messageId.peerId, threadId: nil), index.timestamp)
        }
        if messageId.namespace != Namespaces.Message.Cloud {
            return nil
        }
        return (TGHubReadMarkKey(peerId: messageId.peerId, threadId: threadId), messageId.id)
    }

    /// What a read of a chat up to `index` reaches on the server. The kept copy of a deleted message is only here: then it
    /// is the newest message before it that is still there. Nil if none is stored. Topics leave copies out themselves
    /// (`chatHistoryMaxVisibleReadIndex`). The copy's own date or id is no read of the chat: it would take the copies before
    /// it along, seen or not (`tghubSeenCopies`).
    private func liveIndex(_ index: MessageIndex, threadId: Int64?, transaction: Transaction) -> MessageIndex? {
        let peerId = index.id.peerId
        if index.id.namespace != Namespaces.Message.TGHubDeleted {
            return index
        }
        if peerId.namespace == Namespaces.Peer.SecretChat {
            return transaction.tghubMessageBefore(index, threadId: nil, namespaces: [Namespaces.Message.SecretIncoming])
        }
        guard threadId == nil, let id = tghubCloudId(ofCopy: index.id), let live = transaction.messageIdsInRange(peerId: peerId, namespace: Namespaces.Message.Cloud, range: 1 ... id, limit: 1, fromUpperBound: true).first else {
            return nil
        }
        return transaction.getMessage(live)?.index
    }

    /// Up to where the chat is to be read for Telegram when the kept copy at `index` is the newest message on the screen:
    /// the newest message before it that is still there, nil if none is stored. (Telegram has no read state for copies
    /// and would leave that message unread as long as there are newer ones.)
    func liveReadIndex(_ index: MessageIndex, transaction: Transaction) -> MessageIndex? {
        return self.liveIndex(index, threadId: nil, transaction: transaction)
    }

    // MARK: - Unseen copies of deleted messages

    /// Copies just saved, or just learnt to be of deleted messages (`tghubAddUnseenCopies`).
    func addUnseenCopies(_ copyIds: [MessageId], transaction: Transaction, seenElsewhere: (TGHubReadMarkKey) -> Int32?) {
        let accountPeerId = self.accountPeerId
        tghubAddUnseenCopies(transaction: transaction, copyIds: copyIds.filter { $0.peerId != accountPeerId }, seenElsewhere: seenElsewhere)
    }

    /// The chat (`threadId`: the topic) on the screen shows these copies, or has: they have been seen. It may tell so at
    /// every step of a scroll. The comments of a post do not reach the copies of their group.
    public func markCopiesSeen(peerId: PeerId, threadId: Int64?, shown: TGHubShownCopies) {
        if case let .rows(ids) = shown, ids.isEmpty {
            return
        }
        if let unseen = self.currentCopies.with({ $0 }) {
            var ids = Set<MessageId>()
            for copy in unseen.copies {
                if copy.peerId != peerId {
                    continue
                }
                // A message of no topic is one of "General"; a bot has none.
                if let threadId, (copy.threadId ?? (peerId.namespace == Namespaces.Peer.CloudChannel ? 1 : 0)) != threadId {
                    continue
                }
                if shown.contains(copy) {
                    ids.insert(copy.copyId)
                }
            }
            if ids.isEmpty {
                return
            }
            switch shown {
            case .rows:
                // One that waits for another before it (`tghubSeenCopies`) goes on being shown.
                let value = TGHubShownUnseenCopies(key: TGHubReadMarkKey(peerId: peerId, threadId: threadId), shown: ids, unseen: unseen)
                if self.lastShownCopies.swap(value) == value {
                    return
                }
            case .end, .upTo:
                let _ = self.lastShownCopies.swap(nil)
            }
        }
        let _ = self.postbox.transaction({ transaction -> Void in
            let _ = tghubMarkCopiesSeen(transaction: transaction, peerId: peerId, threadId: threadId, shown: shown)
        }).start()
    }

    /// "Mark as read" of a chat or topic (`setToValue` false), or the switch of its unread mark (nil). `telegram`: Telegram's own,
    /// with what it is to do. `forEveryone`: it was offered as "Mark as read for everyone", so Telegram is told, also where only
    /// unseen copies show.
    func setUnreadMark(transaction: Transaction, peerId: PeerId, threadId: Int64?, setToValue: Bool?, forEveryone: Bool = false, _ telegram: (Bool?) -> Void) {
        let hasUncountedUnread = setToValue != true && self.hasUncountedUnread(transaction: transaction, peerId: peerId, threadId: threadId)
        if setToValue != true && !hasUncountedUnread && self.markCopiesRead(transaction: transaction, peerId: peerId, threadId: threadId, forEveryone: forEveryone) {
            return
        }
        telegram(tghubUnreadMarkValue(setToValue, hasUncountedUnread: hasUncountedUnread))
        if hasUncountedUnread {
            // After the read: it raises the mark, past messages that Telegram is to be told of.
            tghubMarkCopiesSeen(transaction: transaction, peerId: peerId, threadId: threadId)
        }
    }

    /// Whether the topic, or one of those the chat's row counts, has unread messages that Telegram's count of it lacks.
    private func hasUncountedUnread(transaction: Transaction, peerId: PeerId, threadId: Int64?) -> Bool {
        if let threadId {
            return tghubHasUncountedUnread(transaction: transaction, peerId: peerId, threadId: threadId)
        }
        guard let peer = transaction.getPeer(peerId), peer.isForumOrMonoForum, tghubIsThreadBasedPeer(transaction: transaction, seedConfiguration: self.postbox.seedConfiguration, peer: peer) else {
            return false
        }
        // As many as Telegram's own "Read" of a forum reaches.
        return transaction.getMessageHistoryThreadIndex(peerId: peerId, limit: 20).contains(where: { item in
            return tghubHasUncountedUnread(transaction: transaction, peerId: peerId, threadId: item.threadId)
        })
    }

    /// Whether the chat's row shows unread messages (topics), as `tghubCanReadHere` has it. Not where it is marked as unread by hand.
    func showsUnread(transaction: Transaction, peer: Peer, hiddenRead: TGHubHiddenReadState) -> Bool {
        if tghubIsThreadBasedPeer(transaction: transaction, seedConfiguration: self.postbox.seedConfiguration, peer: peer) {
            // As many topics as its row counts.
            let count: Int = transaction.getMessageHistoryThreadIndex(peerId: peer.id, limit: 20).filter({ $0.info.summary.totalUnreadCount > 0 }).count
            return hiddenRead.unreadCount(peerId: peer.id, count: count) > 0
        }
        let state = transaction.getCombinedPeerReadState(peer.id)
        if state?.markedUnread ?? false {
            return false
        }
        let count: Int32 = state?.count ?? 0
        return hiddenRead.unreadCount(peerId: peer.id, count: count) > 0
    }

    /// The chats of a list that show something as unread which Telegram has as read, for whether "Read all" has something to do.
    func addedUnreadPeerIds(transaction: Transaction, groupId: PeerGroupId, filterPredicate: ChatListFilterPredicate?) -> [PeerId] {
        return self.currentHiddenRead.addedUnreadPeerIds.filter { peerId -> Bool in
            guard let peer = transaction.getPeer(peerId) else {
                return false
            }
            return tghubIsListed(transaction: transaction, peer: peer, groupId: groupId, filterPredicate: filterPredicate)
        }
    }

    /// "Read all": the chats among those with marks that are unread by our own count, which Telegram's list of unread chats may
    /// not have.
    func uncountedPeerIds(transaction: Transaction, groupId: PeerGroupId, filterPredicate: ChatListFilterPredicate?) -> [PeerId] {
        guard let marks = tghubCurrentHeldReadMarks(transaction: transaction) else {
            return []
        }
        return Array(Set(marks.keys.map { $0.peerId })).filter { peerId -> Bool in
            guard let peer = transaction.getPeer(peerId), tghubIsListed(transaction: transaction, peer: peer, groupId: groupId, filterPredicate: filterPredicate) else {
                return false
            }
            return self.hasUncountedUnread(transaction: transaction, peerId: peerId, threadId: nil)
        }
    }

    /// `setUnreadMark` where only copies are unread: whether that was all of it, so that Telegram is told nothing. (Its own toggle
    /// would mark a chat without unread messages as unread.)
    private func markCopiesRead(transaction: Transaction, peerId: PeerId, threadId: Int64?, forEveryone: Bool) -> Bool {
        let isUnreadOnlyByCopies = !forEveryone && self.currentHiddenRead.isUnreadOnlyByCopies(peerId: peerId, threadId: threadId)
        guard tghubMarkCopiesSeen(transaction: transaction, peerId: peerId, threadId: threadId) else {
            return false
        }
        if isUnreadOnlyByCopies && tghubHoldsReads(transaction: transaction, peerId: peerId) {
            return true
        }
        // What Telegram has unread besides is read as usual. A topic's count may be of these very messages.
        if let threadId {
            guard let data = transaction.getMessageHistoryThreadInfo(peerId: peerId, threadId: threadId)?.data.get(MessageHistoryThreadData.self) else {
                return true
            }
            return data.incomingUnreadCount == 0 && !data.isMarkedUnread
        }
        if let peer = transaction.getPeer(peerId), tghubReadsByTopic(transaction: transaction, peer: peer) || tghubIsBotWithTopics(peer), tghubIsThreadBasedPeer(transaction: transaction, seedConfiguration: self.postbox.seedConfiguration, peer: peer) {
            // Of its topics Telegram's toggle reads only the unread ones.
            return false
        }
        return !(transaction.getCombinedPeerReadState(peerId)?.isUnread ?? false)
    }

    /// Messages of a topic have been deleted: Telegram's count of it does not change, but what the marks hide of it does.
    func recount() {
        let number = self.recountNumber.modify { $0 + 1 }
        let recountPromise = self.recountPromise
        // Not inside the transaction that has deleted them.
        Queue.concurrentDefaultQueue().async {
            recountPromise.set(number)
        }
    }

    private func isRecorded(_ key: TGHubReadMarkKey, id: Int32, current: Int32?) -> Bool {
        let mayHaveTopics = key.threadId == nil && key.peerId.namespace == Namespaces.Peer.CloudChannel
        return tghubIsSeenRecorded(id: id, mark: current, mayHaveTopics: mayHaveTopics, checked: self.checkedGroups.with { $0[key.peerId] })
    }

    /// Marks the message at `index` (and what is above it) as seen: an automatic read of it was held back. The history tells
    /// so only of a newer message than any it has told of since it was opened.
    func record(index: MessageIndex, threadId: Int64?) {
        if index.id.namespace == Namespaces.Message.TGHubDeleted {
            let _ = self.postbox.transaction({ transaction -> Void in
                self.record(transaction: transaction, index: index, threadId: threadId)
            }).start()
            return
        }
        guard let mark = self.mark(index: index, threadId: threadId) else {
            return
        }
        if self.isRecorded(mark.key, id: mark.id, current: self.currentMarks.with({ $0?.marks[mark.key] })) {
            return
        }
        // While the Postbox is busy with others, a scroll may tell of many: the newest is enough.
        var isWaiting = false
        let _ = self.waitingMarks.modify { value in
            var value = value
            isWaiting = value[mark.key] != nil
            value[mark.key] = max(value[mark.key] ?? mark.id, mark.id)
            return value
        }
        if isWaiting {
            return
        }
        let _ = self.postbox.transaction({ transaction -> Void in
            var waiting: Int32?
            let _ = self.waitingMarks.modify { value in
                var value = value
                waiting = value.removeValue(forKey: mark.key)
                return value
            }
            guard let id = waiting, !self.isRecorded(mark.key, id: id, current: tghubStoredReadMarks(transaction: transaction).marks[mark.key]) else {
                return
            }
            self.record(transaction: transaction, key: mark.key, id: id)
        }).start()
    }

    /// With the topics whose messages were seen in "All" of a group, or of a channel's direct messages: each gets the mark of
    /// its own newest message up to there. (Those of a bot have the mark of "All" itself: `tghubMarksWithTopics`.)
    private func record(transaction: Transaction, key: TGHubReadMarkKey, id: Int32) {
        let marks = tghubStoredReadMarks(transaction: transaction)
        let current = marks.marks[key] ?? 0
        var raised: [(key: TGHubReadMarkKey, id: Int32)] = []
        if key.threadId == nil, let peer = transaction.getPeer(key.peerId), tghubReadsByTopic(transaction: transaction, peer: peer) {
            raised = tghubTopicMarksOfAll(transaction: transaction, marks: marks, peerId: key.peerId, seen: max(id, current), limit: 100)
        }
        // They may be many: the marks of other chats do not go for them.
        tghubRecordReadMarks(transaction: transaction, raised.sorted(by: { $0.id < $1.id }), keepsOthers: true)
        tghubRecordReadMarks(transaction: transaction, [(key: key, id: id)])
        if key.threadId == nil && key.peerId.namespace == Namespaces.Peer.CloudChannel {
            // A change in this very transaction takes it out again when it commits.
            let _ = self.checkedGroups.modify { value in
                var value = value
                value[key.peerId] = max(id, current)
                return value
            }
        }
    }

    /// `record(index:threadId:)` inside a running transaction.
    func record(transaction: Transaction, index: MessageIndex, threadId: Int64?) {
        guard let live = self.liveIndex(index, threadId: threadId, transaction: transaction), let mark = self.mark(index: live, threadId: threadId) else {
            return
        }
        self.record(transaction: transaction, key: mark.key, id: mark.id)
    }

    /// Where the history of a chat or topic opens when the first unseen message in it is a deleted one: at its copy, with
    /// the "Unread messages" separator right before it. Nil when it is another, or there is none.
    ///
    /// The separator follows the newest message of a namespace with a read state that it says is read, or comes before
    /// the first one of that namespace if none is. So there is a state only for the namespace of the message before
    /// the copy; if the copy is the first message of all, for the copies.
    private func unseenCopyAnchor(transaction: Transaction, peerId: PeerId, threadId: Int64?) -> TGHubHiddenReadHistoryAnchor? {
        let stored = tghubStoredUnseenCopies(transaction: transaction).copies.filter { $0.peerId == peerId }
        if stored.isEmpty {
            return nil
        }
        let key = TGHubReadMarkKey(peerId: peerId, threadId: threadId)
        let counted = tghubCountedCopies(transaction: transaction, copies: stored, marks: tghubStoredReadMarks(transaction: transaction))
        let isAllOfTopics = threadId == nil && (transaction.getPeer(peerId).flatMap { tghubReadsByTopic(transaction: transaction, peer: $0) || tghubIsBotWithTopics($0) } ?? false)
        var copies: [TGHubUnseenCopy] = counted[key] ?? []
        if isAllOfTopics {
            // "All" has the copies of all topics, of a group and of a bot.
            copies = Array(counted.values.joined()).sorted(by: { $0.index < $1.index })
        }
        guard let first = copies.first else {
            return nil
        }
        let held = tghubCurrentHeldReadMarks(transaction: transaction)
        if isAllOfTopics {
            if tghubGroupHasVisibleUnread(transaction: transaction, peerId: peerId, marks: held ?? TGHubReadMarks(), before: first) {
                return nil
            }
        } else {
            let mark = held.flatMap { tghubMarksWithTopics(transaction: transaction, marks: $0, peerId: peerId).marks[key] }
            if tghubHasVisibleUnread(transaction: transaction, key: key, mark: mark, before: first) {
                return nil
            }
        }
        let previous = transaction.tghubMessageBefore(first.index, threadId: threadId, namespaces: [Namespaces.Message.Cloud, Namespaces.Message.Local, Namespaces.Message.SecretIncoming, Namespaces.Message.TGHubDeleted])
        let readIndex = first.index.peerLocalPredecessor()
        let state = CombinedPeerReadState(states: [((previous ?? first.index).id.namespace, .indexBased(maxIncomingReadIndex: readIndex, maxOutgoingReadIndex: readIndex, count: Int32(clamping: copies.count), markedUnread: false))])
        return TGHubHiddenReadHistoryAnchor(index: .message(previous ?? first.index), readStates: .peer([peerId: state]))
    }

    /// Where a chat's history opens while the mark hides some of its unread messages or its first unseen message is a
    /// deleted one, with the read state to draw it with. Nil when it opens as upstream's.
    public func historyAnchor(peerId: PeerId) -> Signal<TGHubHiddenReadHistoryAnchor?, NoError> {
        return self.postbox.transaction(userInteractive: true, { transaction -> TGHubHiddenReadHistoryAnchor? in
            // Upstream opens at the unread messages only for a chat in the chat list.
            guard transaction.getPeerChatListIndex(peerId) != nil else {
                return nil
            }
            if let anchor = self.unseenCopyAnchor(transaction: transaction, peerId: peerId, threadId: nil) {
                return anchor
            }
            guard let marks = tghubCurrentHeldReadMarks(transaction: transaction), let mark = tghubGroupMark(transaction: transaction, peerId: peerId, marks: marks) else {
                return nil
            }
            guard let peer = transaction.getPeer(peerId), let count = tghubHiddenReadCount(transaction: transaction, peer: peer, mark: mark) else {
                return nil
            }
            let index: MessageHistoryAnchorIndex
            if count.hiddenCount < count.serverCount && peerId.namespace == Namespaces.Peer.SecretChat {
                // A secret chat: at the mark's date.
                index = .message(MessageIndex.upperBound(peerId: peerId, timestamp: mark, namespace: Namespaces.Message.SecretIncoming))
            } else if count.hiddenCount < count.serverCount {
                // At the newest stored message up to the mark, as upstream opens at the last read message.
                guard let id = transaction.messageIdsInRange(peerId: peerId, namespace: Namespaces.Message.Cloud, range: 1 ... mark, limit: 1, fromUpperBound: true).first, let message = transaction.getMessage(id) else {
                    return nil
                }
                index = .message(message.index)
            } else if let scrollIndex = transaction.getPeerChatInterfaceState(peerId)?.historyScrollMessageIndex {
                // Everything is hidden: as a read chat, at the saved scroll position.
                index = .message(scrollIndex)
            } else {
                index = .upperBound
            }
            return TGHubHiddenReadHistoryAnchor(index: index, readStates: .peer([peerId: count.state]))
        })
    }

    /// Where a forum topic's history opens while the mark hides some of its unread messages, Telegram's count lacks some, or
    /// its first unseen message is a deleted one, with the read state to draw it with. Nil when it opens as upstream's.
    public func historyAnchor(peerId: PeerId, threadId: Int64) -> Signal<TGHubHiddenReadHistoryAnchor?, NoError> {
        return self.postbox.transaction(userInteractive: true, { transaction -> TGHubHiddenReadHistoryAnchor? in
            if let anchor = self.unseenCopyAnchor(transaction: transaction, peerId: peerId, threadId: threadId) {
                return anchor
            }
            guard let marks = tghubCurrentHeldReadMarks(transaction: transaction), let mark = tghubMarksWithTopics(transaction: transaction, marks: marks, peerId: peerId).mark(peerId: peerId, threadId: threadId) else {
                return nil
            }
            guard let count = tghubHiddenThreadReadCount(transaction: transaction, peerId: peerId, threadId: threadId, mark: mark) else {
                return tghubSeenTopicAnchor(transaction: transaction, peerId: peerId, threadId: threadId, mark: mark)
            }
            let index: MessageHistoryAnchorIndex
            if count.hiddenCount < count.serverCount {
                // At the newest stored message of the topic up to the mark.
                guard let message = tghubThreadMessages(transaction: transaction, peerId: peerId, threadId: threadId, limit: 300).first(where: { $0.id.id <= mark }) else {
                    return nil
                }
                index = .message(message.index)
            } else {
                // Everything is hidden: as a read topic, at the bottom.
                index = .upperBound
            }
            return TGHubHiddenReadHistoryAnchor(index: index, readStates: .peer([peerId: count.state]))
        })
    }

    /// `chatLocationInput` of a comment thread as the history opens it while the mark hides some of its unread comments:
    /// the thread's read edge is raised to the mark, so the history opens there and the "Unread messages" separator
    /// follows it. Any other input, and a thread without a mark, come back as they are.
    public func hidingRead(chatLocationInput: ChatLocationInput) -> Signal<ChatLocationInput, NoError> {
        guard case let .thread(peerId, threadId, data) = chatLocationInput else {
            return .single(chatLocationInput)
        }
        return self.postbox.transaction(userInteractive: true, { transaction -> Int32? in
            return tghubCurrentHeldReadMarks(transaction: transaction)?.mark(peerId: peerId, threadId: threadId)
        })
        |> map { mark -> ChatLocationInput in
            guard let mark else {
                return chatLocationInput
            }
            let raisedData = data
            |> map { input -> MessageHistoryViewExternalInput in
                if let current = input.maxReadIncomingMessageId, current.id >= mark {
                    return input
                }
                return MessageHistoryViewExternalInput(content: input.content, maxReadIncomingMessageId: MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: mark), maxReadOutgoingMessageId: input.maxReadOutgoingMessageId)
            }
            return .thread(peerId: peerId, threadId: threadId, data: raisedData)
        }
    }
}
