import Foundation
import Postbox

public extension Account {
    /// TGHub Ghost Mode, reading: whether an automatic read up to `messageIndex` is held back. When it is,
    /// the notifications already shown for the chat are dismissed as a read would dismiss them.
    /// `threadId`: the topic or comment thread the read was for, nil for the whole chat.
    func tghubHoldsAutomaticRead(messageIndex: MessageIndex, threadId: Int64? = nil) -> Bool {
        guard self.tghubGhostMode.hidesAutomaticRead(peerId: messageIndex.id.peerId) else {
            return false
        }
        self.stateManager.notifyAppliedIncomingReadMessages([messageIndex.id])
        // TGHub: v1.1, the message the read would have reached is marked as seen ("Hide read on my side").
        self.tghubGhostMode.readMarks.record(index: messageIndex, threadId: threadId)
        return true
    }
}
