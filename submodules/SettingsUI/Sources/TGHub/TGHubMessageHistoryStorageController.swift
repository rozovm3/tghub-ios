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

// TGHub: Settings ▸ TGHub ▸ Message history ▸ "Storage usage": what the deleted message history keeps, by chat and by
// kind, and clearing the chosen kinds in one chat or in all of them (TGHubMessageHistoryStorage.swift). Only TGHub's own
// copies are cleared, never the chats' messages.

private extension TGHubSavedKind {
    func title(_ strings: TGHubStrings) -> String {
        switch self {
        case .photos:
            return strings.kindPhotos
        case .videos:
            return strings.kindVideos
        case .files:
            return strings.kindFiles
        case .voice:
            return strings.kindVoice
        case .music:
            return strings.kindMusic
        case .gifs:
            return strings.kindGifs
        case .text:
            return strings.kindText
        }
    }
}

private final class TGHubStorageArguments {
    let toggleKind: (TGHubSavedKind) -> Void
    let clear: (EnginePeer.Id?, String) -> Void

    init(toggleKind: @escaping (TGHubSavedKind) -> Void, clear: @escaping (EnginePeer.Id?, String) -> Void) {
        self.toggleKind = toggleKind
        self.clear = clear
    }
}

private enum TGHubStorageEntry: ItemListNodeEntry {
    case kindsHeader(String)
    case kind(Int, TGHubSavedKind, String, String, Bool)
    case chatsHeader(String)
    case all(String, String)
    case chat(Int, EnginePeer.Id, String, String)
    case info(String)

    var section: ItemListSectionId {
        switch self {
        case .kindsHeader, .kind:
            return 0
        case .chatsHeader, .all, .chat, .info:
            return 1
        }
    }

    var stableId: Int {
        switch self {
        case .kindsHeader:
            return 0
        case let .kind(index, _, _, _, _):
            return 1 + index
        case .chatsHeader:
            return 100
        case .all:
            return 101
        case .info:
            return 100000
        case let .chat(index, _, _, _):
            return 200 + index
        }
    }

    static func <(lhs: TGHubStorageEntry, rhs: TGHubStorageEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    static func ==(lhs: TGHubStorageEntry, rhs: TGHubStorageEntry) -> Bool {
        switch lhs {
        case let .kindsHeader(text):
            if case .kindsHeader(text) = rhs {
                return true
            }
            return false
        case let .kind(index, kind, title, label, checked):
            if case .kind(index, kind, title, label, checked) = rhs {
                return true
            }
            return false
        case let .chatsHeader(text):
            if case .chatsHeader(text) = rhs {
                return true
            }
            return false
        case let .all(title, label):
            if case .all(title, label) = rhs {
                return true
            }
            return false
        case let .chat(index, peerId, title, label):
            if case .chat(index, peerId, title, label) = rhs {
                return true
            }
            return false
        case let .info(text):
            if case .info(text) = rhs {
                return true
            }
            return false
        }
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! TGHubStorageArguments
        switch self {
        case let .kindsHeader(text), let .chatsHeader(text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: self.section)
        case let .kind(_, kind, title, label, checked):
            return ItemListCheckboxItem(presentationData: presentationData, systemStyle: .glass, title: title, subtitle: label.isEmpty ? nil : label, style: .left, checked: checked, zeroSeparatorInsets: false, sectionId: self.section, action: {
                arguments.toggleKind(kind)
            })
        case let .all(title, label):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: label, sectionId: self.section, style: .blocks, action: {
                arguments.clear(nil, title)
            })
        case let .chat(_, peerId, title, label):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: label, sectionId: self.section, style: .blocks, action: {
                arguments.clear(peerId, title)
            })
        case let .info(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        }
    }
}

public func tghubMessageHistoryStorageController(context: AccountContext) -> ViewController {
    let messageHistory = context.account.tghubMessageHistory!
    let usagePromise = Promise<[TGHubSavedChatUsage]>()
    let reload: () -> Void = {
        usagePromise.set(messageHistory.usage())
    }
    reload()
    // Media is chosen to start with; whole messages only when asked.
    let initialKinds = Set(TGHubSavedKind.allCases.filter { $0 != .text })
    let kindsValue = Atomic<Set<TGHubSavedKind>>(value: initialKinds)
    let kinds = ValuePromise<Set<TGHubSavedKind>>(initialKinds, ignoreRepeated: true)

    var presentControllerImpl: ((ViewController) -> Void)?

    let arguments = TGHubStorageArguments(toggleKind: { kind in
        kinds.set(kindsValue.modify { value in
            var value = value
            if value.contains(kind) {
                value.remove(kind)
            } else {
                value.insert(kind)
            }
            return value
        })
    }, clear: { peerId, title in
        let selected = kindsValue.with { $0 }
        if selected.isEmpty {
            return
        }
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
        presentControllerImpl?(textAlertController(context: context, title: nil, text: strings.clearConfirmation(title), actions: [
            TextAlertAction(type: .genericAction, title: presentationData.strings.Common_Cancel, action: {}),
            TextAlertAction(type: .destructiveAction, title: strings.clearSelected, action: {
                let _ = (messageHistory.clear(peerIds: peerId.map { [$0] }, kinds: selected)
                |> deliverOnMainQueue).start(completed: {
                    reload()
                })
            })
        ]))
    })

    let signal = combineLatest(queue: .mainQueue(),
        context.sharedContext.presentationData,
        usagePromise.get(),
        kinds.get()
    )
    |> map { presentationData, usage, kinds -> (ItemListControllerState, (ItemListNodeState, Any)) in
        var presentationData = presentationData
        presentationData = presentationData.withUpdated(theme: presentationData.theme.withModalBlocksBackground())
        let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
        let formatting = DataSizeStringFormatting(presentationData: presentationData)
        let sizeString: (Int64) -> String = { size in
            return dataSizeString(size, formatting: formatting)
        }

        var entries: [TGHubStorageEntry] = []
        if usage.isEmpty {
            entries.append(.info(strings.storageUsageEmpty))
        } else {
            entries.append(.kindsHeader(strings.storageKinds.uppercased()))
            for (index, kind) in TGHubSavedKind.allCases.enumerated() {
                let bytes = usage.reduce(Int64(0)) { $0 + ($1.bytes[kind] ?? 0) }
                entries.append(.kind(index, kind, kind.title(strings), bytes > 0 ? sizeString(bytes) : "", kinds.contains(kind)))
            }
            entries.append(.chatsHeader(strings.storageUsage.uppercased()))
            let total = usage.reduce(Int64(0)) { $0 + $1.totalBytes }
            let count = usage.reduce(0) { $0 + $1.messageCount }
            entries.append(.all(strings.storageAllChats, "\(sizeString(total)) · \(count)"))
            for (index, chat) in usage.enumerated() {
                let title = chat.peer.displayTitle(strings: presentationData.strings, displayOrder: presentationData.nameDisplayOrder)
                entries.append(.chat(index, chat.peer.id, title, "\(sizeString(chat.totalBytes)) · \(chat.messageCount)"))
            }
            entries.append(.info(strings.storageUsageFooter))
        }

        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(strings.storageUsage), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: entries, style: .blocks, animateChanges: false)
        return (controllerState, (listState, arguments))
    }

    let controller = ItemListController(context: context, state: signal)
    presentControllerImpl = { [weak controller] c in
        controller?.present(c, in: .window(.root))
    }
    return controller
}
