import Foundation
internal import TelegramApi
import Postbox
import SwiftSignalKit

// TGHub Ghost Mode v2: what happens around the user's own actions (sending a message, a reaction).
// Behaviour and tests: docs/spec/ghost-mode.md in the TGHub repository.

/// The delay of a message sent as scheduled: 12 s, and with files 12 s plus about 0.7 s a megabyte (7 s at least)
/// for the upload. AyuGram's rule.
private func tghubScheduleDelay(mediaBytes: Int64) -> Int32 {
    if mediaBytes <= 0 {
        return 12
    }
    let megabytes = Double(mediaBytes) / 1024.0 / 1024.0
    return 12 + Int32(max(6.0, ceil(megabytes * 0.7))) + 1
}

private func tghubMediaBytes(_ message: EnqueueMessage) -> Int64? {
    guard case let .message(_, _, _, mediaReference, _, _, _, _, _, _) = message, let media = mediaReference?.media else {
        return nil
    }
    if let file = media as? TelegramMediaFile {
        return file.size ?? 0
    }
    if let image = media as? TelegramMediaImage {
        return image.representations.last?.resource.size ?? 0
    }
    return 0
}

/// Applies "Send without sound" and "Use scheduled messages" to messages about to be stored for sending.
/// Called inside the transaction of `enqueueMessages`, for its ordinary messages only (not a bot's ephemeral ones), and of
/// `resendMessages` (`isResent`).
func tghubTransformOutgoingMessages(transaction: Transaction, account: Account, peerId: PeerId, messages: [(Bool, EnqueueMessage)], isResent: Bool = false) -> [(Bool, EnqueueMessage)] {
    guard let ghostMode = account.tghubGhostMode else {
        return messages
    }
    let settings = ghostMode.current
    let silent = settings.shouldSendWithoutSound
    var schedule = settings.useScheduledMessages && settings.isGhostModeActive
    if peerId.namespace == Namespaces.Peer.SecretChat || peerId == account.peerId {
        schedule = false
    }
    // A quick reply, a paid message: left as the user made them.
    if messages.contains(where: { $0.1.attributes.contains(where: { $0 is OutgoingQuickReplyMessageAttribute || $0 is PaidStarsMessageAttribute }) }) {
        schedule = false
    }
    if !silent && !schedule {
        return messages
    }

    var scheduleTime: Int32?
    if schedule {
        var mediaBytes: Int64 = 0
        for (_, message) in messages {
            mediaBytes += tghubMediaBytes(message) ?? 0
        }
        let hasMedia = messages.contains(where: { tghubMediaBytes($0.1) != nil })
        scheduleTime = account.network.getApproximateRemoteTimestamp() + tghubScheduleDelay(mediaBytes: hasMedia ? max(1, mediaBytes) : 0)
    }

    return messages.map { transformedMedia, message in
        return (transformedMedia, message.withUpdatedAttributes { attributes in
            var attributes = attributes
            if silent && peerId.namespace != Namespaces.Peer.SecretChat {
                if let index = attributes.firstIndex(where: { $0 is NotificationInfoMessageAttribute }), let current = attributes[index] as? NotificationInfoMessageAttribute {
                    attributes[index] = NotificationInfoMessageAttribute(flags: current.flags.union(.muted))
                } else {
                    attributes.append(NotificationInfoMessageAttribute(flags: .muted))
                }
            }
            if let scheduleTime {
                // Already scheduled: left as the user made it, also one that repeats, which keeps its hour. Only one sent again
                // whose time passes before its files are uploaded gets a new time: with the old one the server would send it
                // the moment it comes, and that makes the account online.
                if let index = attributes.firstIndex(where: { $0 is OutgoingScheduleInfoMessageAttribute }), let current = attributes[index] as? OutgoingScheduleInfoMessageAttribute {
                    if !isResent || current.scheduleTime >= scheduleTime || current.repeatPeriod != nil {
                        return attributes
                    }
                    attributes.remove(at: index)
                }
                attributes.append(OutgoingScheduleInfoMessageAttribute(scheduleTime: scheduleTime, repeatPeriod: nil))
            }
            return attributes
        })
    }
}

/// The topic an enqueued message goes to, nil when none.
func tghubThreadId(_ message: EnqueueMessage) -> Int64? {
    switch message {
    case let .message(_, _, _, _, threadId, _, _, _, _, _):
        return threadId
    case let .forward(_, threadId, _, _, _):
        return threadId
    }
}

/// The topic of a notification that names none: "General" in a group with topics. Nil in any other chat.
func tghubUnnamedTopic(transaction: Transaction, peerId: PeerId) -> Int64? {
    guard let channel = transaction.getPeer(peerId) as? TelegramChannel, channel.isForum else {
        return nil
    }
    return 1
}

