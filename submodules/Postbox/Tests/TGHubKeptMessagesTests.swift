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

    private func ids(_ view: MessageHistoryView?) -> [Int32] {
        return view?.entries.map { $0.message.id.id } ?? []
    }

    private func observeHistory(anchor: HistoryViewInputAnchor) -> PostboxFixture.Recorder<MessageHistoryView> {
        return self.fixture.observe(self.fixture.postbox.aroundMessageHistoryViewForLocation(.peer(peerId: self.chatId, threadId: nil), anchor: anchor, ignoreMessagesInTimestampRange: nil, ignoreMessageIds: [], count: 20, fixedCombinedReadStates: nil, topTaggedMessageIdNamespaces: [], tag: nil, appendMessagesFromTheSameGroup: false, namespaces: .all, orderStatistics: []) |> map { $0.0 })
    }

    /// The copies of a second stand where the messages were: in a chat that is open while they come, and wherever it is
    /// opened after.
    func testCopiesOfOneSecondStandWhereTheMessagesWere() {
        let open = self.observeHistory(anchor: .upperBound)
        let _ = open.waitForValues(count: 1)
        for id in [7, 6] as [Int32] {
            self.deleteKeepingCopy(id)
            self.fixture.queue.sync {
            }
            XCTAssertEqual(self.ids(open.values.last), [5, 6, 7, 8])
            for anchorId in 5 ... 8 as ClosedRange<Int32> {
                let anchor = MessageIndex(id: MessageId(peerId: self.chatId, namespace: PostboxFixture.messageNamespace, id: anchorId), timestamp: 1000)
                XCTAssertEqual(self.ids(self.observeHistory(anchor: .index(anchor)).waitForValues(count: 1).last), [5, 6, 7, 8], "opened at \(anchorId)")
            }
        }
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
