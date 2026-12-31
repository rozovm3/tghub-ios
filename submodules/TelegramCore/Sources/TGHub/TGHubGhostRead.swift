import Foundation
import Postbox
import SwiftSignalKit

public extension Account {
    /// TGHub Ghost Mode, reading: whether an automatic read up to `messageIndex` is held back. When it is,
    /// the notifications already shown for the chat are dismissed as a read would dismiss them.
    /// `threadId`: the topic or comment thread the read was for, nil for the whole chat.
    func tghubHoldsAutomaticRead(messageIndex: MessageIndex, threadId: Int64? = nil) -> Bool {
        guard self.tghubGhostMode.hidesAutomaticRead(peerId: messageIndex.id.peerId) else {
            return false
        }
        // Of a topic only its own notifications go, by its mark (`tghubClearSeenNotifications`): this goes by the chat.
        if threadId == nil {
            self.stateManager.notifyAppliedIncomingReadMessages([messageIndex.id])
        }
        // TGHub: v1.1, the message the read would have reached is marked as seen ("Hide read on my side").
        self.tghubGhostMode.readMarks.record(index: messageIndex, threadId: threadId)
        return true
    }

    /// `AccountStateManager.notificationMessages` without what was already seen while reads were held back, here or on
    /// another device with Sync: the server still has it unread, so messages fetched later would sound once more.
    var tghubNotificationMessages: Signal<[([Message], PeerGroupId, Bool, MessageHistoryThreadData?)], NoError> {
        let readMarks: TGHubReadMarksContext = self.tghubGhostMode.readMarks
        return self.stateManager.notificationMessages
        |> map { messageList -> [([Message], PeerGroupId, Bool, MessageHistoryThreadData?)] in
            let marks = readMarks.currentStoredMarks
            return messageList.filter { item in
                return !item.0.allSatisfy({ marks.isSeen($0) })
            }
        }
    }
}

public extension TelegramEngine.Messages {
    /// "Mark as read" of Siri, which iOS may also ask for by itself once it has read messages aloud: held back where automatic
    /// reads are, and then false, as nothing was read. No mark of our own either: this runs in an extension, and the app, which
    /// keeps the marks in memory, would not see it and would write over it.
    func tghubReadFromSiri(messageId: EngineMessage.Id) -> Signal<Bool, NoError> {
        let account = self.account
        return account.postbox.transaction { transaction -> Bool in
            // The extension may have been started before the settings were changed in the app.
            let holdsReads = tghubHoldsReads(ghost: transaction.tghubStoredPreferencesEntry(key: TGHubGhostModeKeys.account), exceptions: transaction.tghubStoredPreferencesEntry(key: TGHubChatExceptionsKeys.account))
            return holdsReads(messageId.peerId)
        }
        |> mapToSignal { isHeld -> Signal<Bool, NoError> in
            if isHeld {
                return .single(false)
            }
            return _internal_applyMaxReadMessageIdInteractively(postbox: account.postbox, stateManager: account.stateManager, messageId: messageId)
        }
    }

    /// The read that goes with a reply from a notification: held back where automatic reads are. With "Read on interaction"
    /// the reply reads the chat up to its newest message here; the one replied to may not have come yet, so it is read as well,
    /// but not in a chat with topics, where this read would reach the other topics.
    func tghubReadBeforeReply(messageId: EngineMessage.Id) -> Signal<Never, NoError> {
        let account = self.account
        return account.postbox.transaction { transaction -> Bool in
            guard tghubHoldsReads(transaction: transaction, peerId: messageId.peerId) else {
                return false
            }
            return !tghubReadsAfterAction(account: account, peerId: messageId.peerId) || (transaction.getPeer(messageId.peerId)?.isForumOrMonoForum ?? true)
        }
        |> mapToSignal { isHeld -> Signal<Bool, NoError> in
            if isHeld {
                return .complete()
            }
            return _internal_applyMaxReadMessageIdInteractively(postbox: account.postbox, stateManager: account.stateManager, messageId: messageId)
        }
        |> ignoreValues
    }
}
