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

// TGHub: Settings ▸ TGHub ▸ Message saving ▸ "Storage usage": what the deleted message history keeps, as a diagram by
// kind, the kinds with sizes and checkboxes, and below them tabs (private, groups, channels) with the chats by size. A
// chat opens the same screen for itself alone. Clearing goes through TGHubMessageHistoryStorage.swift and touches only
// TGHub's own copies, never the chats' messages.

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
            return strings.kindTextAndVersions
        }
    }

    /// The diagram's color for the kind.
    var color: UIColor {
        switch self {
        case .photos:
            return UIColor(rgb: 0x007aff)
        case .videos:
            return UIColor(rgb: 0xaf52de)
        case .files:
            return UIColor(rgb: 0x34c759)
        case .voice:
            return UIColor(rgb: 0xff9500)
        case .music:
            return UIColor(rgb: 0xff3b30)
        case .gifs:
            return UIColor(rgb: 0xffcc00)
        case .text:
            return UIColor(rgb: 0x8e8e93)
        }
    }

    /// The circle emoji that matches the color, in front of the kind's title.
    var marker: String {
        switch self {
        case .photos:
            return "\u{1F535}"
        case .videos:
            return "\u{1F7E3}"
        case .files:
            return "\u{1F7E2}"
        case .voice:
            return "\u{1F7E0}"
        case .music:
            return "\u{1F534}"
        case .gifs:
            return "\u{1F7E1}"
        case .text:
            return "\u{26AA}"
        }
    }
}

private func tghubStorageTabIndex(_ kind: TGHubChatKind) -> Int {
    switch kind {
    case .privateChats:
        return 0
    case .groups:
        return 1
    case .channels:
        return 2
    }
}

private final class TGHubStorageArguments {
    let toggleKind: (TGHubSavedKind) -> Void
    let selectTab: (Int) -> Void
    let openChat: (EnginePeer.Id) -> Void
    let clear: (String) -> Void

    init(toggleKind: @escaping (TGHubSavedKind) -> Void, selectTab: @escaping (Int) -> Void, openChat: @escaping (EnginePeer.Id) -> Void, clear: @escaping (String) -> Void) {
        self.toggleKind = toggleKind
        self.selectTab = selectTab
        self.openChat = openChat
        self.clear = clear
    }
}

private enum TGHubStorageEntry: ItemListNodeEntry {
    case pie([TGHubPieSegment], String, String)
    case kindsHeader(String)
    case kind(Int, TGHubSavedKind, String, String, Bool)
    case clear(String, Bool, String)
    case tabs([String], Int)
    case chat(Int, EnginePeer.Id, String, String)
    case info(String)

    var section: ItemListSectionId {
        switch self {
        case .pie:
            return 0
        case .kindsHeader, .kind, .clear:
            return 1
        case .tabs, .chat, .info:
            return 2
        }
    }

    var stableId: Int {
        switch self {
        case .pie:
            return 0
        case .kindsHeader:
            return 1
        case let .kind(index, _, _, _, _):
            return 10 + index
        case .clear:
            return 30
        case .tabs:
            return 40
        case let .chat(index, _, _, _):
            return 100 + index
        case .info:
            return 100000
        }
    }

    static func <(lhs: TGHubStorageEntry, rhs: TGHubStorageEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    static func ==(lhs: TGHubStorageEntry, rhs: TGHubStorageEntry) -> Bool {
        switch lhs {
        case let .pie(segments, title, subtitle):
            if case .pie(segments, title, subtitle) = rhs {
                return true
            }
            return false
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
        case let .clear(title, enabled, confirmTitle):
            if case .clear(title, enabled, confirmTitle) = rhs {
                return true
            }
            return false
        case let .tabs(titles, selected):
            if case .tabs(titles, selected) = rhs {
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
        case let .pie(segments, title, subtitle):
            return TGHubStoragePieItem(systemStyle: .glass, theme: presentationData.theme, sectionId: self.section, segments: segments, title: title, subtitle: subtitle)
        case let .kindsHeader(text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: self.section)
        case let .kind(_, kind, title, label, checked):
            return ItemListCheckboxItem(presentationData: presentationData, systemStyle: .glass, title: title, subtitle: label.isEmpty ? nil : label, style: .left, checked: checked, zeroSeparatorInsets: false, sectionId: self.section, action: {
                arguments.toggleKind(kind)
            })
        case let .clear(title, enabled, confirmTitle):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: enabled ? .destructive : .disabled, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                if enabled {
                    arguments.clear(confirmTitle)
                }
            })
        case let .tabs(titles, selected):
            return TGHubStorageSegmentedItem(systemStyle: .glass, theme: presentationData.theme, sectionId: self.section, titles: titles, selectedIndex: selected, updated: { index in
                arguments.selectTab(index)
            })
        case let .chat(_, peerId, title, label):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: label, sectionId: self.section, style: .blocks, action: {
                arguments.openChat(peerId)
            })
        case let .info(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        }
    }
}

