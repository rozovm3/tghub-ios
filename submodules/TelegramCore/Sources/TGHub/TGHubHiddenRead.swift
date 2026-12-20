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

    /// The chats (not topics or threads) with a mark. A secret chat's mark is a date, not a message id: its read state
    /// is by date (`tghubSecretChatReadState`).
    public var chatPeerIds: [PeerId] {
        return self.order.filter({ $0.threadId == nil }).map(\.peerId)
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

/// What the UI hides for one chat.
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

    /// Everything unread is at or below the mark: the chat shows as read.
    public var isFullyHidden: Bool {
        return self.hiddenCount >= self.serverCount
    }

    /// `combinedState` as the UI shows it: read up to the mark. Nil when nothing changes (the server read reached the
    /// mark, the chat is marked unread by hand, nothing is unread).
    func apply(_ combinedState: CombinedPeerReadState) -> CombinedPeerReadState? {
        return tghubApplyHiddenRead(combinedState, mark: self.mark, hiddenCount: { _ in self.hiddenCount })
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

/// What the UI hides now, for every chat with a mark. Empty while "Hide read on my side" or "Don't read messages" is off.
public struct TGHubHiddenReadState: Equatable {
    public static let empty = TGHubHiddenReadState(peers: [:])

    public let peers: [PeerId: TGHubHiddenReadPeer]

    public init(peers: [PeerId: TGHubHiddenReadPeer]) {
        self.peers = peers
    }

    public var isEmpty: Bool {
        return self.peers.isEmpty
    }

    public func isFullyHidden(peerId: PeerId) -> Bool {
        return self.peers[peerId]?.isFullyHidden ?? false
    }

    /// A chat's unread count as the UI shows it.
    public func unreadCount(peerId: PeerId, count: Int) -> Int {
        guard let peer = self.peers[peerId] else {
            return count
        }
        return max(0, count - Int(peer.hiddenCount))
    }

    /// A chat's unread count as the UI shows it.
    public func unreadCount(peerId: PeerId, count: Int32) -> Int32 {
        guard let peer = self.peers[peerId] else {
            return count
        }
        return max(0, count - peer.hiddenCount)
    }

    /// A chat's read counters as the UI shows them.
    public func readCounters(peerId: PeerId, _ readCounters: EnginePeerReadCounters) -> EnginePeerReadCounters {
        guard let peer = self.peers[peerId], let state = readCounters._asReadCounters(), let updatedState = peer.apply(state) else {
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

    /// A chat list page as the UI shows it: chat rows and the archive row.
    public func chatList(_ list: EngineChatList) -> EngineChatList {
        if self.peers.isEmpty {
            return list
        }
        var changed = false
        let items = list.items.map { item -> EngineChatList.Item in
            guard case let .chatList(peerId) = item.id, let readCounters = item.readCounters else {
                return item
            }
            let updatedReadCounters = self.readCounters(peerId: peerId, readCounters)
            if updatedReadCounters == readCounters {
                return item
            }
            changed = true
            return item.tghubWithReadCounters(updatedReadCounters)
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
    func tghubWithReadCounters(_ readCounters: EnginePeerReadCounters) -> EngineChatList.Item {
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
            hasUnseenMentions: self.hasUnseenMentions,
            hasUnseenReactions: self.hasUnseenReactions,
            hasUnseenPollVotes: self.hasUnseenPollVotes,
            forumTopicData: self.forumTopicData,
            topForumTopicItems: self.topForumTopicItems,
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

/// What the mark hides in a chat now. Nil when it hides nothing. Forums and monoforums are left alone (their rows count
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
    if let channel = peer as? TelegramChannel, channel.isForumOrMonoForum {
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

private func tghubComputeHiddenRead(transaction: Transaction, marks: TGHubReadMarks, summaryTags: (Peer, Bool) -> PeerSummaryCounterTags) -> TGHubHiddenReadState {
    var peers: [PeerId: TGHubHiddenReadPeer] = [:]
    let globalSettings = transaction.getGlobalNotificationSettings()
    for peerId in marks.chatPeerIds {
        guard let mark = marks.mark(peerId: peerId, threadId: nil), let peer = transaction.getPeer(peerId), let count = tghubHiddenReadCount(transaction: transaction, peer: peer, mark: mark) else {
            continue
        }
        peers[peerId] = TGHubHiddenReadPeer(
            mark: mark,
            maxIncomingReadId: count.maxIncomingReadId,
            serverCount: count.serverCount,
            hiddenCount: count.hiddenCount,
            groupId: transaction.getPeerChatListIndex(peerId)?.0,
            summaryTags: summaryTags(peer, transaction.isPeerContact(peerId: peerId)),
            isRemovedFromTotalUnreadCount: resolvedIsRemovedFromTotalUnreadCount(globalSettings: globalSettings, peer: peer, peerSettings: transaction.getPeerNotificationSettings(id: peerId))
        )
    }
    return TGHubHiddenReadState(peers: peers)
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

/// A chat list group's totals without what "Hide read on my side" hides, read inside a transaction: for the
/// notification service's app badge, which has no running account.
public func tghubVisibleTotalUnreadState(postbox: Postbox, transaction: Transaction, groupId: PeerGroupId) -> ChatListTotalUnreadState {
    let state = transaction.getTotalUnreadState(groupId: groupId)
    guard let marks = tghubHeldReadMarks(ghost: transaction.getPreferencesEntry(key: TGHubGhostModeKeys.account), exceptions: transaction.getPreferencesEntry(key: TGHubChatExceptionsKeys.account), marks: transaction.getPreferencesEntry(key: TGHubReadMarksKeys.account)) else {
        return state
    }
    return tghubComputeHiddenRead(transaction: transaction, marks: marks, summaryTags: postbox.seedConfiguration.peerSummaryCounterTags).totalUnreadState(state, groupId: groupId)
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
        let summaryTags = postbox.seedConfiguration.peerSummaryCounterTags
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
            if peerIds.isEmpty {
                return .single(.empty)
            }
            // Recounted whenever one of these chats' read state or count, its notification settings or the global
            // ones change.
            let keys: [PostboxViewKey] = [
                .unreadCounts(items: peerIds.map { UnreadMessageCountsItem.peer(id: $0, handleThreads: false) }),
                .peerNotificationSettings(peerIds: Set(peerIds)),
                .preferences(keys: Set([PreferencesKeys.globalNotifications]))
            ]
            return postbox.combinedView(keys: keys)
            |> mapToSignal { _ -> Signal<TGHubHiddenReadState, NoError> in
                return postbox.transaction { transaction -> TGHubHiddenReadState in
                    return tghubComputeHiddenRead(transaction: transaction, marks: marks, summaryTags: summaryTags)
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

    /// Marks the message at `index` (and what is above it) as seen: an automatic read of it was held back.
    func record(index: MessageIndex, threadId: Int64?) {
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
        guard let mark = self.mark(index: index, threadId: threadId) else {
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
}
