import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import TelegramUIPreferences
import ItemListUI
import PresentationDataUtils
import AccountContext

// TGHub: Settings ▸ TGHub ▸ Message saving ▸ "Save media", and the screen of each kind of chat there: what is saved and
// what is downloaded at once. Per account. Behaviour: docs/spec/media-download.md in the TGHub repository.

extension TGHubMediaChatKind {
    func title(_ strings: TGHubStrings) -> String {
        switch self {
        case .privateChats:
            return strings.inPrivateChats
        case .privateGroups:
            return strings.inPrivateGroups
        case .publicGroups:
            return strings.inPublicGroups
        case .privateChannels:
            return strings.inPrivateChannels
        case .publicChannels:
            return strings.inPublicChannels
        }
    }
}

private struct TGHubMediaSavingEntry: ItemListNodeEntry {
    enum Content: Equatable {
        case header(String)
        case footer(String)
        case saveMedia(title: String, value: Bool)
        case chats(TGHubMediaChatKind, title: String, text: String, value: Bool)
        case wifiOnly(title: String, value: Bool)
        case save(TGHubMediaKinds, title: String, value: Bool)
        case ahead(TGHubMediaKinds, title: String, value: Bool, isEnabled: Bool)
        case limit(title: String, label: String)
    }

    let section: ItemListSectionId
    let stableId: Int32
    let content: Content

    static func <(lhs: TGHubMediaSavingEntry, rhs: TGHubMediaSavingEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! TGHubMediaSavingArguments
        switch self.content {
        case let .header(text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: self.section)
        case let .footer(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case let .saveMedia(title, value):
            return self.toggle(presentationData, title: title, value: value, arguments: arguments, { settings, value in
                settings.saveMedia = value
            })
        case let .chats(kind, title, text, value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: title, text: text, value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.update { settings in
                    if value {
                        settings.mediaIn.insert(kind.rawValue)
                    } else {
                        settings.mediaIn.remove(kind.rawValue)
                    }
                }
            }, action: {
                arguments.open(kind)
            })
        case let .wifiOnly(title, value):
            return self.toggle(presentationData, title: title, value: value, arguments: arguments, { settings, value in
                settings.mediaAheadWifiOnly = value
            })
        case let .save(kind, title, value):
            return self.toggle(presentationData, title: title, value: value, arguments: arguments, { settings, value in
                settings.updateMedia(arguments.kind, { choice in
                    if value {
                        choice.skipped.subtract(kind)
                    } else {
                        choice.skipped.formUnion(kind)
                    }
                })
            })
        case let .ahead(kind, title, value, isEnabled):
            return self.toggle(presentationData, title: title, value: value, isEnabled: isEnabled, arguments: arguments, { settings, value in
                settings.updateMedia(arguments.kind, { choice in
                    if value {
                        choice.ahead.formUnion(kind)
                    } else {
                        choice.ahead.subtract(kind)
                    }
                })
            })
        case let .limit(title, label):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: label, sectionId: self.section, style: .blocks, action: {
                arguments.chooseLimit()
            })
        }
    }

    private func toggle(_ presentationData: ItemListPresentationData, title: String, value: Bool, isEnabled: Bool = true, arguments: TGHubMediaSavingArguments, _ f: @escaping (inout TGHubMessageHistorySettings, Bool) -> Void) -> ListViewItem {
        return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: title, value: value, enabled: isEnabled, maximumNumberOfLines: 2, sectionId: self.section, style: .blocks, updated: { value in
            arguments.update { settings in
                f(&settings, value)
            }
        })
    }
}

private final class TGHubMediaSavingArguments {
    /// The kind of chat whose screen this is; of no account on the first screen.
    let kind: TGHubMediaChatKind
    let update: (@escaping (inout TGHubMessageHistorySettings) -> Void) -> Void
    let open: (TGHubMediaChatKind) -> Void
    let chooseLimit: () -> Void