/// With TGHub Sync on, clearing media: on this device alone, where the server keeps it, or everywhere. `peerIds`: nil for
/// all chats. `updated`: something was cleared.
private func tghubAskClearingMedia(context: AccountContext, peerIds: [EnginePeer.Id]?, kinds: Set<TGHubSavedKind>, present: @escaping (ViewController) -> Void, updated: @escaping () -> Void) {
    let messageHistory = context.account.tghubMessageHistory!
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
    let formatting = DataSizeStringFormatting(presentationData: presentationData)

    let deleteLeft: (TGHubClearedHere) -> Void = { cleared in
        present(tghubSyncQuestion(context: context, title: strings.syncDeleteLeft, text: strings.syncDeleteLeftText(cleared.leftCount), answer: presentationData.strings.Common_Delete, isDestructive: true, action: {
            let _ = (messageHistory.deleteLeftOnThisDevice(cleared, kinds: kinds)
            |> deliverOnMainQueue).start(completed: updated)
        }))
    }
    let clearHere: () -> Void = {
        let _ = (messageHistory.clearOnThisDevice(peerIds: peerIds, kinds: kinds, isCounting: false)
        |> deliverOnMainQueue).start(next: { cleared in
            updated()
            if let cleared, let left = strings.syncClearHereLeft(notYet: cleared.notYet, never: cleared.never) {
                present(textAlertController(context: context, title: nil, text: left, actions: [
                    TextAlertAction(type: .destructiveAction, title: strings.syncDeleteLeft, action: {
                        deleteLeft(cleared)
                    }),
                    TextAlertAction(type: .defaultAction, title: presentationData.strings.Common_OK, action: {})
                ], actionLayout: .vertical))
            }
        })
    }

    let _ = (messageHistory.clearOnThisDevice(peerIds: peerIds, kinds: kinds, isCounting: true)
    |> deliverOnMainQueue).start(next: { found in
        // What the server has is known for certain only while there is a connection to it.
        let status = context.account.tghubSync?.currentState.status
        let isReachable = status == .upToDate || status == .syncing
        var lines: [String] = []
        var actions: [TextAlertAction] = []
        if !isReachable {
            lines.append(strings.syncClearHereOffline)
        } else if let found {
            if found.count > 0 {
                lines.append(strings.syncClearHereText(found.count, dataSizeString(found.bytes, formatting: formatting)))
                actions.append(TextAlertAction(type: .genericAction, title: strings.syncClearHere, action: clearHere))
            } else {
                lines.append(strings.syncClearHereNothing)
            }
            if let left = strings.syncClearHereLeft(notYet: found.notYet, never: found.never) {
                lines.append(left)
                if found.count == 0 {
                    actions.append(TextAlertAction(type: .destructiveAction, title: strings.syncDeleteLeft, action: {
                        deleteLeft(found)
                    }))
                }
            }
        }
        actions.append(TextAlertAction(type: .destructiveAction, title: strings.syncDeleteEverywhere, action: {
            present(tghubSyncQuestion(context: context, title: strings.syncDeleteEverywhere, text: strings.syncDeleteEverywhereText, answer: presentationData.strings.Common_Delete, isDestructive: true, action: {
                let _ = (messageHistory.clear(peerIds: peerIds, kinds: kinds, erasing: .everywhere)
                |> deliverOnMainQueue).start(completed: updated)
            }))
        }))
        actions.append(TextAlertAction(type: .defaultAction, title: presentationData.strings.Common_Cancel, action: {}))
        present(textAlertController(context: context, title: strings.clearSelected, text: lines.joined(separator: "\n\n"), actions: actions, actionLayout: .vertical))
    })
}

