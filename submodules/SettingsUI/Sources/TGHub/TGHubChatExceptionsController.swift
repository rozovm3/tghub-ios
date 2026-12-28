import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import TelegramUIPreferences
import ItemListUI
import ItemListPeerItem
import PresentationDataUtils
import AccountContext
import LocalizedPeerData

// TGHub: "Chat Exceptions", from "Message saving" and "Ghost Mode": every chat of this account with an exception, by kind
// and by name, and the exceptions of one of them. Names come from the database of this device only.
// Behaviour and texts: docs/spec/chat-exceptions.md in the TGHub repository, "Список исключений".

private struct TGHubExceptionsEntry: ItemListNodeEntry {
    enum Id: Hashable {
        case row(Int)
        case chat(EnginePeer.Id)
    }

    enum Content: Equatable {
        case tabs([String], Int)
        case search(placeholder: String, text: String)
        case chat(EnginePeer, id: EnginePeer.Id, text: String, isSecret: Bool, nameDisplayOrder: PresentationPersonNameOrder)
        case info(String)
        case header(String)
        case choice(TGHubExceptionKind, TGHubExceptionMode, title: String, isOn: Bool)
        case reset(title: String, isDestructive: Bool, chats: [TGHubExceptionChat], kind: TGHubExceptionKind?)
        case openChat(String)
    }

    let section: ItemListSectionId
    let index: Int
    let stableId: Id
    let content: Content

    init(_ section: ItemListSectionId, _ index: Int, _ content: Content) {
        self.section = section
        self.index = index
        if case let .chat(_, id, _, _, _) = content {
            self.stableId = .chat(id)
        } else {
            self.stableId = .row(Int(section) * 100 + index)
        }
        self.content = content
    }

    static func <(lhs: TGHubExceptionsEntry, rhs: TGHubExceptionsEntry) -> Bool {
        return lhs.section != rhs.section ? lhs.section < rhs.section : lhs.index < rhs.index
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! TGHubExceptionsArguments
        switch self.content {
        case let .tabs(titles, selected):
            return TGHubStorageSegmentedItem(systemStyle: .glass, theme: presentationData.theme, sectionId: self.section, titles: titles, selectedIndex: selected, updated: { index in
                arguments.selectTab(index)
            })
        case let .search(placeholder, text):
            return ItemListSingleLineInputItem(presentationData: presentationData, systemStyle: .glass, title: NSAttributedString(), text: text, placeholder: placeholder, type: .regular(capitalization: false, autocorrection: false), clearType: .always, sectionId: self.section, textUpdated: { value in
                arguments.updateQuery(value)
            }, action: {})
        case let .chat(peer, id, text, isSecret, nameDisplayOrder):
            var label: ItemListPeerItemLabel = .none
            if isSecret, let lock = PresentationResourcesChatList.secretIcon(presentationData.theme) {
                label = .attributedText(NSAttributedString(string: "*", attributes: [.attachment: lock, .foregroundColor: presentationData.theme.chatList.secretIconColor, .font: Font.regular(17.0)]))
            }
            return ItemListPeerItem(presentationData: presentationData, systemStyle: .glass, dateTimeFormat: PresentationDateTimeFormat(), nameDisplayOrder: nameDisplayOrder, context: arguments.context, peer: peer, nameColor: isSecret ? .secret : .primary, presence: nil, text: .text(text, .secondary), label: label, editing: ItemListPeerItemEditing(editable: false, editing: false, revealed: false), enabled: true, selectable: true, sectionId: self.section, action: {
                arguments.openExceptions(id)
            }, setPeerIdWithRevealedOptions: { _, _ in
            }, removePeer: { _ in
            })
        case let .info(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case let .header(text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: self.section)
        case let .choice(kind, mode, title, isOn):
            return ItemListCheckboxItem(presentationData: presentationData, systemStyle: .glass, title: title, style: .left, checked: isOn, zeroSeparatorInsets: false, sectionId: self.section, action: {
                arguments.choose(kind, mode)
            })
        case let .reset(title, isDestructive, chats, kind):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: isDestructive ? .destructive : .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                arguments.reset(chats, kind)
            })
        case let .openChat(title):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                arguments.openChat()
            })
        }
    }
}