    init(kind: TGHubMediaChatKind = .privateChats, update: @escaping (@escaping (inout TGHubMessageHistorySettings) -> Void) -> Void, open: @escaping (TGHubMediaChatKind) -> Void = { _ in }, chooseLimit: @escaping () -> Void = {}) {
        self.kind = kind
        self.update = update
        self.open = open
        self.chooseLimit = chooseLimit
    }
}

/// Numbers the rows in the order they are added.
private struct TGHubMediaSavingEntries {
    private(set) var entries: [TGHubMediaSavingEntry] = []
    private var section: ItemListSectionId = 0

    mutating func startSection() {
        self.section += 1
    }

    /// `at`: the row's number, where rows before it come and go.
    mutating func add(_ content: TGHubMediaSavingEntry.Content, at id: Int32) {
        self.entries.append(TGHubMediaSavingEntry(section: self.section, stableId: id, content: content))
    }
}

private func tghubMediaChatsEntries(strings: TGHubStrings, settings: TGHubMessageHistorySettings, isAutoDownloadOff: Bool) -> [TGHubMediaSavingEntry] {
    var result = TGHubMediaSavingEntries()
    result.add(.saveMedia(title: strings.saveMedia, value: settings.saveMedia), at: 0)
    result.startSection()
    for (i, kind) in TGHubMediaChatKind.allCases.enumerated() {
        let isOn = settings.mediaIn.contains(kind.rawValue)
        result.add(.chats(kind, title: kind.title(strings), text: settings.savesMedia(in: kind) ? strings.mediaSummary(settings.media(kind)) : strings.mediaNotSaved, value: isOn), at: 10 + Int32(i))
    }
    result.startSection()
    result.add(.wifiOnly(title: strings.mediaAheadWifiOnly, value: settings.mediaAheadWifiOnly), at: 20)
    if isAutoDownloadOff {
        result.add(.footer(strings.mediaAheadOff), at: 21)
    }
    return result.entries
}

private func tghubMediaKindsEntries(strings: TGHubStrings, choice: TGHubMediaChoice, isAutoDownloadOff: Bool) -> [TGHubMediaSavingEntry] {
    var result = TGHubMediaSavingEntries()
    result.add(.header(strings.mediaSave.uppercased()), at: 0)
    for (i, kind) in TGHubMediaKinds.listed.enumerated() {
        result.add(.save(kind, title: strings.mediaKind(kind), value: choice.saves(kind)), at: 1 + Int32(i))
    }
    result.add(.footer(strings.mediaSaveFooter), at: 9)
    result.startSection()
    result.add(.header(strings.mediaAhead.uppercased()), at: 10)
    for (i, kind) in TGHubMediaKinds.listed.enumerated() {
        result.add(.ahead(kind, title: strings.mediaKind(kind), value: choice.downloadsAhead(kind), isEnabled: choice.saves(kind)), at: 11 + Int32(i))
    }
    result.add(.footer(strings.mediaAheadFooter + (isAutoDownloadOff ? "\n\n" + strings.mediaAheadOff : "")), at: 19)
    result.startSection()
    result.add(.limit(title: strings.mediaAheadLimit, label: strings.mediaLimit(choice.limit)), at: 20)
    result.add(.footer(strings.mediaAheadLimitFooter), at: 21)
    return result.entries
}

/// Whether Telegram's own auto-download is off altogether for the network in use: then nothing is downloaded at once here
/// either.
private func tghubIsAutoDownloadOff(context: AccountContext) -> Signal<Bool, NoError> {
    return combineLatest(context.sharedContext.automaticMediaDownloadSettings, context.account.networkType)
    |> map { settings, networkType -> Bool in
        switch MediaAutoDownloadNetworkType(networkType) {
        case .wifi:
            return !settings.wifi.enabled
        case .cellular:
            return !settings.cellular.enabled
        }
    }
    |> distinctUntilChanged
}

