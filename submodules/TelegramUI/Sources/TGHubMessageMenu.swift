import Foundation
import UIKit
import AsyncDisplayKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import AccountContext
import ContextUI
import AppBundle
import UndoUI
import SettingsUI
import ChatPresentationInterfaceState
import ChatControllerInteraction
import TGHubInterface

// TGHub: the message menu's own items ("Behavior ▸ Message menu") and the row of icons at its bottom. The menu of a
// sponsored message is made before any of this and is never touched.

/// The actions the row of icons holds, in its order. The official items carry them as their ids.
enum TGHubMessageMenuAction: CaseIterable, Hashable {
    case reply
    case delete
    case copy
    case edit
    case copyLink
    case forward
}

// MARK: Items

private func menuIcon(_ name: String) -> (PresentationTheme) -> UIImage? {
    return { theme in
        return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/\(name)"), color: theme.contextMenu.primaryColor)
    }
}

/// A message of the chat itself: not a scheduled one, a quick reply or one that only this device has.
private func isRegularMessage(_ message: EngineRawMessage) -> Bool {
    return !Namespaces.Message.allNonRegular.contains(message.id.namespace) && !Namespaces.Message.allEphemeral.contains(message.id.namespace) && !message.flags.isSending
}

/// The message's photo, when it is on the device and "Copy Photo" may copy it. A kept copy of a deleted message and
/// self-destructing media have none.
func tghubCopyablePhoto(chatPresentationInterfaceState: ChatPresentationInterfaceState, context: AccountContext, message: EngineRawMessage) -> EngineMediaResource? {
    guard isRegularMessage(message), message.id.namespace != Namespaces.Message.TGHubDeleted, message.id.peerId.namespace != Namespaces.Peer.SecretChat, !message.containsSecretMedia, !chatPresentationInterfaceState.copyProtectionEnabled, !message.isCopyProtected() else {
        return nil
    }
    var photoResource: EngineMediaResource?
    for media in message.effectiveMedia {
        if let image = media as? TelegramMediaImage, let representation = largestImageRepresentation(image.representations) {
            photoResource = EngineMediaResource(representation.resource)
            break
        }
    }
    guard let photo = photoResource, context.engine.resources.completedResourcePath(id: photo.id) != nil else {
        return nil
    }
    return photo
}

/// "Copy Photo".
func tghubCopyPhotoContextMenuItem(chatPresentationInterfaceState: ChatPresentationInterfaceState, context: AccountContext, message: EngineRawMessage, controllerInteraction: ChatControllerInteraction) -> ContextMenuItem? {
    guard TGHubInterface.current.showsMenuItem(.copyPhoto), let photo = tghubCopyablePhoto(chatPresentationInterfaceState: chatPresentationInterfaceState, context: context, message: message) else {
        return nil
    }
    let strings = chatPresentationInterfaceState.strings
    return .action(ContextMenuActionItem(text: TGHubStrings(languageCode: strings.baseLanguageCode).menuCopyPhoto, icon: menuIcon("Image"), action: { _, f in
        let _ = (context.engine.resources.data(resource: photo, incremental: true)
        |> take(1)
        |> deliverOnMainQueue).startStandalone(next: { data in
            guard data.isComplete, let imageData = try? Data(contentsOf: URL(fileURLWithPath: data.path)), let image = UIImage(data: imageData) else {
                return
            }
            UIPasteboard.general.image = image
            Queue.mainQueue().after(0.2, {
                controllerInteraction.displayUndo(.copy(text: strings.Conversation_ImageCopied))
            })
        })
        f(.default)
    }))
}