/// Whether "Read on interaction" reads this chat now.
func tghubReadsAfterAction(account: Account, peerId: PeerId) -> Bool {
    guard let ghostMode = account.tghubGhostMode else {
        return false
    }
    let settings = ghostMode.current
    // A chat set to "never read" is read only by "Read" (docs/spec/chat-exceptions.md).
    return settings.dontReadMessages && settings.readAfterAction && !settings.useScheduledMessages && ghostMode.chatExceptions.current.exception(peerId).read == .default && ghostMode.hidesAutomaticRead(peerId: peerId)
}

/// "Read on interaction": while reads are held back, a message or a reaction sent to a chat reads it up to its
/// newest message, as AyuGram does; in a forum only the topic it went to (`threadId`), as the other platforms do. Off
/// while "Use scheduled messages" is on (the settings screen turns one off when the other is turned on; both may still
/// be on from an older version).
func tghubReadAfterAction(transaction: Transaction, account: Account, peerId: PeerId, threadId: Int64? = nil) {
    guard tghubReadsAfterAction(account: account, peerId: peerId) else {
        return
    }
    if let threadId, let peer = transaction.getPeer(peerId), peer.isForumOrMonoForum {
        _internal_markForumThreadAsReadInteractively(transaction: transaction, network: account.network, viewTracker: account.viewTracker, peerId: peerId, threadId: threadId)
        return
    }
    // A comment thread (or a group's reply thread): only that thread, as "Read" does there, not the whole discussion
    // group (owner's decision 2026-12-21; AyuGram reads the whole group). `messages.readDiscussion`, kept until the
    // server has it.
    if let threadId, peerId.namespace == Namespaces.Peer.CloudChannel {
        if let top = transaction.getMessagesWithThreadId(peerId: peerId, namespace: Namespaces.Message.Cloud, threadId: threadId, from: MessageIndex.upperBound(peerId: peerId, namespace: Namespaces.Message.Cloud), includeFrom: false, to: MessageIndex.lowerBound(peerId: peerId, namespace: Namespaces.Message.Cloud), limit: 1).first {
            addPendingThreadRead(transaction: transaction, peerId: peerId, threadId: threadId, maxId: top.id.id)
        }
        return
    }
    // A secret chat's messages are not cloud ones: read up to its newest message of any kind.
    let index = peerId.namespace == Namespaces.Peer.SecretChat ? transaction.getTopPeerMessageIndex(peerId: peerId) : transaction.getTopPeerMessageIndex(peerId: peerId, namespace: Namespaces.Message.Cloud)
    guard let index else {
        return
    }
    _internal_applyMaxReadIndexInteractively(transaction: transaction, stateManager: account.stateManager, index: index)
}

/// The topic or comment thread an action on a stored message belongs to. A reply in an ordinary group also has a thread
/// id; only a forum's topic and a discussion group's comment thread count as a place of its own.
private func tghubPlaceThreadId(transaction: Transaction, peerId: PeerId, threadId: Int64?) -> Int64? {
    guard let threadId, let peer = transaction.getPeer(peerId), !peer.isForumOrMonoForum else {
        return threadId
    }
    if let channel = peer as? TelegramChannel, case .group = channel.info, let cachedData = transaction.getPeerCachedData(peerId: peerId) as? CachedChannelData, case .known(.some) = cachedData.linkedDiscussionPeerId {
        return threadId
    }
    return nil
}

/// "Read on interaction" for messages sent again: every place they go to. `messages` are the stored failed ones: nothing in
/// them tells a comment written in its thread from one written in the group, so either reads the thread, as a reaction does.
func tghubReadAfterResend(transaction: Transaction, account: Account, peerId: PeerId, messages: [Message]) {
    for threadId in Set(messages.map { tghubPlaceThreadId(transaction: transaction, peerId: peerId, threadId: $0.threadId) }) {
        tghubReadAfterAction(transaction: transaction, account: account, peerId: peerId, threadId: threadId)
    }
}

/// After a sent reaction: "Read on interaction" and "Go offline automatically".
/// A paid one comes here when the server has taken it (`observePaidReactions`).
func tghubAfterReaction(account: Account, messageIds: [MessageId]) {
    guard let ghostMode = account.tghubGhostMode else {
        return
    }
    ghostMode.releaseActions()
    let _ = account.postbox.transaction({ transaction -> Void in
        var done = Set<String>()
        for messageId in messageIds {
            let threadId = tghubPlaceThreadId(transaction: transaction, peerId: messageId.peerId, threadId: transaction.getMessage(messageId)?.threadId)
            if done.insert("\(messageId.peerId.toInt64()):\(threadId ?? 0)").inserted {
                tghubReadAfterAction(transaction: transaction, account: account, peerId: messageId.peerId, threadId: threadId)
            }
        }
    }).start()
    ghostMode.sendOfflineAfterAction(delay: 2.0)
}

