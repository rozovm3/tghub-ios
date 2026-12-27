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
}

/// What the UI hides for one chat, or for one topic or comment thread.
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

    init(mark: Int32, maxIncomingReadId: Int32, serverCount: Int32, hiddenCount: Int32, groupId: PeerGroupId?, summaryTags: PeerSummaryCounterTags, isRemovedFromTotalUnreadCount: Bool, visibleUnreadCount: Int32? = nil, mentionCount: Int32 = 0, hiddenMentionCount: Int32 = 0, reactionCount: Int32 = 0, hiddenReactionCount: Int32 = 0, hiddenTopicCount: Int32? = nil) {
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
    }

    /// How much the count of the chat's row loses: messages, for a forum topics.
    fileprivate var hiddenRowCount: Int32 {
        return self.hiddenTopicCount ?? self.hiddenCount
    }

    /// Everything unread is at or below the mark: the chat shows as read.
    public var isFullyHidden: Bool {
        return self.serverCount > 0 && self.hiddenCount >= self.serverCount
    }

    /// Every unseen mention is at or below the mark.
    public var hidesMentions: Bool {
        return self.hiddenMentionCount > 0 && self.hiddenMentionCount >= self.mentionCount
    }

    /// Every unseen reaction is at or below the mark.
    public var hidesReactions: Bool {
        return self.hiddenReactionCount > 0 && self.hiddenReactionCount >= self.reactionCount
    }

    /// `combinedState` as the UI shows it: read up to the mark. Nil when nothing changes (the server read reached the
    /// mark, the chat is marked unread by hand, nothing is unread).
    func apply(_ combinedState: CombinedPeerReadState) -> CombinedPeerReadState? {
        return tghubApplyHiddenRead(combinedState, mark: self.mark, hiddenCount: { _ in self.hiddenRowCount })
    }
}

/// A secret chat's read state of incoming messages: by date (index), not by id. Nil for other chats.
private func tghubSecretChatReadState(_ combinedState: CombinedPeerReadState) -> (position: Int, maxIncomingReadIndex: MessageIndex, maxOutgoingReadIndex: MessageIndex, count: Int32, markedUnread: Bool)? {
    guard let position = combinedState.states.firstIndex(where: { $0.0 == Namespaces.Message.SecretIncoming }), case let .indexBased(maxIncomingReadIndex, maxOutgoingReadIndex, count, markedUnread) = combinedState.states[position].1 else {
        return nil
    }
    return (position, maxIncomingReadIndex, maxOutgoingReadIndex, count, markedUnread)
}

private func tghubApplyHiddenRead(_ combinedState: CombinedPeerReadState, mark: Int32, hiddenCount: (Int32) -> Int32) -> CombinedPeerReadState? {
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
    if count <= 0 || maxIncomingReadId >= mark {
        return nil
    }
    let visibleCount = max(0, count - hiddenCount(count))
    if visibleCount == count {
        return nil
    }
    var states = combinedState.states
    states[index] = (Namespaces.Message.Cloud, .idBased(maxIncomingReadId: mark, maxOutgoingReadId: maxOutgoingReadId, maxKnownId: max(maxKnownId, mark), count: visibleCount, markedUnread: markedUnread))
    return CombinedPeerReadState(states: states)
}