/// "Save to Saved Messages", "Repeat", "Clear", "Edit history" and "Details", in this order. `canForward` is
/// the official answer whether the message may be forwarded, `forwardedMessages` what the official "Forward" would take.
/// The kept copies of an album's deleted messages are left out.
func tghubMessageContextMenuItems(chatPresentationInterfaceState: ChatPresentationInterfaceState, context: AccountContext, message: EngineRawMessage, forwardedMessages: [EngineRawMessage], canForward: Bool, showsEditHistory: Bool, controllerInteraction: ChatControllerInteraction, interfaceInteraction: ChatPanelInterfaceInteraction) -> [ContextMenuItem] {
    let settings = TGHubInterface.current
    let strings = TGHubStrings(languageCode: chatPresentationInterfaceState.strings.baseLanguageCode)
    var items: [ContextMenuItem] = []

    let sentMessages = forwardedMessages.filter({ $0.id.namespace != Namespaces.Message.TGHubDeleted }).sorted(by: { $0.id < $1.id })
    let canSendAgain = canForward && !sentMessages.isEmpty && sentMessages.allSatisfy({ message in
        return message.id.namespace == Namespaces.Message.Cloud && !message.containsSecretMedia && !message.isCopyProtected()
    })
    if settings.showsMenuItem(.saveToSavedMessages), canSendAgain, message.id.peerId != context.account.peerId {
        items.append(.action(ContextMenuActionItem(text: strings.menuSaveToSavedMessages, icon: menuIcon("Fave"), action: { _, f in
            f(.default)
            (interfaceInteraction.chatController() as? ChatControllerImpl)?.tghubSaveToSavedMessages(sentMessages)
        })))
    }
    if settings.showsMenuItem(.repeatMessage), canSendAgain, tghubCanRepeat(sentMessages, chatPresentationInterfaceState: chatPresentationInterfaceState) {
        items.append(.action(ContextMenuActionItem(text: strings.menuRepeat, icon: menuIcon("Resend"), action: { _, f in
            f(.default)
            (interfaceInteraction.chatController() as? ChatControllerImpl)?.tghubRepeatMessages(sentMessages)
        })))
    }
    if settings.showsMenuItem(.clearFile) {
        let resourceIds = tghubDownloadedFileIds(context: context, messages: forwardedMessages)
        if !resourceIds.isEmpty {
            items.append(.action(ContextMenuActionItem(text: strings.menuClear, icon: menuIcon("Clear"), action: { _, f in
                f(.default)
                let _ = context.engine.resources.removeCachedResources(ids: resourceIds, force: true, notify: true).startStandalone()
            })))
        }
    }
    if showsEditHistory, let item = tghubEditHistoryContextMenuItem(chatPresentationInterfaceState: chatPresentationInterfaceState, context: context, message: message, controllerInteraction: controllerInteraction) {
        items.append(item)
    }
    if let item = tghubDetailsContextMenuItem(chatPresentationInterfaceState: chatPresentationInterfaceState, context: context, message: message, controllerInteraction: controllerInteraction) {
        items.append(item)
    }
    return items
}

/// "Details".
func tghubDetailsContextMenuItem(chatPresentationInterfaceState: ChatPresentationInterfaceState, context: AccountContext, message: EngineRawMessage, controllerInteraction: ChatControllerInteraction) -> ContextMenuItem? {
    guard TGHubInterface.current.showsMenuItem(.details), isRegularMessage(message) else {
        return nil
    }
    return .action(ContextMenuActionItem(text: TGHubStrings(languageCode: chatPresentationInterfaceState.strings.baseLanguageCode).menuDetails, icon: menuIcon("Info"), action: { _, f in
        f(.default)
        controllerInteraction.navigationController()?.pushViewController(tghubMessageDetailsController(context: context, message: EngineMessage(message)))
    }))
}

// MARK: Repeat

private func tghubSendRight(_ message: EngineRawMessage) -> TelegramChatBannedRightsFlags {
    for media in message.effectiveMedia {
        if media is TelegramMediaImage {
            return .banSendPhotos
        } else if let file = media as? TelegramMediaFile {
            if file.isSticker || file.isAnimatedSticker || file.isVideoSticker {
                return .banSendStickers
            } else if file.isInstantVideo {
                return .banSendInstantVideos
            } else if file.isVoice {
                return .banSendVoice
            } else if file.isMusic {
                return .banSendMusic
            } else if file.isAnimated {
                return .banSendGifs
            } else if file.isVideo {
                return .banSendVideos
            } else {
                return .banSendFiles
            }
        } else if media is TelegramMediaPoll {
            return .banSendPolls
        } else if media is TelegramMediaDice {
            return .banSendStickers
        } else if media is TelegramMediaGame {
            return .banSendGames
        }
    }
    return .banSendText
}

