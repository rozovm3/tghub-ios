import Foundation
import TelegramCore

extension ChatControllerImpl {
    /// TGHub Ghost Mode, "Use scheduled messages": TelegramCore stores a message it sends as scheduled in the scheduled
    /// namespace, so it never shows in this chat's history, and the history's update for the new message is what clears
    /// the input panel after a send (`setupSendActionOnViewUpdate`). The panel is cleared here instead, as upstream does
    /// for its own diverted sends, and the chat stays open, as in AyuGram (no move to the scheduled messages screen).
    func tghubFinishSendDivertedToScheduled(_ messageIds: [EngineMessage.Id?]) {
        if case .scheduledMessages = self.presentationInterfaceState.subject {
            return
        }
        let isDiverted = messageIds.contains(where: { id in
            guard let id else {
                return false
            }
            return Namespaces.Message.allScheduled.contains(id.namespace)
        })
        guard isDiverted, let action = self.layoutActionOnViewTransitionAction else {
            return
        }
        self.layoutActionOnViewTransitionAction = nil
        // The history's own copy of the action would otherwise clear the field again on its next update.
        self.chatDisplayNode.historyNode.layoutActionOnViewTransition = nil
        action()
    }
}
