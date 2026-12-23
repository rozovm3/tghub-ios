import Foundation
import AccountContext
import TelegramCore
import TGHubInterface

/// TGHub: "Hide side Share button". True when the button beside a message would only share it. The other uses of the
/// same place stay: an ad's buttons, "go to the original", a thread, comments. Mirrors the order in which
/// ChatMessageShareButton.update chooses its icon.
public func tghubHidesShareButton(chatLocation: ChatLocation, subject: ChatControllerSubject?, message: EngineMessage, accountPeerId: EnginePeer.Id, disableComments: Bool) -> Bool {
    if !TGHubInterface.current.hideShareButton {
        return false
    }
    if message.adAttribute != nil {
        return false
    }
    if case .pinnedMessages = subject {
        return false
    }
    if case let .customChatContents(contents) = subject, case .hashTagSearch = contents.kind {
        return false
    }
    if message.id.peerId.isRepliesOrSavedMessages(accountPeerId: accountPeerId) {
        return false
    }
    if let channel = message.peers[message.id.peerId] as? TelegramChannel {
        if case .broadcast = channel.info {
            var isThreadRoot = false
            if case let .replyThread(replyThreadMessage) = chatLocation, replyThreadMessage.effectiveTopId == message.id {
                isThreadRoot = true
            }
            if !disableComments && !isThreadRoot && message.attributes.contains(where: { $0 is ReplyThreadMessageAttribute }) {
                return false
            }
        } else if channel.isMonoForum, case .peer = chatLocation {
            return false
        }
    }
    return true
}