/// Whether these messages may be sent to the chat that is open.
private func tghubCanRepeat(_ messages: [EngineRawMessage], chatPresentationInterfaceState: ChatPresentationInterfaceState) -> Bool {
    if let subject = chatPresentationInterfaceState.subject {
        switch subject {
        case .scheduledMessages, .pinnedMessages, .messageOptions, .customChatContents:
            return false
        default:
            break
        }
    }
    guard chatPresentationInterfaceState.chatLocation.peerId != nil, chatPresentationInterfaceState.slowmodeState == nil, canSendMessagesToChat(chatPresentationInterfaceState) else {
        return false
    }
    let peer = chatPresentationInterfaceState.renderedPeer?.peer
    for message in messages {
        let right = tghubSendRight(message)
        if let channel = peer as? TelegramChannel {
            if channel.hasBannedPermission(right, ignoreDefault: canBypassRestrictions(chatPresentationInterfaceState: chatPresentationInterfaceState)) != nil {
                return false
            }
        } else if let group = peer as? TelegramGroup {
            if group.hasBannedPermission(right) {
                return false
            }
        }
    }
    return true
}

extension ChatControllerImpl {
    /// The usual forward to Saved Messages, in one tap.
    func tghubSaveToSavedMessages(_ messages: [EngineRawMessage]) {
        guard !messages.isEmpty, !self.presentAccountFrozenInfoIfNeeded(delay: true) else {
            return
        }
        let context = self.context
        let forwarded = messages.map { message -> EnqueueMessage in
            return .forward(source: message.id, threadId: nil, grouping: .auto, attributes: [], correlationId: nil)
        }
        let _ = enqueueMessages(account: context.account, peerId: context.account.peerId, messages: forwarded).startStandalone()

        let text = messages.count == 1 ? self.presentationData.strings.Conversation_ForwardTooltip_SavedMessages_One : self.presentationData.strings.Conversation_ForwardTooltip_SavedMessages_Many
        self.present(UndoOverlayController(presentationData: self.presentationData, content: .forward(savedMessages: true, text: text), elevatedLayout: false, animateInAsReplacement: false, action: { [weak self] action in
            guard case .info = action else {
                return false
            }
            let _ = (context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: context.account.peerId))
            |> deliverOnMainQueue).startStandalone(next: { [weak self] peer in
                guard let self, let peer, let navigationController = self.effectiveNavigationController else {
                    return
                }
                context.sharedContext.navigateToChatController(NavigateToChatControllerParams(navigationController: navigationController, context: context, chatLocation: .peer(peer), keepStack: .always, forceOpenChat: true))
            })
            return true
        }), in: .current)
    }

    /// The same messages sent to the same place once more, without the sender's name, through the chat's usual sending:
    /// its paid message question and Ghost Mode's options apply.
    func tghubRepeatMessages(_ messages: [EngineRawMessage]) {
        guard let first = messages.first, !self.presentAccountFrozenInfoIfNeeded(delay: true) else {
            return
        }
        var threadId: Int64?
        if case let .replyThread(replyThreadMessage) = self.chatLocation {
            threadId = replyThreadMessage.threadId
        } else if let peer = first.peers[first.id.peerId], peer.isForumOrMonoForum {
            threadId = first.threadId
        }
        let repeated = messages.map { message -> EnqueueMessage in
            return .forward(source: message.id, threadId: threadId, grouping: .auto, attributes: [ForwardOptionsMessageAttribute(hideNames: true, hideCaptions: false)], correlationId: nil)
        }
        self.presentPaidMessageAlertIfNeeded(count: Int32(repeated.count), completion: { [weak self] postpone in
            self?.sendMessages(repeated, postpone: postpone)
        })
    }
}

// MARK: Clear

