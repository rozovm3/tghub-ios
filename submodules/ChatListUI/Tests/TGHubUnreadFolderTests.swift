import XCTest
import TelegramCore
@testable import ChatListUI

// A folder without read chats also has the chats that are unread by TGHub's own count alone.
final class TGHubUnreadFolderTests: XCTestCase {
    private let accountPeerId = EnginePeer.Id(namespace: Namespaces.Peer.CloudUser, id: EnginePeer.Id.Id._internalFromInt64Value(1))
    private let chatId = EnginePeer.Id(namespace: Namespaces.Peer.CloudUser, id: EnginePeer.Id.Id._internalFromInt64Value(2))

    private func shows(categories: ChatListFilterPeerCategories, unreadPeerIds: Set<EnginePeer.Id>, isUnread: Bool) -> Bool {
        let data = ChatListFilterData(isShared: false, hasSharedLinks: false, categories: categories, excludeMuted: false, excludeRead: true, excludeArchived: false, includePeers: ChatListFilterIncludePeers(), excludePeers: [], color: nil)
        let peer = EnginePeer(TelegramUser(id: self.chatId, accessHash: nil, firstName: "U", lastName: nil, username: nil, phone: nil, photo: [], botInfo: nil, restrictionInfo: nil, flags: [], emojiStatus: nil, usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, subscriberCount: nil, verificationIconFileId: nil))
        let predicate = tghubChatListFilterPredicate(base: chatListFilterPredicate(filter: data, accountPeerId: self.accountPeerId), unreadPeerIds: unreadPeerIds)
        return predicate.includes(peer: peer._asPeer(), groupId: .root, isRemovedFromTotalUnreadCount: false, isUnread: isUnread, isContact: true, messageCounterResult: nil)
    }

    func testAChatEntersAndLeavesWithOurOwnCount() {
        XCTAssertTrue(self.shows(categories: [.contacts], unreadPeerIds: [self.chatId], isUnread: false))
        XCTAssertFalse(self.shows(categories: [.contacts], unreadPeerIds: [], isUnread: false))
        XCTAssertFalse(self.shows(categories: [.contacts], unreadPeerIds: [self.accountPeerId], isUnread: false))
    }

    func testAnUnreadChatStays() {
        XCTAssertTrue(self.shows(categories: [.contacts], unreadPeerIds: [], isUnread: true))
    }

    func testTheChatTypesStillHold() {
        XCTAssertFalse(self.shows(categories: [.groups], unreadPeerIds: [self.chatId], isUnread: false))
    }
}