/// After messages were stored for sending. "Go offline automatically" follows their delivery
/// (`observeDeliveredMessages`).
func tghubAfterSend(account: Account) {
    account.tghubGhostMode?.releaseActions()
}

/// The server has answered that a scheduled message, sent by the user with "Send Now", is sent; with the account it is
/// of. Not for one the server sends at its time: that does not make the account online.
let tghubScheduledMessagesSentPipe = ValuePipe<PeerId>()

extension TGHubGhostModeContext {
    /// "Go offline automatically" after each message the server has taken: of several sent one after another, after a long
    /// upload, and those left from the last run of the app. A chat is watched from the first time it has something to
    /// send, before that is sent; watching costs nothing and lasts as long as the account.
    func observeDeliveredMessages(_ pendingMessageManager: PendingMessageManager) {
        let watchedPeerIds = Atomic<Set<PeerId>>(value: Set())
        let disposable = DisposableSet()
        self.deliveredMessagesDisposable = disposable
        disposable.add(pendingMessageManager.pendingMessageCount.start(next: { [weak self, weak pendingMessageManager, weak disposable] counts in
            guard let pendingMessageManager, let disposable else {
                return
            }
            for (peerId, count) in counts where count > 0 {
                var isNew = false
                let _ = watchedPeerIds.modify { value in
                    var value = value
                    isNew = value.insert(peerId).inserted
                    return value
                }
                if isNew {
                    disposable.add(pendingMessageManager.deliveredMessageEvents(peerId: peerId).start(next: { _ in
                        self?.sendOfflineAfterAction(delay: 0.5)
                    }))
                }
            }
        }))
    }

    /// A paid reaction waits five seconds, in which the user may take it back, and is a request of its own: "Read on
    /// interaction" and "Go offline automatically" follow it once it is sent, not the tap. Upstream marks a sent one by
    /// putting `UpdateMessageReactionsAction` in place of its pending action; one taken back or refused has no such mark.
    /// The marks that are there already are of the last run, which has followed them: a read now could reach newer messages.
    func observePaidReactions(account: Account) {
        let actionsKey = PostboxViewKey.pendingMessageActions(type: .sendStarsReaction)
        let sentIds = Atomic<Set<MessageId>?>(value: nil)
        self.paidReactionsDisposable = account.postbox.combinedView(keys: [actionsKey]).start(next: { [weak account] view in
            guard let account, let view = view.views[actionsKey] as? PendingMessageActionsView else {
                return
            }
            let ids = Set(view.entries.filter({ $0.action is UpdateMessageReactionsAction }).map(\.id))
            guard let previous = sentIds.swap(ids) else {
                return
            }
            let added = ids.subtracting(previous)
            if !added.isEmpty {
                tghubAfterReaction(account: account, messageIds: Array(added))
            }
        })
    }

    /// "Go offline automatically" after "Send Now", as after any other sent message.
    func observeScheduledMessagesSent() -> Disposable {
        let accountPeerId = self.accountPeerId
        return tghubScheduledMessagesSentPipe.signal().start(next: { [weak self] peerId in
            if peerId == accountPeerId {
                self?.sendOfflineAfterAction(delay: 0.5)
            }
        })
    }

    /// "Go offline automatically": a sent message or reaction makes the server show the account online, so
    /// `account.updateStatus(offline: true)` follows it once. Only while the app itself does not send "online"
    /// ("Don't send online status" on): otherwise its own 30-second online repeats would fight this. One request
    /// per burst of actions, never on a timer of its own.
    func sendOfflineAfterAction(delay: Double) {
        Queue.mainQueue().async { [self] in
            let settings = self.current
            guard settings.sendOfflineAfterOnline, settings.dontSendOnline else {
                return
            }
            // One that waits longer, for a reaction to reach the server first, is not brought forward.
            let time = ProcessInfo.processInfo.systemUptime + delay
            if self.offlineTimer != nil && self.offlineTime >= time {
                return
            }
            self.offlineTime = time
            self.offlineTimer?.invalidate()
            let timer = SwiftSignalKit.Timer(timeout: delay, repeat: false, completion: { [weak self] in
                guard let self else {
                    return
                }
                self.offlineTimer = nil
                let settings = self.current
                guard settings.sendOfflineAfterOnline, settings.dontSendOnline else {
                    return
                }
                let _ = (self.network.request(Api.functions.account.updateStatus(offline: .boolTrue))
                |> `catch` { _ -> Signal<Api.Bool, NoError> in
                    return .complete()
                }).start(next: { [weak self] result in
                    if case .boolTrue = result {
                        self?.recordOwnOffline()
                    }
                })
            }, queue: Queue.mainQueue())
            self.offlineTimer = timer
            timer.start()
        }
    }
}