/// The files of these messages that are downloaded here and can be downloaded again. Kept copies of deleted messages
/// and self-destructing media are left alone: there is nowhere to get them from.
private func tghubDownloadedFileIds(context: AccountContext, messages: [EngineRawMessage]) -> [EngineMediaResource.Id] {
    var ids: [EngineMediaResource.Id] = []
    func add(_ resource: EngineMediaResource) {
        if tghubDatacenterId(resource) != nil, !ids.contains(resource.id), context.engine.resources.completedResourcePath(id: resource.id) != nil {
            ids.append(resource.id)
        }
    }
    for message in messages {
        if message.id.namespace == Namespaces.Message.TGHubDeleted || !isRegularMessage(message) || message.containsSecretMedia {
            continue
        }
        for media in message.effectiveMedia {
            if let image = media as? TelegramMediaImage {
                if let representation = largestImageRepresentation(image.representations) {
                    add(EngineMediaResource(representation.resource))
                }
            } else if let file = media as? TelegramMediaFile, !file.isSticker, !file.isAnimatedSticker, !file.isVideoSticker {
                add(EngineMediaResource(file.resource))
                for representation in file.alternativeRepresentations {
                    add(EngineMediaResource(representation.resource))
                }
            }
        }
    }
    return ids
}

// MARK: The row of icons

/// "Group message menu": in a menu of more than five items the main actions leave the list for one row of icons under it.
func tghubGroupedMessageMenu(_ actions: [ContextMenuItem], strings: PresentationStrings) -> [ContextMenuItem] {
    guard TGHubInterface.current.groupMessageMenu else {
        return actions
    }

    var itemCount = 0
    var handlers: [TGHubMessageMenuAction: TGHubMessageMenuIconRow.Handler] = [:]
    var titles: [TGHubMessageMenuAction: String] = [:]
    var remaining: [ContextMenuItem] = []
    for item in actions {
        switch item {
        case let .action(actionItem):
            // A line of text has no action.
            guard let itemAction = actionItem.action else {
                remaining.append(item)
                continue
            }
            itemCount += 1
            if let action = actionItem.id?.base as? TGHubMessageMenuAction {
                titles[action] = actionItem.text
                handlers[action] = { controller, dismiss in
                    itemAction(ContextMenuActionItem.Action(controller: controller, dismissWithResult: dismiss, updateAction: { _, _ in }))
                }
            } else {
                remaining.append(item)
            }
        case let .custom(customItem, _):
            if let deleteItem = customItem as? ChatDeleteMessageContextItem {
                itemCount += 1
                handlers[.delete] = { controller, dismiss in
                    if let controller {
                        deleteItem.action(controller, dismiss)
                    }
                }
            } else {
                remaining.append(item)
            }
        case .separator:
            if let last = remaining.last {
                if case .separator = last {
                } else {
                    remaining.append(item)
                }
            }
        }
    }
    guard itemCount > 5, !handlers.isEmpty else {
        return actions
    }

    if let last = remaining.last, case .separator = last {
        remaining.removeLast()
    }
    if !remaining.isEmpty {
        remaining.append(.separator)
    }
    let buttons = TGHubMessageMenuAction.allCases.map { action -> TGHubMessageMenuIconRow.Button in
        let iconName: String
        let title: String
        switch action {
        case .reply:
            iconName = "Reply"
            title = strings.Conversation_ContextMenuReply
        case .delete:
            iconName = "Delete"
            title = strings.Conversation_ContextMenuDelete
        case .copy:
            iconName = "Copy"
            title = strings.Conversation_ContextMenuCopy
        case .edit:
            iconName = "Edit"
            title = strings.Conversation_MessageDialogEdit
        case .copyLink:
            iconName = "Link"
            title = strings.Conversation_ContextMenuCopyLink
        case .forward:
            iconName = "Forward"
            title = strings.Conversation_ContextMenuForward
        }
        return TGHubMessageMenuIconRow.Button(iconName: iconName, title: titles[action] ?? title, isDestructive: action == .delete, handler: handlers[action])
    }
    remaining.append(.custom(TGHubMessageMenuIconRow(buttons: buttons), false))
    return remaining
}

final class TGHubMessageMenuIconRow: ContextMenuCustomItem {
    typealias Handler = (ContextControllerProtocol?, @escaping (ContextMenuActionResult) -> Void) -> Void

    struct Button {
        let iconName: String
        let title: String
        let isDestructive: Bool
        /// nil when the action is not available for the message: the icon is pale.
        let handler: Handler?
    }

    fileprivate let buttons: [Button]

    init(buttons: [Button]) {
        self.buttons = buttons
    }

