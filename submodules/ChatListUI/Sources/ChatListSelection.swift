import Foundation
import UIKit
import SwiftSignalKit
import TelegramCore
import Display
import TelegramPresentationData
import AccountContext

public enum ChatListSelectionReadOption: Equatable {
    case all(enabled: Bool)
    case selective(enabled: Bool)
}

public struct ChatListSelectionOptions: Equatable {
    public let read: ChatListSelectionReadOption
    public let delete: Bool
    /// TGHub: what of the selected can be read only here.
    public var tghubReadHere = TGHubReadHereOffer()
}

/// TGHub: "Read only for me" of a selection, as the toolbar offers it.
public struct TGHubReadHereOffer: Hashable {
    /// Those selected that show something unread, with what is known of them.
    var targets: [TGHubReadHereTarget] = []
    /// The selection it is of.
    var peerIds: Set<EnginePeer.Id> = Set()
    var threadIds: Set<Int64> = Set()
    /// Nothing is selected: it is of all chats of the list or folder, and `targets` is only one of them.
    var isAll: Bool = false
}

/// TGHub: "Read only for me" of the selected chats, or topics of a forum, or of all chats, as the toolbar on screen offers it.
/// `filterId`: the folder on screen.
public func tghubReadHere(context: AccountContext, toolbar: Toolbar?, peerIds: Set<EnginePeer.Id>, threadIds: Set<Int64>, filterId: Int32?) -> Signal<Never, NoError> {
    guard let offer = toolbar?.tghubReadHereTargets?.base as? TGHubReadHereOffer else {
        return .complete()
    }
    // The selection, or the folder, may have changed since: the toolbar follows a moment later.
    if offer.isAll && peerIds.isEmpty && threadIds.isEmpty {
        // As of now: not every new message in the list would have changed the offer.
        return tghubReadAllHereTargets(context: context, groupId: .root, filterId: filterId)
        |> mapToSignal { context.account.tghubReadHere($0, keepsOtherMarks: true) }
    }
    if let first = offer.targets.first, first.threadId != nil {
        let targets = offer.targets.filter { $0.threadId.flatMap({ threadIds.contains($0) }) ?? false }
        let addedIds = Array(threadIds.subtracting(offer.threadIds))
        return context.account.tghubReadHereTargets(peerId: first.peerId, threadIds: addedIds)
        |> mapToSignal { context.account.tghubReadHere(targets + $0) }
    }
    let targets = offer.targets.filter { peerIds.contains($0.peerId) }
    let addedIds = Array(peerIds.subtracting(offer.peerIds).subtracting(targets.map { $0.peerId }))
    return context.account.tghubReadHereTargets(peerIds: addedIds)
    |> mapToSignal { context.account.tghubReadHere(targets + $0) }
}

/// TGHub: its icon in the selection toolbar, nil where it is not offered.
public func tghubReadHereToolbarAction(options: ChatListSelectionOptions, strings: PresentationStrings) -> ToolbarAction? {
    if options.tghubReadHere.targets.isEmpty {
        return nil
    }
    let tghubStrings = TGHubStrings(languageCode: strings.baseLanguageCode)
    return ToolbarAction(title: options.tghubReadHere.isAll ? tghubStrings.readAllOnlyForMe : tghubStrings.readOnlyForMe, isEnabled: true)
}

