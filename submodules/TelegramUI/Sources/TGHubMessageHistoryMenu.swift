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
import TGHubInterface

// TGHub: the message menu's part of the history of deleted and edited messages (TelegramCore/Sources/TGHub/
// TGHubMessageHistory.swift). A kept copy of a deleted message is no message on Telegram any more: it can be copied
// (unless its chat forbids copying), its edit history opened and it can be deleted here; nothing that would send
// something about it (reply, forward, reaction, pin, report, read) is offered.

func tghubDeletedCopyContextMenuItems(chatPresentationInterfaceState: ChatPresentationInterfaceState, context: AccountContext, message: EngineRawMessage, controllerInteraction: ChatControllerInteraction) -> Signal<ContextController.Items, NoError> {
    let strings = TGHubStrings(languageCode: chatPresentationInterfaceState.strings.baseLanguageCode)
    // Without the line about its media.
    let message = message.tghubStoredCopy
    var actions: [ContextMenuItem] = []

    let text = message.tghubWords
    if !text.isEmpty && !chatPresentationInterfaceState.copyProtectionEnabled && message.tghubAllowsCopyingText {
        actions.append(.action(ContextMenuActionItem(text: chatPresentationInterfaceState.strings.Conversation_ContextMenuCopy, icon: { theme in
            return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Copy"), color: theme.contextMenu.primaryColor)
        }, action: { _, f in
            storeMessageTextInPasteboard(text, entities: message.textEntitiesAttribute?.entities)
            Queue.mainQueue().after(0.2, {
                controllerInteraction.displayUndo(.copy(text: chatPresentationInterfaceState.strings.Conversation_MessageCopied))
            })
            f(.default)
        })))
    }

    if let item = tghubEditHistoryContextMenuItem(chatPresentationInterfaceState: chatPresentationInterfaceState, context: context, message: message, controllerInteraction: controllerInteraction) {
        actions.append(item)
    }

    if let item = tghubDetailsContextMenuItem(chatPresentationInterfaceState: chatPresentationInterfaceState, context: context, message: message, controllerInteraction: controllerInteraction) {
        actions.append(item)
    }

    if !actions.isEmpty {
        actions.append(.separator)
    }
    actions.append(.action(ContextMenuActionItem(text: strings.deleteHere, textColor: .destructive, icon: { theme in
        return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Delete"), color: theme.contextMenu.destructiveColor)
    }, action: { _, f in
        f(.default)
        tghubAskErasing(context: context, text: nil, answer: strings.deleteHere, present: { c in
            context.sharedContext.presentGlobalController(c, nil)
        }, action: { erasing in
            let _ = context.account.tghubMessageHistory.removeCopies([message.id], erasing: erasing).startStandalone()
        })
    })))

    return .single(ContextController.Items(content: .list(actions)))
}

/// "Edit history", for an edited message, mine as well, and for a kept copy of one, when versions of it are kept.
func tghubEditHistoryContextMenuItem(chatPresentationInterfaceState: ChatPresentationInterfaceState, context: AccountContext, message: EngineRawMessage, controllerInteraction: ChatControllerInteraction) -> ContextMenuItem? {
    guard TGHubInterface.current.showsMenuItem(.editHistory), message.editedTime != nil, context.account.tghubMessageHistory.hasVersions(EngineMessage(message)) else {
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

/// "Mark as viewed", for self-destructing media that opening leaves unburnt while the history keeps it: the timer
/// starts and the sender learns it was viewed, as opening it would have done.
func tghubMarkAsViewedContextMenuItem(chatPresentationInterfaceState: ChatPresentationInterfaceState, context: AccountContext, message: EngineRawMessage) -> ContextMenuItem? {
    guard message.id.namespace != Namespaces.Message.TGHubDeleted, context.account.tghubMessageHistory.keepsSelfDestructingMediaUnviewed(EngineMessage(message)) else {
        return nil
    }
    let strings = TGHubStrings(languageCode: chatPresentationInterfaceState.strings.baseLanguageCode)
    return .action(ContextMenuActionItem(text: strings.markAsViewed, icon: { theme in
        return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Eye"), color: theme.contextMenu.primaryColor)
    }, action: { _, f in
        f(.default)
        let _ = context.engine.messages.tghubMarkMessageContentAsViewed(messageId: message.id).startStandalone()
    }))
}