private final class TGHubExceptionsArguments {
    let context: AccountContext
    let selectTab: (Int) -> Void
    let updateQuery: (String) -> Void
    let openExceptions: (EnginePeer.Id) -> Void
    let choose: (TGHubExceptionKind, TGHubExceptionMode) -> Void
    let reset: ([TGHubExceptionChat], TGHubExceptionKind?) -> Void
    let openChat: () -> Void

    init(context: AccountContext, selectTab: @escaping (Int) -> Void = { _ in }, updateQuery: @escaping (String) -> Void = { _ in }, openExceptions: @escaping (EnginePeer.Id) -> Void = { _ in }, choose: @escaping (TGHubExceptionKind, TGHubExceptionMode) -> Void = { _, _ in }, reset: @escaping ([TGHubExceptionChat], TGHubExceptionKind?) -> Void, openChat: @escaping () -> Void = {}) {
        self.context = context
        self.selectTab = selectTab
        self.updateQuery = updateQuery
        self.openExceptions = openExceptions
        self.choose = choose
        self.reset = reset
        self.openChat = openChat
    }
}

/// A chat with its exceptions, and as far as it is known here.
private struct TGHubListedChat {
    let peerId: EnginePeer.Id
    let exception: TGHubChatException
    let peer: EngineRenderedPeer?

    var isSecret: Bool {
        return self.peerId.namespace == Namespaces.Peer.SecretChat
    }

    /// The choices the chat's menu has, and always one that is set: no typing in a channel, where nobody's is shown.
    var kinds: [TGHubExceptionKind] {
        var isBroadcast = false
        if case let .channel(channel)? = self.peer?.peer, case .broadcast = channel.info {
            isBroadcast = true
        }
        return TGHubExceptionKind.allCases.filter { !isBroadcast || $0 != .typing || self.exception.has($0) }
    }

    func chat(_ presentationData: PresentationData) -> TGHubExceptionChat {
        let peer = self.peer?.chatMainPeer
        var usernames = peer.map { peer in
            return peer.usernames.filter({ $0.isActive }).map({ $0.username })
        } ?? []
        if let addressName = peer?.addressName {
            usernames.append(addressName)
        }
        let name = peer?.displayTitle(strings: presentationData.strings, displayOrder: presentationData.nameDisplayOrder)
        return TGHubExceptionChat(peerId: self.peerId, exception: self.exception, name: name, usernames: usernames)
    }

    /// For the row: of a chat that is not known, one that has nothing but this name.
    func shownPeer(_ strings: TGHubStrings) -> EnginePeer {
        if let peer = self.peer?.chatMainPeer {
            return peer
        }
        return .user(TelegramUser(id: self.peerId, accessHash: nil, firstName: strings.unknownChat(self.peerId), lastName: nil, username: nil, phone: nil, photo: [], botInfo: nil, restrictionInfo: nil, flags: [], emojiStatus: nil, usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, subscriberCount: nil, verificationIconFileId: nil))
    }
}

/// These chats as they are saved on this device, now and whenever they change. Telegram is not asked for one that is not.
private func tghubListedChats(context: AccountContext, _ exceptions: [EnginePeer.Id: TGHubChatException]) -> Signal<[TGHubListedChat], NoError> {
    if exceptions.isEmpty {
        return .single([])
    }
    return context.engine.data.subscribe(EngineDataMap(exceptions.keys.map(TelegramEngine.EngineData.Item.Peer.RenderedPeer.init(id:))))
    |> map { peers -> [TGHubListedChat] in
        return exceptions.map { peerId, exception in
            return TGHubListedChat(peerId: peerId, exception: exception, peer: peers[peerId].flatMap { $0 })
        }
    }
}

