import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import TelegramStringFormatting
import ItemListUI
import PresentationDataUtils
import AccountContext
import ContextUI
import AppBundle

// TGHub: a chat's kept copies of deleted messages, with search and "Clear deleted" (TGHubMessageHistoryStorage.swift).
// Opened from the chat profile's "More" menu, TGHub submenu, the iPhone counterpart of AyuGram's per-chat menu.

private func tghubMessagePreview(_ message: EngineMessage, strings: TGHubStrings) -> String {
    if !message.text.isEmpty {
        return message.text
    }
    for media in message.media {
        if media is TelegramMediaImage {
            return strings.kindPhotos
        } else if let file = media as? TelegramMediaFile {
            if file.isInstantVideo || file.isVoice {
                return strings.kindVoice
            } else if file.isMusic {
                return strings.kindMusic
            } else if file.isAnimated {
                return strings.kindGifs
            } else if file.isVideo {
                return strings.kindVideos
            }
            return strings.kindFiles
        } else if media is TelegramMediaExpiredContent {
            return strings.burntMark
        }
    }
    return "…"
}

private final class TGHubDeletedMessagesArguments {
    let updateQuery: (String) -> Void
    let open: (Int32) -> Void
    let clear: () -> Void

    init(updateQuery: @escaping (String) -> Void, open: @escaping (Int32) -> Void, clear: @escaping () -> Void) {
        self.updateQuery = updateQuery
        self.open = open
        self.clear = clear
    }
}

private enum TGHubDeletedMessagesEntry: ItemListNodeEntry {
    case search(String, String)
    case message(Int, EngineMessage.Id, Int32, String, String)
    case info(String)
    case clear(String)

    var section: ItemListSectionId {
        switch self {
        case .search:
            return 0
        case .message, .info:
            return 1
        case .clear:
            return 2
        }
    }

    var stableId: Int {
        switch self {
        case .search:
            return 0
        case .info:
            return 1
        case .clear:
            return 2
        case let .message(index, _, _, _, _):
            return 10 + index
        }
    }

    static func <(lhs: TGHubDeletedMessagesEntry, rhs: TGHubDeletedMessagesEntry) -> Bool {
        if lhs.section != rhs.section {
            return lhs.section < rhs.section
        }
        return lhs.stableId < rhs.stableId
    }

    static func ==(lhs: TGHubDeletedMessagesEntry, rhs: TGHubDeletedMessagesEntry) -> Bool {
        switch lhs {
        case let .search(placeholder, text):
            if case .search(placeholder, text) = rhs {
                return true
            }
            return false
        case let .message(index, id, timestamp, label, text):
            if case .message(index, id, timestamp, label, text) = rhs {
                return true
            }
            return false
        case let .info(text):
            if case .info(text) = rhs {
                return true
            }
            return false
        case let .clear(text):
            if case .clear(text) = rhs {
                return true
            }
            return false
        }
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! TGHubDeletedMessagesArguments
        switch self {
        case let .search(placeholder, text):
            return ItemListSingleLineInputItem(presentationData: presentationData, systemStyle: .glass, title: NSAttributedString(), text: text, placeholder: placeholder, type: .regular(capitalization: false, autocorrection: false), clearType: .always, sectionId: self.section, textUpdated: { value in
                arguments.updateQuery(value)
            }, action: {})
        case let .message(_, _, timestamp, label, text):
            return ItemListTextWithLabelItem(presentationData: presentationData, label: label, text: text, style: .blocks, enabledEntityTypes: [], multiline: true, sectionId: self.section, action: {
                arguments.open(timestamp)
            })
        case let .info(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case let .clear(text):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: text, kind: .destructive, alignment: .center, sectionId: self.section, style: .blocks, action: {
                arguments.clear()
            })
        }
    }
}

