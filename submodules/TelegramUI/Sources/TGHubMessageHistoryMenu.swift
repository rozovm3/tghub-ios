import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import AccountContext
import ContextUI
import Pasteboard
import UndoUI
import SettingsUI
import ChatPresentationInterfaceState
import ChatControllerInteraction

// TGHub: the message menu's part of the history of deleted and edited messages (TelegramCore/Sources/TGHub/
// TGHubMessageHistory.swift). A kept copy of a deleted message is no message on Telegram any more: it can be copied
// (unless its chat forbids copying), its edit history opened and it can be deleted here; nothing that would send
// something about it (reply, forward, reaction, pin, report, read) is offered.

func tghubDeletedCopyContextMenuItems(chatPresentationInterfaceState: ChatPresentationInterfaceState, context: AccountContext, message: EngineRawMessage, controllerInteraction: ChatControllerInteraction) -> Signal<ContextController.Items, NoError> {
    let strings = TGHubStrings(languageCode: chatPresentationInterfaceState.strings.baseLanguageCode)
    var actions: [ContextMenuItem] = []

    if !message.text.isEmpty && !chatPresentationInterfaceState.copyProtectionEnabled && !message.isCopyProtected() {
        actions.append(.action(ContextMenuActionItem(text: chatPresentationInterfaceState.strings.Conversation_ContextMenuCopy, icon: { theme in
            return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Copy"), color: theme.contextMenu.primaryColor)
        }, action: { _, f in
            storeMessageTextInPasteboard(message.text, entities: message.textEntitiesAttribute?.entities)
            Queue.mainQueue().after(0.2, {
                controllerInteraction.displayUndo(.copy(text: chatPresentationInterfaceState.strings.Conversation_MessageCopied))
            })
            f(.default)
        })))
    }

    if let item = tghubEditHistoryContextMenuItem(chatPresentationInterfaceState: chatPresentationInterfaceState, context: context, message: message, controllerInteraction: controllerInteraction) {
        actions.append(item)
    }

    if !actions.isEmpty {
        actions.append(.separator)
    }
    actions.append(.action(ContextMenuActionItem(text: strings.deleteHere, textColor: .destructive, icon: { theme in
        return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Delete"), color: theme.contextMenu.destructiveColor)
    }, action: { _, f in
        let _ = context.account.tghubMessageHistory.removeCopies([message.id]).startStandalone()
        f(.default)
    })))

    return .single(ContextController.Items(content: .list(actions)))
}

/// "Edit history", for an edited message of someone else's and for a kept copy of one.
func tghubEditHistoryContextMenuItem(chatPresentationInterfaceState: ChatPresentationInterfaceState, context: AccountContext, message: EngineRawMessage, controllerInteraction: ChatControllerInteraction) -> ContextMenuItem? {
    guard message.flags.contains(.Incoming), message.editedTime != nil else {
        return nil
    }
    let strings = TGHubStrings(languageCode: chatPresentationInterfaceState.strings.baseLanguageCode)
    return .action(ContextMenuActionItem(text: strings.editHistory, icon: { theme in
        return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Edit"), color: theme.contextMenu.primaryColor)
    }, action: { _, f in
        f(.default)
        controllerInteraction.navigationController()?.pushViewController(tghubEditHistoryController(context: context, message: EngineMessage(message)))
    }))
}