/// Resets these chats, after the question of what that means. `alwaysAsks` is false for one chat: then only if the others
/// would see more than now.
private func tghubResetExceptions(context: AccountContext, chats: [TGHubExceptionChat], kind: TGHubExceptionKind?, alwaysAsks: Bool, present: (ViewController) -> Void) {
    guard let ghostMode = context.account.tghubGhostMode, !chats.isEmpty else {
        return
    }
    let reset: () -> Void = {
        let _ = ghostMode.chatExceptions.reset(chats, kind: kind).start()
    }
    let weaker = TGHubWeakerChats(chats, kind: kind, settings: ghostMode.current)
    guard alwaysAsks || !weaker.isEmpty else {
        reset()
        return
    }
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
    let isSynced = context.account.tghubSync?.currentState.connection == .connected
    let staysElsewhere = isSynced && tghubExceptionsStayElsewhere(chats, kind: kind, accountPeerId: context.account.peerId)
    present(textAlertController(context: context, title: alwaysAsks ? strings.exceptionsResetQuestion(chats.count) : "\(strings.exceptionReset)?", text: strings.exceptionsResetText(weaker, staysElsewhere: staysElsewhere), actions: [
        TextAlertAction(type: .destructiveAction, title: alwaysAsks ? strings.exceptionsResetAll : strings.exceptionReset, action: {
            reset()
        }),
        TextAlertAction(type: .genericAction, title: presentationData.strings.Common_Cancel, action: {})
    ], actionLayout: .vertical))
}

private func tghubExceptionsScreen(context: AccountContext, arguments: TGHubExceptionsArguments, state: Signal<(PresentationData) -> (title: String, entries: [TGHubExceptionsEntry]), NoError>) -> ItemListController {
    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData, state)
    |> map { presentationData, state -> (ItemListControllerState, (ItemListNodeState, Any)) in
        var presentationData = presentationData
        presentationData = presentationData.withUpdated(theme: presentationData.theme.withModalBlocksBackground())
        let shown = state(presentationData)
        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(shown.title), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: shown.entries, style: .blocks, animateChanges: false)
        return (controllerState, (listState, arguments))
    }
    return ItemListController(context: context, state: signal)
}

/// How many chats have exceptions, for the rows that open the list; nothing for none.
func tghubChatExceptionsLabel(context: AccountContext) -> Signal<String, NoError> {
    guard let ghostMode = context.account.tghubGhostMode else {
        return .single("")
    }
    return ghostMode.chatExceptions.exceptions()
    |> map { exceptions -> String in
        return exceptions.peers.isEmpty ? "" : "\(exceptions.peers.count)"
    }
    |> distinctUntilChanged
}

func tghubChatExceptionsController(context: AccountContext) -> ViewController {
    let chatExceptions = context.account.tghubGhostMode!.chatExceptions
    let tab = ValuePromise<Int>(0, ignoreRepeated: true)
    let query = ValuePromise<String>("", ignoreRepeated: true)
    var pushControllerImpl: ((ViewController) -> Void)?
    var presentControllerImpl: ((ViewController) -> Void)?

    let arguments = TGHubExceptionsArguments(context: context, selectTab: { index in
        tab.set(index)
    }, updateQuery: { value in
        query.set(value)
    }, openExceptions: { peerId in
        pushControllerImpl?(tghubChatExceptionController(context: context, peerId: peerId))
    }, reset: { chats, kind in
        tghubResetExceptions(context: context, chats: chats, kind: kind, alwaysAsks: true, present: { c in
            presentControllerImpl?(c)
        })
    })

    let listed = chatExceptions.exceptions()
    |> mapToSignal { exceptions -> Signal<[TGHubListedChat], NoError> in
        return tghubListedChats(context: context, exceptions.peers)
    }
    let state = combineLatest(listed, tab.get(), query.get())
    |> map { listed, tab, query -> (PresentationData) -> (title: String, entries: [TGHubExceptionsEntry]) in
        return { presentationData in
            let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
            if listed.isEmpty {
                return (title: strings.chatExceptions, entries: [TGHubExceptionsEntry(2, 0, .info(strings.exceptionsNone))])
            }
            let kinds: [TGHubExceptionKind?] = [nil] + TGHubExceptionKind.allCases.map { Optional($0) }
            let kind = kinds[tab]
            var entries: [TGHubExceptionsEntry] = []
            entries.append(TGHubExceptionsEntry(0, 0, .tabs(kinds.map { $0.map { strings.exceptionTitle($0) } ?? strings.exceptionsAll }, tab)))
            entries.append(TGHubExceptionsEntry(1, 0, .search(placeholder: strings.search, text: query)))

            let chats = tghubSortedExceptionChats(tghubFilteredExceptionChats(listed.map { $0.chat(presentationData) }, kind: kind, query: query))
            for (index, chat) in chats.enumerated() {
                guard let known = listed.first(where: { $0.peerId == chat.peerId }) else {
                    continue
                }
                entries.append(TGHubExceptionsEntry(2, index, .chat(known.shownPeer(strings), id: chat.peerId, text: strings.exceptionSummary(chat.exception), isSecret: known.isSecret, nameDisplayOrder: presentationData.nameDisplayOrder)))
            }
            if chats.isEmpty {
                let isSearching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                entries.append(TGHubExceptionsEntry(2, 0, .info(isSearching ? strings.deletedMessagesNotFound : strings.exceptionsNone)))
            } else {
                entries.append(TGHubExceptionsEntry(3, 0, .reset(title: strings.exceptionsResetAll, isDestructive: true, chats: chats, kind: kind)))
            }
            return (title: strings.chatExceptions, entries: entries)
        }
    }

    let controller = tghubExceptionsScreen(context: context, arguments: arguments, state: state)
    pushControllerImpl = { [weak controller] c in
        controller?.push(c)
    }
    presentControllerImpl = { [weak controller] c in
        controller?.present(c, in: .window(.root))
    }
    return controller
}