public func tghubDeletedMessagesController(context: AccountContext, peerId: EnginePeer.Id) -> ViewController {
    let messageHistory = context.account.tghubMessageHistory!
    let messagesPromise = Promise<[EngineMessage]>()
    let reload: () -> Void = {
        messagesPromise.set(messageHistory.deletedMessages(peerId: peerId))
    }
    reload()
    let query = ValuePromise<String>("", ignoreRepeated: true)

    var presentControllerImpl: ((ViewController) -> Void)?
    var navigationControllerImpl: (() -> NavigationController?)?

    let arguments = TGHubDeletedMessagesArguments(updateQuery: { value in
        query.set(value)
    }, open: { timestamp in
        let _ = (context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: peerId))
        |> deliverOnMainQueue).start(next: { peer in
            guard let peer, let navigationController = navigationControllerImpl?() else {
                return
            }
            // The copy keeps the original's date, so the chat opens where the message stood.
            context.sharedContext.navigateToChatController(NavigateToChatControllerParams(navigationController: navigationController, context: context, chatLocation: .peer(peer), subject: .message(id: .timestamp(timestamp), highlight: nil, timecode: nil, setupReply: false)))
        })
    }, clear: {
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
        presentControllerImpl?(textAlertController(context: context, title: nil, text: strings.clearDeletedConfirmation, actions: [
            TextAlertAction(type: .genericAction, title: presentationData.strings.Common_Cancel, action: {}),
            TextAlertAction(type: .destructiveAction, title: strings.clearDeleted, action: {
                let _ = (messageHistory.clear(peerIds: [peerId], kinds: Set(TGHubSavedKind.allCases))
                |> deliverOnMainQueue).start(completed: {
                    reload()
                })
            })
        ]))
    })

    let signal = combineLatest(queue: .mainQueue(),
        context.sharedContext.presentationData,
        messagesPromise.get(),
        query.get()
    )
    |> map { presentationData, messages, query -> (ItemListControllerState, (ItemListNodeState, Any)) in
        var presentationData = presentationData
        presentationData = presentationData.withUpdated(theme: presentationData.theme.withModalBlocksBackground())
        let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)

        var entries: [TGHubDeletedMessagesEntry] = []
        if messages.isEmpty {
            entries.append(.info(strings.deletedMessagesEmpty))
        } else {
            entries.append(.search(strings.search, query))
            let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            var index = 0
            for message in messages {
                let preview = tghubMessagePreview(message, strings: strings)
                let author = message.author?.compactDisplayTitle ?? ""
                if !needle.isEmpty && !preview.lowercased().contains(needle) && !author.lowercased().contains(needle) {
                    continue
                }
                let date = stringForMediumDate(timestamp: message.timestamp, strings: presentationData.strings, dateTimeFormat: presentationData.dateTimeFormat)
                entries.append(.message(index, message.id, message.timestamp, author.isEmpty ? date : "\(author) · \(date)", preview))
                index += 1
            }
            if index == 0 {
                entries.append(.info(strings.deletedMessagesNotFound))
            }
            entries.append(.clear(strings.clearDeleted))
        }

        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(strings.deletedMessages), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: entries, style: .blocks, animateChanges: false)
        return (controllerState, (listState, arguments))
    }

    let controller = ItemListController(context: context, state: signal)
    presentControllerImpl = { [weak controller] c in
        controller?.present(c, in: .window(.root))
    }
    navigationControllerImpl = { [weak controller] in
        return controller?.navigationController as? NavigationController
    }
    return controller
}