private func tghubMediaSavingController(context: AccountContext, arguments: TGHubMediaSavingArguments, title: @escaping (TGHubStrings) -> String, entries: @escaping (TGHubStrings, TGHubMessageHistorySettings, Bool) -> [TGHubMediaSavingEntry]) -> ItemListController {
    let signal = combineLatest(queue: .mainQueue(),
        context.sharedContext.presentationData,
        context.account.tghubMessageHistory.settings(),
        tghubIsAutoDownloadOff(context: context)
    )
    |> map { presentationData, settings, isAutoDownloadOff -> (ItemListControllerState, (ItemListNodeState, Any)) in
        var presentationData = presentationData
        presentationData = presentationData.withUpdated(theme: presentationData.theme.withModalBlocksBackground())
        let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)

        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(title(strings)), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: entries(strings, settings, isAutoDownloadOff), style: .blocks, animateChanges: true)
        return (controllerState, (listState, arguments))
    }
    return ItemListController(context: context, state: signal)
}

private func tghubUpdateMediaSaving(context: AccountContext, _ f: @escaping (inout TGHubMessageHistorySettings) -> Void) {
    let _ = context.account.tghubMessageHistory.updateSettings({ settings in
        var settings = settings
        f(&settings)
        return settings
    }).start()
}

func tghubMediaSavingController(context: AccountContext) -> ViewController {
    var pushControllerImpl: ((ViewController) -> Void)?
    let arguments = TGHubMediaSavingArguments(update: { f in
        tghubUpdateMediaSaving(context: context, f)
    }, open: { kind in
        pushControllerImpl?(tghubMediaKindsController(context: context, kind: kind))
    })
    let controller = tghubMediaSavingController(context: context, arguments: arguments, title: { $0.saveMedia }, entries: { strings, settings, isAutoDownloadOff in
        return tghubMediaChatsEntries(strings: strings, settings: settings, isAutoDownloadOff: isAutoDownloadOff)
    })
    pushControllerImpl = { [weak controller] c in
        controller?.push(c)
    }
    return controller
}

private func tghubMediaKindsController(context: AccountContext, kind: TGHubMediaChatKind) -> ViewController {
    var presentControllerImpl: ((ViewController) -> Void)?
    let arguments = TGHubMediaSavingArguments(kind: kind, update: { f in
        tghubUpdateMediaSaving(context: context, f)
    }, chooseLimit: {
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
        let actionSheet = ActionSheetController(presentationData: presentationData)
        let dismissAction: () -> Void = { [weak actionSheet] in
            actionSheet?.dismissAnimated()
        }
        let current = context.account.tghubMessageHistory.current.media(kind).limit
        var items: [ActionSheetItem] = [ActionSheetTextItem(title: strings.mediaAheadLimit)]
        for value in TGHubMediaChoice.limits {
            items.append(ActionSheetButtonItem(title: (value == current ? "✓ " : "") + strings.mediaLimit(value), color: .accent, action: {
                dismissAction()
                tghubUpdateMediaSaving(context: context, { settings in
                    settings.updateMedia(kind, { $0.limit = value })
                })
            }))
        }
        actionSheet.setItemGroups([
            ActionSheetItemGroup(items: items),
            ActionSheetItemGroup(items: [ActionSheetButtonItem(title: presentationData.strings.Common_Cancel, action: { dismissAction() })])
        ])
        presentControllerImpl?(actionSheet)
    })
    let controller = tghubMediaSavingController(context: context, arguments: arguments, title: { kind.title($0) }, entries: { strings, settings, isAutoDownloadOff in
        return tghubMediaKindsEntries(strings: strings, choice: settings.media(kind), isAutoDownloadOff: isAutoDownloadOff)
    })
    presentControllerImpl = { [weak controller] c in
        controller?.present(c, in: .window(.root), with: ViewControllerPresentationArguments(presentationAnimation: .modalSheet))
    }
    return controller
}
