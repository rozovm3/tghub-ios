import Foundation
import XCTest
import SwiftSignalKit
@testable import Postbox

/// TGHub: the kept copies of deleted messages (`tghubKeptMessagesNamespace`) in the chat list and in a chat.
final class TGHubKeptMessagesTests: XCTestCase {
    private var fixture: PostboxFixture!
    private let chatId = MessageHistoryTableFixture.peerId(960)

    override func setUp() {
        super.setUp()
        self.fixture = PostboxFixture(name: "TGHubKeptMessagesTests")
        self.fixture.transaction { transaction in
            transaction.updatePeersInternal([FixturePeer(id: self.chatId, title: "Chat")], update: { _, updated in updated })
            transaction.updatePeerChatListInclusion(self.chatId, inclusion: .ifHasMessagesOrOneOf(groupId: .root, pinningIndex: nil, minTimestamp: nil))
            let _ = transaction.addMessages([5, 6, 7, 8].map { self.message($0, namespace: PostboxFixture.messageNamespace) }, location: .Random)
            transaction.removeHole(peerId: self.chatId, threadId: nil, namespace: PostboxFixture.messageNamespace, space: .everywhere, range: 1 ... (Int32.max - 1))
        }
    }

    override func tearDown() {
        self.fixture.close()
        self.fixture = nil
        super.tearDown()
    }

    /// All messages are of one second.
    private func message(_ id: Int32, namespace: MessageId.Namespace) -> StoreMessage {
        return MessageHistoryTableFixture.storeMessage(id: MessageId(peerId: self.chatId, namespace: namespace, id: id), timestamp: 1000, text: "m\(id)", flags: [.Incoming])
    }

    /// Deletes a message and keeps its copy, as the message history does.
    private func deleteKeepingCopy(_ id: Int32) {
        self.fixture.transaction { transaction in
            transaction.deleteMessages([MessageId(peerId: self.chatId, namespace: PostboxFixture.messageNamespace, id: id)], forEachMedia: nil)
            let _ = transaction.addMessages([self.message(id, namespace: tghubKeptMessagesNamespace)], location: .Random)
        }
    }

    private func rowMessageId() -> MessageId? {
        let recorder = self.fixture.observe(self.fixture.postbox.tailChatListView(groupId: .root, count: 10, summaryComponents: ChatListEntrySummaryComponents()) |> map { $0.0 })
        for entry in recorder.waitForValues(count: 1).last?.entries ?? [] {
            if case let .MessageEntry(data) = entry, data.index.messageIndex.id.peerId == self.chatId {
                return data.index.messageIndex.id
            }
        }
        return nil
    }

    /// The copy of the last message stays in the chat's row, also after the next launch, until a newer message comes.
    func testTheRowShowsTheCopyOfTheLastMessage() {
        self.deleteKeepingCopy(8)
        let copyId = MessageId(peerId: self.chatId, namespace: tghubKeptMessagesNamespace, id: 8)
        XCTAssertEqual(self.rowMessageId(), copyId)
        self.fixture.reopen()
        XCTAssertEqual(self.rowMessageId(), copyId)
        self.fixture.transaction { transaction in
            let _ = transaction.addMessages([self.message(9, namespace: PostboxFixture.messageNamespace)], location: .UpperHistoryBlock)
        }
        XCTAssertEqual(self.rowMessageId(), MessageId(peerId: self.chatId, namespace: PostboxFixture.messageNamespace, id: 9))
    }
}