/// The storage screen: of everything TGHub kept when `peerId` is nil, of one chat otherwise.
public func tghubMessageHistoryStorageController(context: AccountContext, peerId: EnginePeer.Id? = nil) -> ViewController {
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
    let tab = ValuePromise<Int>(0, ignoreRepeated: true)

    var presentControllerImpl: ((ViewController) -> Void)?
    var pushControllerImpl: ((ViewController) -> Void)?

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
    }, selectTab: { index in
        tab.set(index)
    }, openChat: { openedPeerId in
        pushControllerImpl?(tghubMessageHistoryStorageController(context: context, peerId: openedPeerId))
    }, clear: { title in
        let selected = kindsValue.with { $0 }
        if selected.isEmpty {
            return
        }
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
        if !selected.contains(.text), let sync = context.account.tghubSync, sync.currentState.connection == .connected {
            tghubAskClearingMedia(context: context, peerIds: peerId.map { [$0] }, kinds: selected, present: { c in
                presentControllerImpl?(c)
            }, updated: {
                reload()
            })
            return
        }
        tghubAskErasing(context: context, text: strings.clearConfirmation(title), answer: strings.clearSelected, present: { c in
            presentControllerImpl?(c)
        }, action: { erasing in
            let _ = (messageHistory.clear(peerIds: peerId.map { [$0] }, kinds: selected, erasing: erasing)
            |> deliverOnMainQueue).start(completed: {
                reload()
            })
        })
    })

    let signal = combineLatest(queue: .mainQueue(),
        context.sharedContext.presentationData,
        usagePromise.get(),
        kinds.get(),
        tab.get()
    )
    |> map { presentationData, allUsage, kinds, tab -> (ItemListControllerState, (ItemListNodeState, Any)) in
        var presentationData = presentationData
        presentationData = presentationData.withUpdated(theme: presentationData.theme.withModalBlocksBackground())
        let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
        let formatting = DataSizeStringFormatting(presentationData: presentationData)
        let sizeString: (Int64) -> String = { size in
            return dataSizeString(size, formatting: formatting)
        }

        // All the chats, or the one this screen is for.
        let usage: [TGHubSavedChatUsage]
        if let peerId = peerId {
            usage = allUsage.filter { $0.peer.id == peerId }
        } else {
            usage = allUsage
        }

        var screenTitle = strings.storageUsage
        var confirmTitle = strings.storageAllChats
        if peerId != nil, let chat = usage.first {
            let title = chat.peer.displayTitle(strings: presentationData.strings, displayOrder: presentationData.nameDisplayOrder)
            screenTitle = title
            confirmTitle = title
        }

        var entries: [TGHubStorageEntry] = []
        if usage.isEmpty {
            entries.append(.info(strings.storageUsageEmpty))
        } else {
            var segments: [TGHubPieSegment] = []
            var bytesByKind: [TGHubSavedKind: Int64] = [:]
            for kind in TGHubSavedKind.allCases {
                let bytes = usage.reduce(Int64(0)) { $0 + ($1.bytes[kind] ?? 0) }
                bytesByKind[kind] = bytes
                segments.append(TGHubPieSegment(value: bytes, color: kind.color))
            }
            let total = usage.reduce(Int64(0)) { $0 + $1.totalBytes }
            entries.append(.pie(segments, sizeString(total), strings.storageTotalTitle))

            entries.append(.kindsHeader(strings.storageKinds.uppercased()))
            for (index, kind) in TGHubSavedKind.allCases.enumerated() {
                let bytes = bytesByKind[kind] ?? 0
                entries.append(.kind(index, kind, "\(kind.marker) \(kind.title(strings))", bytes > 0 ? sizeString(bytes) : "", kinds.contains(kind)))
            }
            entries.append(.clear(strings.clearSelected, !kinds.isEmpty, confirmTitle))

            if peerId == nil {
                let tabTitles = [strings.storageTabPrivate, strings.storageTabGroups, strings.storageTabChannels]
                entries.append(.tabs(tabTitles, tab))
                var index = 0
                for chat in usage where tghubStorageTabIndex(chat.chatKind) == tab {
                    let title = chat.peer.displayTitle(strings: presentationData.strings, displayOrder: presentationData.nameDisplayOrder)
                    entries.append(.chat(index, chat.peer.id, title, "\(sizeString(chat.totalBytes)) · \(chat.messageCount)"))
                    index += 1
                }
                if index == 0 {
                    entries.append(.info(strings.storageNoChatsInTab))
                } else {
                    entries.append(.info(strings.storageUsageFooter))
                }
            } else {
                entries.append(.info(strings.storageUsageFooter))
            }
        }

        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(screenTitle), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: entries, style: .blocks, animateChanges: false)
        return (controllerState, (listState, arguments))
    }

    let controller = ItemListController(context: context, state: signal)
    presentControllerImpl = { [weak controller] c in
        controller?.present(c, in: .window(.root))
    }
    pushControllerImpl = { [weak controller] c in
        controller?.push(c)
    }
    return controller
}
