import Foundation
import Postbox

public extension Account {
    /// TGHub Ghost Mode, reading: whether an automatic read up to `messageId` is held back. When it is,
    /// the notifications already shown for the chat are dismissed as a read would dismiss them.
    func tghubHoldsAutomaticRead(messageId: MessageId) -> Bool {
        guard self.tghubGhostMode.hidesAutomaticRead(peerId: messageId.peerId) else {
            return false
        }
        self.stateManager.notifyAppliedIncomingReadMessages([messageId])
        return true
    }
}