/// TGHub: the "TGHub" submenu of a chat profile's "More" menu: the chat's deleted messages and clearing them.
public func tghubPeerContextMenuItem(context: AccountContext, peerId: EnginePeer.Id, push: @escaping (ViewController) -> Void, present: @escaping (ViewController) -> Void) -> ContextMenuItem? {
    guard let messageHistory = context.account.tghubMessageHistory, let ghostMode = context.account.tghubGhostMode else {
        return nil
    }
    let chatExceptions = ghostMode.chatExceptions
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)

    func backItem() -> ContextMenuItem {
        return .action(ContextMenuActionItem(text: presentationData.strings.Common_Back, icon: { theme in
            return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Back"), color: theme.contextMenu.primaryColor)
        }, iconPosition: .left, action: { c, _ in
            c?.popItems()
        }))
    }

    // One exception: its value on a second line, and a choice of three that closes the menu
    // (docs/spec/chat-exceptions.md).
    func exceptionItem(title: String, iconName: String, keyPath: WritableKeyPath<TGHubChatException, TGHubExceptionMode>, current: TGHubExceptionMode, never: String, always: String) -> ContextMenuItem {
        let titles: [TGHubExceptionMode: String] = [.default: strings.exceptionDefault, .never: never, .always: always]
        return .action(ContextMenuActionItem(text: title, textLayout: .secondLineWithValue(titles[current] ?? ""), icon: { theme in
            return generateTintedImage(image: UIImage(bundleImageName: iconName), color: theme.contextMenu.primaryColor)
        }, action: { c, _ in
            var items: [ContextMenuItem] = [backItem(), .separator]
            for mode in TGHubExceptionMode.allCases {
                items.append(.action(ContextMenuActionItem(text: titles[mode] ?? "", icon: { theme in
                    if mode != current {
                        return nil
                    }
                    return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Check"), color: theme.contextMenu.primaryColor)
                }, iconPosition: .left, action: { _, f in
                    f(.default)
                    let _ = chatExceptions.update(peerId: peerId, { exception in
                        var exception = exception
                        exception[keyPath: keyPath] = mode
                        return exception
                    }).start()
                })))
            }
            c?.pushItems(items: .single(ContextController.Items(content: .list(items))))
        }))
    }

    return .action(ContextMenuActionItem(text: "TGHub", icon: { theme in
        return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Customize"), color: theme.contextMenu.primaryColor)
    }, action: { c, _ in
        let items = combineLatest(
            context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: peerId)),
            chatExceptions.exceptions() |> take(1)
        )
        |> map { peer, exceptions -> ContextController.Items in
            let exception = exceptions.exception(peerId)
            var subItems: [ContextMenuItem] = []
            subItems.append(backItem())
            subItems.append(.separator)
            subItems.append(.action(ContextMenuActionItem(text: strings.deletedMessages, icon: { theme in
                return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Archive"), color: theme.contextMenu.primaryColor)
            }, action: { _, f in
                f(.dismissWithoutContent)
                push(tghubDeletedMessagesController(context: context, peerId: peerId))
            })))
            // No exceptions in Saved Messages; no reading one in a secret chat (it always reads: reading starts its
            // timers); no typing one in a channel, where nobody's typing is shown.
            if peerId != context.account.peerId {
                subItems.append(exceptionItem(title: strings.exceptionSaving, iconName: "Chat/Context Menu/Save", keyPath: \.save, current: exception.save, never: strings.saveNever, always: strings.saveAlways))
                if peerId.namespace != Namespaces.Peer.SecretChat {
                    subItems.append(exceptionItem(title: strings.exceptionReading, iconName: "Chat/Context Menu/Eye", keyPath: \.read, current: exception.read, never: strings.readNever, always: strings.readAlways))
                }
                var isBroadcast = false
                if case let .channel(channel)? = peer, case .broadcast = channel.info {
                    isBroadcast = true
                }
                if !isBroadcast {
                    subItems.append(exceptionItem(title: strings.exceptionTyping, iconName: "Chat/Context Menu/Pencil", keyPath: \.typing, current: exception.typing, never: strings.typingNever, always: strings.typingAlways))
                }
            }
            subItems.append(.separator)
            subItems.append(.action(ContextMenuActionItem(text: strings.clearDeleted, textColor: .destructive, icon: { theme in
                return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Clear"), color: theme.contextMenu.destructiveColor)
            }, action: { _, f in
                f(.dismissWithoutContent)
                present(textAlertController(context: context, title: nil, text: strings.clearDeletedConfirmation, actions: [
                    TextAlertAction(type: .genericAction, title: presentationData.strings.Common_Cancel, action: {}),
                    TextAlertAction(type: .destructiveAction, title: strings.clearDeleted, action: {
                        let _ = messageHistory.clear(peerIds: [peerId], kinds: Set(TGHubSavedKind.allCases)).start()
                    })
                ]))
            })))
            return ContextController.Items(content: .list(subItems))
        }
        c?.pushItems(items: items)
    }))
}