    func node(presentationData: PresentationData, getController: @escaping () -> ContextControllerProtocol?, actionSelected: @escaping (ContextMenuActionResult) -> Void) -> ContextMenuCustomNode {
        return TGHubMessageMenuIconRowNode(presentationData: presentationData, item: self, getController: getController)
    }
}

private final class TGHubMessageMenuIconRowNode: ASDisplayNode, ContextMenuCustomNode {
    private let item: TGHubMessageMenuIconRow
    private let getController: () -> ContextControllerProtocol?
    private let buttonNodes: [HighlightableButtonNode]
    private let iconNodes: [ASImageNode]

    init(presentationData: PresentationData, item: TGHubMessageMenuIconRow, getController: @escaping () -> ContextControllerProtocol?) {
        self.item = item
        self.getController = getController

        var buttonNodes: [HighlightableButtonNode] = []
        var iconNodes: [ASImageNode] = []
        for button in item.buttons {
            let iconNode = ASImageNode()
            iconNode.isAccessibilityElement = false
            iconNode.isUserInteractionEnabled = false
            iconNode.displaysAsynchronously = false
            iconNode.alpha = button.handler != nil ? 1.0 : 0.3
            iconNodes.append(iconNode)

            let buttonNode = HighlightableButtonNode()
            buttonNode.isEnabled = button.handler != nil
            buttonNode.isAccessibilityElement = true
            buttonNode.accessibilityLabel = button.title
            buttonNode.accessibilityTraits = button.handler != nil ? [.button] : [.button, .notEnabled]
            buttonNode.addSubnode(iconNode)
            buttonNodes.append(buttonNode)
        }
        self.buttonNodes = buttonNodes
        self.iconNodes = iconNodes

        super.init()

        for buttonNode in self.buttonNodes {
            self.addSubnode(buttonNode)
            buttonNode.addTarget(self, action: #selector(self.buttonPressed(_:)), forControlEvents: .touchUpInside)
        }
        self.updateTheme(presentationData: presentationData)
    }

    @objc private func buttonPressed(_ sender: ASControlNode) {
        guard let index = self.buttonNodes.firstIndex(where: { $0 === sender }), let handler = self.item.buttons[index].handler else {
            return
        }
        let getController = self.getController
        // Not the menu's own way to close after a custom item: that one drops the transitions "Edit" closes it with.
        handler(getController(), { result in
            getController()?.dismiss(result: result, completion: nil)
        })
    }

    func updateLayout(constrainedWidth: CGFloat, constrainedHeight: CGFloat) -> (CGSize, (CGSize, ContainedViewLayoutTransition) -> Void) {
        let sideInset: CGFloat = 10.0
        let height: CGFloat = 44.0
        let minimumButtonWidth: CGFloat = 36.0
        let minimumWidth = sideInset * 2.0 + minimumButtonWidth * CGFloat(self.buttonNodes.count)

        return (CGSize(width: min(constrainedWidth, minimumWidth), height: height), { size, transition in
            let buttonWidth = (size.width - sideInset * 2.0) / CGFloat(max(1, self.buttonNodes.count))
            for i in 0 ..< self.buttonNodes.count {
                transition.updateFrame(node: self.buttonNodes[i], frame: CGRect(origin: CGPoint(x: sideInset + buttonWidth * CGFloat(i), y: 0.0), size: CGSize(width: buttonWidth, height: size.height)))
                if let iconSize = self.iconNodes[i].image?.size {
                    transition.updateFrame(node: self.iconNodes[i], frame: CGRect(origin: CGPoint(x: floorToScreenPixels((buttonWidth - iconSize.width) / 2.0), y: floorToScreenPixels((size.height - iconSize.height) / 2.0)), size: iconSize))
                }
            }
        })
    }

    func updateTheme(presentationData: PresentationData) {
        for i in 0 ..< self.item.buttons.count {
            let button = self.item.buttons[i]
            let color = button.isDestructive ? presentationData.theme.contextMenu.destructiveColor : presentationData.theme.contextMenu.primaryColor
            self.iconNodes[i].image = generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/\(button.iconName)"), color: color)
        }
    }

    // The buttons take their taps themselves: a finger sliding over the menu highlights nothing here.
    func canBeHighlighted() -> Bool {
        return false
    }

    func updateIsHighlighted(isHighlighted: Bool) {
    }

    func performAction() {
    }
}