/// The exceptions of one chat: the choices of the chat's own menu.
private func tghubChatExceptionController(context: AccountContext, peerId: EnginePeer.Id) -> ViewController {
    let chatExceptions = context.account.tghubGhostMode!.chatExceptions
    let chatPeer = Atomic<EnginePeer?>(value: nil)
    var presentControllerImpl: ((ViewController) -> Void)?
    var navigationControllerImpl: (() -> NavigationController?)?

    let arguments = TGHubExceptionsArguments(context: context, choose: { kind, mode in
        let _ = chatExceptions.update(peerId: peerId, { exception in
            var exception = exception
            exception[keyPath: kind.keyPath] = mode
            return exception
        }).start()
    }, reset: { chats, kind in
        tghubResetExceptions(context: context, chats: chats, kind: kind, alwaysAsks: false, present: { c in
            presentControllerImpl?(c)
        })
    }, openChat: {
        guard let peer = chatPeer.with({ $0 }), let navigationController = navigationControllerImpl?() else {
            return
        }
        context.sharedContext.navigateToChatController(NavigateToChatControllerParams(navigationController: navigationController, context: context, chatLocation: .peer(peer)))
    })

    let listed = chatExceptions.exceptions()
    |> map { exceptions -> TGHubChatException in
        return exceptions.exception(peerId)
    }
    |> distinctUntilChanged
    |> mapToSignal { exception -> Signal<[TGHubListedChat], NoError> in
        return tghubListedChats(context: context, [peerId: exception])
    }
    let state = listed
    |> map { listed -> (PresentationData) -> (title: String, entries: [TGHubExceptionsEntry]) in
        return { presentationData in
            let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
            guard let shown = listed.first else {
                return (title: strings.chatExceptions, entries: [])
            }
            let _ = chatPeer.swap(shown.peer?.peer)
            let chat = shown.chat(presentationData)
            var entries: [TGHubExceptionsEntry] = []
            for (index, kind) in shown.kinds.enumerated() {
                let section = ItemListSectionId(index)
                entries.append(TGHubExceptionsEntry(section, 0, .header(strings.exceptionTitle(kind).uppercased())))
                for mode in TGHubExceptionMode.allCases {
                    entries.append(TGHubExceptionsEntry(section, 1 + Int(mode.rawValue), .choice(kind, mode, title: strings.exceptionMode(kind, mode), isOn: chat.exception[keyPath: kind.keyPath] == mode)))
                }
            }
            if chat.exception.has(nil) {
                entries.append(TGHubExceptionsEntry(10, 0, .reset(title: strings.exceptionReset, isDestructive: false, chats: [chat], kind: nil)))
            }
            if shown.peer?.peer != nil {
                entries.append(TGHubExceptionsEntry(10, 1, .openChat(strings.exceptionOpenChat)))
            }
            let title = chat.name ?? strings.unknownChat(peerId)
            return (title: title.isEmpty ? strings.chatExceptions : title, entries: entries)
        }
    }

    let controller = tghubExceptionsScreen(context: context, arguments: arguments, state: state)
    presentControllerImpl = { [weak controller] c in
        controller?.present(c, in: .window(.root))
    }
    navigationControllerImpl = { [weak controller] in
        return controller?.navigationController as? NavigationController
    }
    return controller
}