public func chatListSelectionOptions(context: AccountContext, tghubGroupId: EngineChatList.Group, peerIds: Set<EnginePeer.Id>, filterId: Int32?) -> Signal<ChatListSelectionOptions, NoError> {
    if peerIds.isEmpty {
        if let filterId = filterId {
            return chatListFilterItems(context: context)
            |> mapToSignal { filterItems -> Signal<((Int, [(ChatListFilter, Int, Bool)]), Bool, [TGHubReadHereTarget]), NoError> in
                // TGHub: what only shows as read is for "Read All" too; and what "Read All only for me" would mark.
                return combineLatest(
                    tghubFolderHasHiddenUnread(context: context, filterId: filterId),
                    tghubReadAllHereTargets(context: context, groupId: .root, filterId: filterId, onlyFirst: true)
                )
                |> map { (filterItems, $0, $1) }
            }
            |> map { filterItems, tghubHasHiddenUnread, tghubTargets -> ChatListSelectionOptions in
                for (filter, unreadCount, _) in filterItems.1 {
                    if filter.id == filterId {
                        return ChatListSelectionOptions(read: .all(enabled: unreadCount != 0 || tghubHasHiddenUnread), delete: false, tghubReadHere: TGHubReadHereOffer(targets: tghubTargets, isAll: true))
                    }
                }
                return ChatListSelectionOptions(read: .all(enabled: false), delete: false)
            }
            |> distinctUntilChanged
        } else {
            // TGHub: also what only we have as unread.
            return combineLatest(
                context.engine.data.subscribe(TelegramEngine.EngineData.Item.Messages.TotalReadCounters()),
                context.account.tghubGhostMode.readMarks.hiddenRead
            )
            |> mapToSignal { readCounters, tghubHiddenRead -> Signal<(EngineTotalReadCounters, TGHubHiddenReadState, [TGHubReadHereTarget]), NoError> in
                // The toolbar of the archive has no "Read All".
                let targets: Signal<[TGHubReadHereTarget], NoError> = tghubGroupId == .root ? tghubReadAllHereTargets(context: context, groupId: .root, filterId: nil, onlyFirst: true) : .single([])
                return targets
                |> map { (readCounters, tghubHiddenRead, $0) }
            }
            |> map { readCounters, tghubHiddenRead, tghubTargets -> ChatListSelectionOptions in
                var hasUnread = false
                if readCounters.count(for: .raw, in: .chats, with: .all) != 0 || tghubHiddenRead.hasAddedUnread(groupId: .root) {
                    hasUnread = true
                }
                return ChatListSelectionOptions(read: .all(enabled: hasUnread), delete: false, tghubReadHere: TGHubReadHereOffer(targets: tghubTargets, isAll: true))
            }
            |> distinctUntilChanged
        }
    } else {
        // TGHub: in an order of their own, to know whose counters these are.
        let peerIds = Array(peerIds)
        let counters = context.engine.data.subscribe(EngineDataList(
            peerIds.map(TelegramEngine.EngineData.Item.Messages.PeerReadCounters.init)
        ))
        // TGHub: the counters of a chat that counts its topics stay as they are when one more message comes in an unread topic.
        let tghubNews: Signal<[EngineMessage?], NoError>
        if peerIds.contains(where: { context.account.tghubGhostMode.hidesAutomaticRead(peerId: $0) }) {
            tghubNews = context.engine.data.subscribe(EngineDataList(
                peerIds.map(TelegramEngine.EngineData.Item.Messages.TopMessage.init)
            ))
        } else {
            tghubNews = .single([])
        }
        return combineLatest(counters, tghubNews)
        |> mapToSignal { readCounters, _ -> Signal<([EnginePeerReadCounters], [TGHubReadHereTarget]), NoError> in
            return context.account.tghubReadHereTargets(peerIds: peerIds)
            |> map { (readCounters, $0) }
        }
        |> map { readCounters, tghubTargets -> ChatListSelectionOptions in
            var hasUnread = false
            for counters in readCounters {
                if counters.isUnread {
                    hasUnread = true
                    break
                }
            }
            // TGHub: also what only we have as unread.
            if !hasUnread {
                let tghubHiddenRead = context.account.tghubGhostMode.readMarks.currentHiddenRead
                hasUnread = peerIds.contains(where: { tghubHiddenRead.isUnread(peerId: $0, isUnread: false) || tghubHiddenRead.hasAddedUnread(peerId: $0) })
            }
            let tghubPeerIds = Set(zip(peerIds, readCounters).filter({ context.account.tghubCanReadHere(peerId: $0.0, readCounters: $0.1) }).map({ $0.0 }))
            let tghubReadHere = TGHubReadHereOffer(targets: tghubTargets.filter({ tghubPeerIds.contains($0.peerId) }), peerIds: Set(peerIds))
            return ChatListSelectionOptions(read: .selective(enabled: hasUnread), delete: true, tghubReadHere: tghubReadHere)
        }
        |> distinctUntilChanged
    }
}


