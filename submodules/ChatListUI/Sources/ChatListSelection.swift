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
    /// TGHub: whether one of the selected can be read only here.
    public var tghubReadHere: Bool = false
}

/// TGHub: "Read only for me" of the selected chats, or topics of a forum.
public func tghubReadHere(context: AccountContext, location: ChatListControllerLocation, peerIds: Set<EnginePeer.Id>, threadIds: Set<Int64>) -> Signal<Never, NoError> {
    if !threadIds.isEmpty, case let .forum(peerId) = location {
        return context.account.tghubReadHere(peerId: peerId, threadIds: Array(threadIds))
    }
    return context.account.tghubReadHere(peerIds: Array(peerIds))
}

/// TGHub: its icon in the selection toolbar, nil where it is not offered.
public func tghubReadHereToolbarAction(options: ChatListSelectionOptions, strings: PresentationStrings) -> ToolbarAction? {
    if !options.tghubReadHere {
        return nil
    }
    return ToolbarAction(title: TGHubStrings(languageCode: strings.baseLanguageCode).readOnlyForMe, isEnabled: true)
}

public func chatListSelectionOptions(context: AccountContext, peerIds: Set<EnginePeer.Id>, filterId: Int32?) -> Signal<ChatListSelectionOptions, NoError> {
    if peerIds.isEmpty {
        if let filterId = filterId {
            return chatListFilterItems(context: context)
            |> map { filterItems -> ChatListSelectionOptions in
                for (filter, unreadCount, _) in filterItems.1 {
                    if filter.id == filterId {
                        return ChatListSelectionOptions(read: .all(enabled: unreadCount != 0), delete: false)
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
            |> map { readCounters, tghubHiddenRead -> ChatListSelectionOptions in
                var hasUnread = false
                if readCounters.count(for: .raw, in: .chats, with: .all) != 0 || tghubHiddenRead.hasAddedUnread(groupId: .root) {
                    hasUnread = true
                }
                return ChatListSelectionOptions(read: .all(enabled: hasUnread), delete: false)
            }
            |> distinctUntilChanged
        }
    } else {
        // TGHub: in an order of their own, to know whose counters these are.
        let peerIds = Array(peerIds)
        return context.engine.data.subscribe(EngineDataList(
            peerIds.map(TelegramEngine.EngineData.Item.Messages.PeerReadCounters.init)
        ))
        |> map { readCounters -> ChatListSelectionOptions in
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
            let tghubReadHere = zip(peerIds, readCounters).contains(where: { context.account.tghubCanReadHere(peerId: $0.0, readCounters: $0.1) })
            return ChatListSelectionOptions(read: .selective(enabled: hasUnread), delete: true, tghubReadHere: tghubReadHere)
        }
        |> distinctUntilChanged
    }
}


public func forumSelectionOptions(context: AccountContext, peerId: EnginePeer.Id, threadIds: Set<Int64>) -> Signal<ChatListSelectionOptions, NoError> {
    let threadIds = Array(threadIds)
    return context.engine.data.get(
        TelegramEngine.EngineData.Item.Peer.Peer(id: peerId),
        EngineDataList(threadIds.map { TelegramEngine.EngineData.Item.Peer.ThreadData(id: peerId, threadId: $0) })
    )
    |> map { peer, threadDatas -> ChatListSelectionOptions in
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
        let tghubReadHere = zip(threadIds, threadDatas).contains(where: { threadId, data in
            return data.flatMap { context.account.tghubCanReadHere(peerId: peerId, threadId: threadId, data: $0) } ?? false
        })
        return ChatListSelectionOptions(read: .selective(enabled: hasUnread), delete: canDelete, tghubReadHere: tghubReadHere)
    }
}