/// What the UI hides now, for every chat, topic and thread with a mark. Empty while "Hide read on my side" or "Don't read
/// messages" is off.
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
        return max(0, count - Int(peer.hiddenRowCount))
    }

    /// A chat's unread count as the UI shows it.
    public func unreadCount(peerId: PeerId, count: Int32) -> Int32 {
        guard let peer = self.peers[peerId] else {
            return count
        }
        return max(0, count - peer.hiddenRowCount)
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
        return result
    }

    /// A topic's or comment thread's unread count as the UI shows it: not more than what lies after the mark.
    public func unreadCount(peerId: PeerId, threadId: Int64, count: Int32) -> Int32 {
        guard let thread = self.threads[TGHubReadMarkKey(peerId: peerId, threadId: threadId)], let visibleUnreadCount = thread.visibleUnreadCount else {
            return count
        }
        return max(0, min(count, visibleUnreadCount))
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

    /// A chat's read counters as the UI shows them.
    public func readCounters(peerId: PeerId, _ readCounters: EnginePeerReadCounters) -> EnginePeerReadCounters {
        return self.readCounters(entry: self.peers[peerId], readCounters)
    }

    private func readCounters(entry: TGHubHiddenReadPeer?, _ readCounters: EnginePeerReadCounters) -> EnginePeerReadCounters {
        guard let entry, let state = readCounters._asReadCounters(), let updatedState = entry.apply(state) else {
            return readCounters
        }
        return EnginePeerReadCounters(state: updatedState, isMuted: readCounters.isMuted)
    }

    /// A chat list group's totals (folder tabs, the Chats tab, the app icon) without what is hidden.
    public func totalUnreadState(_ state: ChatListTotalUnreadState, groupId: PeerGroupId) -> ChatListTotalUnreadState {
        if self.peers.isEmpty {
            return state
        }
        var result = state
        for (_, peer) in self.peers {
            guard peer.groupId == groupId, peer.hiddenCount > 0 else {
                continue
            }
            let hiddenChatCount: Int32 = peer.isFullyHidden ? 1 : 0
            for tag in peer.summaryTags {
                if let value = result.absoluteCounters[tag] {
                    result.absoluteCounters[tag] = ChatListTotalUnreadCounters(messageCount: max(0, value.messageCount - peer.hiddenCount), chatCount: max(0, value.chatCount - hiddenChatCount))
                }
                if !peer.isRemovedFromTotalUnreadCount, let value = result.filteredCounters[tag] {
                    result.filteredCounters[tag] = ChatListTotalUnreadCounters(messageCount: max(0, value.messageCount - peer.hiddenCount), chatCount: max(0, value.chatCount - hiddenChatCount))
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

    /// A topic of a forum's row as the UI shows it: read when everything unread in it is at or below the mark.
    private func forumTopicData(peerId: PeerId, _ data: EngineChatList.ForumTopicData) -> EngineChatList.ForumTopicData {
        guard data.isUnread, self.threads[TGHubReadMarkKey(peerId: peerId, threadId: data.id)]?.isFullyHidden == true else {
            return data
        }
        return EngineChatList.ForumTopicData(id: data.id, title: data.title, iconFileId: data.iconFileId, iconColor: data.iconColor, maxOutgoingReadMessageId: data.maxOutgoingReadMessageId, isUnread: false, threadPeer: data.threadPeer)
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
            var hiddenPeerIds = Set<PeerId>()
            for (peerId, peer) in self.peers {
                if peer.groupId == groupId && peer.isFullyHidden {
                    hiddenPeerIds.insert(peerId)
                }
            }
            if hiddenPeerIds.isEmpty {
                return groupItem
            }
            changed = true
            return EngineChatList.GroupItem(
                id: groupItem.id,
                topMessage: groupItem.topMessage,
                items: groupItem.items.map { item -> EngineChatList.GroupItem.Item in
                    if item.isUnread && hiddenPeerIds.contains(item.peer.peerId) {
                        return EngineChatList.GroupItem.Item(peer: item.peer, isUnread: false)
                    }
                    return item
                },
                unreadCount: max(0, groupItem.unreadCount - hiddenPeerIds.count)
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
/// or is too long to count: then nothing is hidden, unless the newest message itself is at or below the mark.
private func tghubVisibleUnreadCount(transaction: Transaction, peerId: PeerId, mark: Int32, serverCount: Int32) -> Int32 {
    guard let topId = transaction.getTopPeerMessageId(peerId: peerId, namespace: Namespaces.Message.Cloud)?.id else {
        return serverCount
    }
    if topId <= mark {
        return 0
    }
    let range: ClosedRange<Int32> = (mark + 1) ... topId
    if !transaction.getHoles(peerId: peerId, threadId: nil, namespace: Namespaces.Message.Cloud, space: .everywhere, in: range).isEmpty {
        return serverCount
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
private func tghubReadsByTopic(transaction: Transaction, peer: Peer) -> Bool {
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

/// What the mark hides in a chat now. Nil when it hides nothing. Chats read by topic are left alone (their rows count
/// topics).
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
    if tghubReadsByTopic(transaction: transaction, peer: peer) {
        return nil
    }
    guard let combinedState = transaction.getCombinedPeerReadState(peerId) else {
        return nil
    }
    var serverCount: Int32 = 0
    var maxIncomingReadId: Int32 = 0
    var hiddenCount: Int32 = 0
    guard let state = tghubApplyHiddenRead(combinedState, mark: mark, hiddenCount: { count in
        serverCount = count
        hiddenCount = count - tghubVisibleUnreadCount(transaction: transaction, peerId: peerId, mark: mark, serverCount: count)
        return hiddenCount
    }) else {
        return nil
    }
    for (namespace, value) in combinedState.states {
        if namespace == Namespaces.Message.Cloud, case let .idBased(maxIncomingReadIdValue, _, _, _, _) = value {
            maxIncomingReadId = maxIncomingReadIdValue
        }
    }
    return TGHubHiddenReadCount(maxIncomingReadId: maxIncomingReadId, serverCount: serverCount, hiddenCount: hiddenCount, state: state)
}

/// A topic's or thread's incoming messages after the mark, counted from the stored thread. Nil when that cannot be told
/// (the newest message is unknown, a hole lies after the mark, the thread is too long to count): then nothing is hidden,
/// unless the newest message itself is at or below the mark.
private func tghubThreadVisibleUnreadCount(transaction: Transaction, peerId: PeerId, threadId: Int64, mark: Int32) -> Int32? {
    guard let top = transaction.getMessageHistoryThreadTopMessage(peerId: peerId, threadId: threadId, namespaces: Set([Namespaces.Message.Cloud])) else {
        return nil
    }
    if top.id.id <= mark {
        return 0
    }
    let range: ClosedRange<Int32> = (mark + 1) ... top.id.id
    if !transaction.getHoles(peerId: peerId, threadId: threadId, namespace: Namespaces.Message.Cloud, space: .everywhere, in: range).isEmpty {
        return nil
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

/// A thread's stored messages, newest first.
private func tghubThreadMessages(transaction: Transaction, peerId: PeerId, threadId: Int64, limit: Int) -> [Message] {
    return transaction.getMessagesWithThreadId(peerId: peerId, namespace: Namespaces.Message.Cloud, threadId: threadId, from: MessageIndex.upperBound(peerId: peerId, namespace: Namespaces.Message.Cloud), includeFrom: true, to: MessageIndex.lowerBound(peerId: peerId, namespace: Namespaces.Message.Cloud), limit: limit)
}

/// What the mark hides in a forum topic now. Nil when it hides nothing.
private func tghubHiddenThreadReadCount(transaction: Transaction, peerId: PeerId, threadId: Int64, mark: Int32) -> TGHubHiddenReadCount? {
    guard let data = transaction.getMessageHistoryThreadInfo(peerId: peerId, threadId: threadId)?.data.get(MessageHistoryThreadData.self) else {
        return nil
    }
    let combinedState = CombinedPeerReadState(states: [(Namespaces.Message.Cloud, .idBased(maxIncomingReadId: data.maxIncomingReadId, maxOutgoingReadId: data.maxOutgoingReadId, maxKnownId: data.maxKnownMessageId, count: data.incomingUnreadCount, markedUnread: data.isMarkedUnread))])
    var serverCount: Int32 = 0
    var hiddenCount: Int32 = 0
    guard let state = tghubApplyHiddenRead(combinedState, mark: mark, hiddenCount: { count in
        serverCount = count
        let visibleCount = tghubThreadVisibleUnreadCount(transaction: transaction, peerId: peerId, threadId: threadId, mark: mark) ?? count
        hiddenCount = count - min(count, visibleCount)
        return hiddenCount
    }) else {
        return nil
    }
    return TGHubHiddenReadCount(maxIncomingReadId: data.maxIncomingReadId, serverCount: serverCount, hiddenCount: hiddenCount, state: state)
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

private func tghubComputeHiddenRead(transaction: Transaction, marks: TGHubReadMarks, seedConfiguration: SeedConfiguration) -> TGHubHiddenReadState {
    var peers: [PeerId: TGHubHiddenReadPeer] = [:]
    var threads: [TGHubReadMarkKey: TGHubHiddenReadPeer] = [:]
    var commentMarks: [MessageId: Int32] = [:]
    let globalSettings = transaction.getGlobalNotificationSettings()
    let summaryTags = seedConfiguration.peerSummaryCounterTags

    // The chats. A forum's own mark means nothing: its topics' do.
    for peerId in marks.chatPeerIds {
        guard let mark = marks.mark(peerId: peerId, threadId: nil), let peer = transaction.getPeer(peerId) else {
            continue
        }
        if tghubReadsByTopic(transaction: transaction, peer: peer) {
            continue
        }
        let count = tghubHiddenReadCount(transaction: transaction, peer: peer, mark: mark)
        let mentions = tghubCounterHiddenCount(transaction: transaction, peerId: peerId, threadId: nil, kind: .mention, isHidden: { $0 <= mark })
        let reactions = tghubCounterHiddenCount(transaction: transaction, peerId: peerId, threadId: nil, kind: .reaction, isHidden: { $0 <= mark })
        if count == nil && mentions.hidden == 0 && reactions.hidden == 0 {
            continue
        }
        peers[peerId] = TGHubHiddenReadPeer(
            mark: mark,
            maxIncomingReadId: count?.maxIncomingReadId ?? 0,
            serverCount: count?.serverCount ?? 0,
            hiddenCount: count?.hiddenCount ?? 0,
            groupId: transaction.getPeerChatListIndex(peerId)?.0,
            summaryTags: summaryTags(peer, transaction.isPeerContact(peerId: peerId)),
            isRemovedFromTotalUnreadCount: resolvedIsRemovedFromTotalUnreadCount(globalSettings: globalSettings, peer: peer, peerSettings: transaction.getPeerNotificationSettings(id: peerId)),
            mentionCount: mentions.count,
            hiddenMentionCount: mentions.hidden,
            reactionCount: reactions.count,
            hiddenReactionCount: reactions.hidden
        )
    }

    // The forum topics and the comment threads.
    var forumPeerIds: [PeerId] = []
    for key in marks.keys {
        guard let threadId = key.threadId, let mark = marks.marks[key], let peer = transaction.getPeer(key.peerId) else {
            continue
        }
        if let channel = peer as? TelegramChannel, channel.isForumOrMonoForum {
            if !forumPeerIds.contains(key.peerId) {
                forumPeerIds.append(key.peerId)
            }
            let count = tghubHiddenThreadReadCount(transaction: transaction, peerId: key.peerId, threadId: threadId, mark: mark)
            let mentions = tghubCounterHiddenCount(transaction: transaction, peerId: key.peerId, threadId: threadId, kind: .mention, isHidden: { $0 <= mark })
            let reactions = tghubCounterHiddenCount(transaction: transaction, peerId: key.peerId, threadId: threadId, kind: .reaction, isHidden: { $0 <= mark })
            if count == nil && mentions.hidden == 0 && reactions.hidden == 0 {
                continue
            }
            threads[key] = TGHubHiddenReadPeer(
                mark: mark,
                maxIncomingReadId: count?.maxIncomingReadId ?? 0,
                serverCount: count?.serverCount ?? 0,
                hiddenCount: count?.hiddenCount ?? 0,
                groupId: nil,
                summaryTags: PeerSummaryCounterTags(rawValue: 0),
                isRemovedFromTotalUnreadCount: false,
                visibleUnreadCount: tghubThreadVisibleUnreadCount(transaction: transaction, peerId: key.peerId, threadId: threadId, mark: mark),
                mentionCount: mentions.count,
                hiddenMentionCount: mentions.hidden,
                reactionCount: reactions.count,
                hiddenReactionCount: reactions.hidden
            )
        } else {
            // A reply thread: a channel post's comments or a group's thread.
            threads[key] = TGHubHiddenReadPeer(
                mark: mark,
                maxIncomingReadId: 0,
                serverCount: 0,
                hiddenCount: 0,
                groupId: nil,
                summaryTags: PeerSummaryCounterTags(rawValue: 0),
                isRemovedFromTotalUnreadCount: false,
                visibleUnreadCount: tghubThreadVisibleUnreadCount(transaction: transaction, peerId: key.peerId, threadId: threadId, mark: mark)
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
        guard let peer = transaction.getPeer(peerId), tghubIsThreadBasedPeer(transaction: transaction, seedConfiguration: seedConfiguration, peer: peer) else {
            continue
        }
        var unreadTopicCount = 0
        var visibleTopicCount = 0
        // The row's count has the muted topics too.
        var hiddenTopicCount: Int32 = 0
        for item in transaction.getMessageHistoryThreadIndex(peerId: peerId, limit: 20) {
            guard item.info.summary.totalUnreadCount > 0 else {
                continue
            }
            let isHidden = threads[TGHubReadMarkKey(peerId: peerId, threadId: item.threadId)]?.isFullyHidden == true
            if isHidden {
                hiddenTopicCount += 1
            }
            if item.info.summary.mutedUntil == nil {
                unreadTopicCount += 1
                if !isHidden {
                    visibleTopicCount += 1
                }
            }
        }
        let isFullyHidden = unreadTopicCount > 0 && visibleTopicCount == 0
        // The forum's own counters hold the mentions and reactions of all its topics.
        let isHidden: (MessageId.Id) -> Bool = { id in
            guard let message = transaction.getMessage(MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: id)), let threadId = message.threadId, let mark = marks.mark(peerId: peerId, threadId: threadId) else {
                return false
            }
            return id <= mark
        }
        let mentions = tghubCounterHiddenCount(transaction: transaction, peerId: peerId, threadId: nil, kind: .mention, isHidden: isHidden)
        let reactions = tghubCounterHiddenCount(transaction: transaction, peerId: peerId, threadId: nil, kind: .reaction, isHidden: isHidden)
        if hiddenTopicCount == 0 && mentions.hidden == 0 && reactions.hidden == 0 {
            continue
        }
        var peerMark: Int32 = 0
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
            hiddenTopicCount: hiddenTopicCount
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
    if key.threadId == nil, tghubReadsByTopic(transaction: transaction, peer: peer) {
        // A forum's own key holds the members of all its topics, each hidden by its own topic's mark.
        if !marks.keys.contains(where: { $0.peerId == key.peerId && $0.threadId != nil }) {
            return .notHidden
        }
        let peerId = key.peerId
        isHidden = { id in
            guard let message = transaction.getMessage(MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: id)), let threadId = message.threadId, let mark = marks.mark(peerId: peerId, threadId: threadId) else {
                return false
            }
            return id <= mark
        }
    } else {
        guard let mark = marks.mark(peerId: key.peerId, threadId: key.threadId) else {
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

/// What the UI hides, counted inside a transaction: for the extensions (the widget), which have no running account.
public func tghubHiddenRead(postbox: Postbox, transaction: Transaction) -> TGHubHiddenReadState {
    guard let marks = tghubHeldReadMarks(ghost: transaction.getPreferencesEntry(key: TGHubGhostModeKeys.account), exceptions: transaction.getPreferencesEntry(key: TGHubChatExceptionsKeys.account), marks: transaction.getPreferencesEntry(key: TGHubReadMarksKeys.account)) else {
        return .empty
    }
    return tghubComputeHiddenRead(transaction: transaction, marks: marks, seedConfiguration: postbox.seedConfiguration)
}

/// A chat list group's totals without what "Hide read on my side" hides, read inside a transaction: for the
/// notification service's app badge, which has no running account.
public func tghubVisibleTotalUnreadState(postbox: Postbox, transaction: Transaction, groupId: PeerGroupId) -> ChatListTotalUnreadState {
    let state = transaction.getTotalUnreadState(groupId: groupId)
    return tghubHiddenRead(postbox: postbox, transaction: transaction).totalUnreadState(state, groupId: groupId)
}

/// Raises a mark inside a transaction and drops the marks the server's own read has reached.
private func tghubRecordReadMark(transaction: Transaction, key: TGHubReadMarkKey, id: Int32) {
    var marks = transaction.getPreferencesEntry(key: TGHubReadMarksKeys.account)?.get(TGHubReadMarks.self) ?? TGHubReadMarks()
    if let current = marks.marks[key], current >= id {
        return
    }
    marks.set(key, id: id)
    marks.remove(where: { key, mark in
        if let threadId = key.threadId {
            if let data = transaction.getMessageHistoryThreadInfo(peerId: key.peerId, threadId: threadId)?.data.get(MessageHistoryThreadData.self) {
                return data.maxIncomingReadId >= mark
            }
            return false
        } else {
            if let combinedState = transaction.getCombinedPeerReadState(key.peerId), let cloudState = combinedState.states.first(where: { $0.0 == Namespaces.Message.Cloud }), case let .idBased(maxIncomingReadId, _, _, _, _) = cloudState.1 {
                return maxIncomingReadId >= mark
            }
            if let combinedState = transaction.getCombinedPeerReadState(key.peerId), let secret = tghubSecretChatReadState(combinedState) {
                return secret.maxIncomingReadIndex.timestamp >= mark
            }
            return false
        }
    })
    marks.limit(to: TGHubReadMarks.maxCount)
    transaction.setPreferencesEntry(key: TGHubReadMarksKeys.account, value: PreferencesEntry(marks))
}

/// The read marks of one account and what they hide (`TGHubGhostModeContext.readMarks`).
public final class TGHubReadMarksContext {
    private let postbox: Postbox
    private let accountPeerId: PeerId
    private let currentMarks = Atomic<TGHubReadMarks?>(value: nil)
    private let currentHiddenReadValue = Atomic<TGHubHiddenReadState>(value: .empty)
    private let hiddenReadPromise = ValuePromise<TGHubHiddenReadState>(.empty, ignoreRepeated: true)
    private var marksDisposable: Disposable?
    private var hiddenReadDisposable: Disposable?

    init(postbox: Postbox, accountPeerId: PeerId) {
        self.postbox = postbox
        self.accountPeerId = accountPeerId

        let currentMarks = self.currentMarks
        self.marksDisposable = (postbox.preferencesView(keys: [TGHubReadMarksKeys.account])
        |> map { view -> TGHubReadMarks in
            return view.values[TGHubReadMarksKeys.account]?.get(TGHubReadMarks.self) ?? TGHubReadMarks()
        }).start(next: { marks in
            let _ = currentMarks.swap(marks)
        })

        let currentHiddenReadValue = self.currentHiddenReadValue
        let hiddenReadPromise = self.hiddenReadPromise
        let seedConfiguration = postbox.seedConfiguration
        let hiddenRead: Signal<TGHubHiddenReadState, NoError> = postbox.preferencesView(keys: [TGHubGhostModeKeys.account, TGHubChatExceptionsKeys.account, TGHubReadMarksKeys.account])
        |> map { view -> TGHubReadMarks? in
            return tghubHeldReadMarks(ghost: view.values[TGHubGhostModeKeys.account], exceptions: view.values[TGHubChatExceptionsKeys.account], marks: view.values[TGHubReadMarksKeys.account])
        }
        |> distinctUntilChanged
        |> mapToSignal { marks -> Signal<TGHubHiddenReadState, NoError> in
            guard let marks else {
                return .single(.empty)
            }
            let peerIds = marks.chatPeerIds
            let threadKeys = marks.keys.filter { $0.threadId != nil }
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
            // change.
            var unreadCountItems: [UnreadMessageCountsItem] = []
            for peerId in peerIds {
                unreadCountItems.append(UnreadMessageCountsItem.peer(id: peerId, handleThreads: false))
            }
            for peerId in threadPeerIds {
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
            return postbox.combinedView(keys: keys)
            |> mapToSignal { _ -> Signal<TGHubHiddenReadState, NoError> in
                return postbox.transaction { transaction -> TGHubHiddenReadState in
                    return tghubComputeHiddenRead(transaction: transaction, marks: marks, seedConfiguration: seedConfiguration)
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

    /// What the UI hides now; empty (the real state) while no chat's reads are held back.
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
    /// (`chatHistoryMaxVisibleReadIndex`), secret chats go by date.
    private func liveIndex(_ index: MessageIndex, threadId: Int64?, transaction: Transaction) -> MessageIndex? {
        let peerId = index.id.peerId
        if index.id.namespace != Namespaces.Message.TGHubDeleted || peerId.namespace == Namespaces.Peer.SecretChat {
            return index
        }
        guard threadId == nil, let id = tghubCloudId(ofCopy: index.id), let live = transaction.messageIdsInRange(peerId: peerId, namespace: Namespaces.Message.Cloud, range: 1 ... id, limit: 1, fromUpperBound: true).first else {
            return nil
        }
        return transaction.getMessage(live)?.index
    }

    /// Marks the message at `index` (and what is above it) as seen: an automatic read of it was held back.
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
        if let current = self.currentMarks.with({ $0?.marks[mark.key] }), current >= mark.id {
            return
        }
        let _ = self.postbox.transaction({ transaction -> Void in
            tghubRecordReadMark(transaction: transaction, key: mark.key, id: mark.id)
        }).start()
    }

    /// `record(index:threadId:)` inside a running transaction.
    func record(transaction: Transaction, index: MessageIndex, threadId: Int64?) {
        guard let live = self.liveIndex(index, threadId: threadId, transaction: transaction), let mark = self.mark(index: live, threadId: threadId) else {
            return
        }
        tghubRecordReadMark(transaction: transaction, key: mark.key, id: mark.id)
    }

    /// Where a chat's history opens while the mark hides some of its unread messages, with the read state to draw it
    /// with. Nil when nothing is hidden: the history opens as upstream's.
    public func historyAnchor(peerId: PeerId) -> Signal<TGHubHiddenReadHistoryAnchor?, NoError> {
        return self.postbox.transaction(userInteractive: true, { transaction -> TGHubHiddenReadHistoryAnchor? in
            // Upstream opens at the unread messages only for a chat in the chat list.
            guard transaction.getPeerChatListIndex(peerId) != nil else {
                return nil
            }
            guard let mark = tghubHeldReadMarks(ghost: transaction.getPreferencesEntry(key: TGHubGhostModeKeys.account), exceptions: transaction.getPreferencesEntry(key: TGHubChatExceptionsKeys.account), marks: transaction.getPreferencesEntry(key: TGHubReadMarksKeys.account))?.mark(peerId: peerId, threadId: nil) else {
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

    /// Where a forum topic's history opens while the mark hides some of its unread messages, with the read state to draw
    /// it with. Nil when nothing is hidden: the history opens as upstream's.
    public func historyAnchor(peerId: PeerId, threadId: Int64) -> Signal<TGHubHiddenReadHistoryAnchor?, NoError> {
        return self.postbox.transaction(userInteractive: true, { transaction -> TGHubHiddenReadHistoryAnchor? in
            guard let mark = tghubCurrentHeldReadMarks(transaction: transaction)?.mark(peerId: peerId, threadId: threadId) else {
                return nil
            }
            guard let count = tghubHiddenThreadReadCount(transaction: transaction, peerId: peerId, threadId: threadId, mark: mark) else {
                return nil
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