public func forumSelectionOptions(context: AccountContext, peerId: EnginePeer.Id, threadIds: Set<Int64>) -> Signal<ChatListSelectionOptions, NoError> {
    let threadIds = Array(threadIds)
    let selectionData = context.engine.data.get(
        TelegramEngine.EngineData.Item.Peer.Peer(id: peerId),
        EngineDataList(threadIds.map { TelegramEngine.EngineData.Item.Peer.ThreadData(id: peerId, threadId: $0) })
    )
    // TGHub: with what "Read only for me" would mark, also when more messages come: a topic that was never read may not count them.
    let tghubReadHereTargets: Signal<([MessageHistoryThreadData?], [TGHubReadHereTarget]), NoError>
    if context.account.tghubGhostMode.hidesAutomaticRead(peerId: peerId) {
        tghubReadHereTargets = context.engine.data.subscribe(
            EngineDataList(threadIds.map { TelegramEngine.EngineData.Item.Peer.ThreadData(id: peerId, threadId: $0) }),
            TelegramEngine.EngineData.Item.Messages.TopMessage(id: peerId)
        )
        |> mapToSignal { threadDatas, _ -> Signal<([MessageHistoryThreadData?], [TGHubReadHereTarget]), NoError> in
            return context.account.tghubReadHereTargets(peerId: peerId, threadIds: threadIds)
            |> map { (threadDatas, $0) }
        }
    } else {
        tghubReadHereTargets = .single(([], []))
    }
    return combineLatest(selectionData, tghubReadHereTargets)
    |> map { selectionData, tghubData -> ChatListSelectionOptions in
        let (peer, currentThreadDatas) = selectionData
        let (tghubThreadDatas, tghubTargets) = tghubData
        let threadDatas = tghubThreadDatas.isEmpty ? currentThreadDatas : tghubThreadDatas
        guard !threadIds.isEmpty else {
            return ChatListSelectionOptions(read: .selective(enabled: false), delete: false)
        }
        var canDelete: Bool
        if case let .channel(channel) = peer {
            canDelete = !threadIds.contains(1) && channel.hasPermission(.deleteAllMessages)
        } else if case let .user(user) = peer, let botInfo = user.botInfo, botInfo.flags.contains(.hasForum) {
            // A bot's threads are the user's own.
            canDelete = true
        } else {
            return ChatListSelectionOptions(read: .selective(enabled: false), delete: false)
        }
        
        var hasUnread = false
        for thread in threadDatas {
            guard let thread = thread else {
                continue
            }
            if thread.incomingUnreadCount > 0 {
                hasUnread = true
                break
            }
        }
        // TGHub: also what only we have as unread.
        if !hasUnread {
            let tghubHiddenRead = context.account.tghubGhostMode.readMarks.currentHiddenRead
            hasUnread = threadIds.contains(where: { tghubHiddenRead.unreadCount(peerId: peerId, threadId: $0, count: 0) != 0 })
        }
        var tghubThreadIds = Set<Int64>()
        for (threadId, data) in zip(threadIds, threadDatas) {
            if let data, context.account.tghubCanReadHere(peerId: peerId, threadId: threadId, data: data) {
                tghubThreadIds.insert(threadId)
            }
        }
        let tghubReadHere = TGHubReadHereOffer(targets: tghubTargets.filter({ $0.threadId.flatMap({ tghubThreadIds.contains($0) }) ?? false }), threadIds: Set(threadIds))
        return ChatListSelectionOptions(read: .selective(enabled: hasUnread), delete: canDelete, tghubReadHere: tghubReadHere)
    }
}
