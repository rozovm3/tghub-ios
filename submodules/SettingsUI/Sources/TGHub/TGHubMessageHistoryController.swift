import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import ItemListUI
import PresentationDataUtils
import AccountContext

// TGHub: Settings ▸ TGHub ▸ "Message saving", the settings of the history of deleted and edited messages, as AyuGram
// Android lays them out. Per account. Behaviour: docs/spec/message-history.md in the TGHub repository.

public let tghubMessageHistorySettingsIcon: UIImage? = renderSettingsIcon(name: "Item List/Icons/Delete", backgroundColors: [UIColor(rgb: 0xff9500)])

private extension TGHubChatKind {
    func title(_ strings: TGHubStrings) -> String {
        switch self {
        case .privateChats:
            return strings.inPrivateChats
        case .groups:
            return strings.inGroups
        case .channels:
            return strings.inChannels
        }
    }
}

extension TGHubRetention {
    func title(_ strings: TGHubStrings) -> String {
        switch self {
        case .forever:
            return strings.retentionForever
        case .year:
            return strings.retentionYear
        case .threeMonths:
            return strings.retentionThreeMonths
        case .month:
            return strings.retentionMonth
        case .week:
            return strings.retentionWeek
        }
    }
}

private enum TGHubExpandable: Hashable {
    case deleted
    case edits
}

private final class TGHubMessageHistoryControllerArguments {
    let update: (@escaping (TGHubMessageHistorySettings) -> TGHubMessageHistorySettings) -> Void
    let toggleExpanded: (TGHubExpandable) -> Void
    let chooseDeletedMark: () -> Void
    let chooseRetention: (TGHubChatKind) -> Void
    let openMedia: () -> Void
    let openStorageUsage: () -> Void
    let openExceptions: () -> Void

    init(update: @escaping (@escaping (TGHubMessageHistorySettings) -> TGHubMessageHistorySettings) -> Void, toggleExpanded: @escaping (TGHubExpandable) -> Void, chooseDeletedMark: @escaping () -> Void, chooseRetention: @escaping (TGHubChatKind) -> Void, openMedia: @escaping () -> Void, openStorageUsage: @escaping () -> Void, openExceptions: @escaping () -> Void) {
        self.update = update
        self.toggleExpanded = toggleExpanded
        self.chooseDeletedMark = chooseDeletedMark
        self.chooseRetention = chooseRetention
        self.openMedia = openMedia
        self.openStorageUsage = openStorageUsage
        self.openExceptions = openExceptions
    }
}

private enum TGHubMessageHistorySection: Int32 {
    case saving
    case options
    case appearance
    case storage
}

private enum TGHubMessageHistoryEntry: ItemListNodeEntry {
    case deleted(title: String, isOn: Bool, kinds: [(String, String, Bool)], isExpanded: Bool)
    case edits(title: String, isOn: Bool, kinds: [(String, String, Bool)], isExpanded: Bool)
    case media(title: String, label: String)
    case bots(String, Bool)
    case formatting(String, Bool)
    case reactions(String, Bool)
    case exceptions(title: String, label: String)
    case footer(String)
    case appearanceHeader(String)
    case useIcons(String, Bool)
    case deletedMark(String, String)
    case deletedMarks(String)
    case editedMark(String, String, String)
    case semiTransparent(String, Bool)
    case storageHeader(String)
    case retention(TGHubChatKind, String, String)
    case retentionFooter(String)
    case storageUsage(String)

    var section: ItemListSectionId {
        switch self {
        case .deleted, .edits:
            return TGHubMessageHistorySection.saving.rawValue
        case .media, .bots, .formatting, .reactions, .exceptions, .footer:
            return TGHubMessageHistorySection.options.rawValue
        case .appearanceHeader, .useIcons, .deletedMark, .deletedMarks, .editedMark, .semiTransparent:
            return TGHubMessageHistorySection.appearance.rawValue
        case .storageHeader, .retention, .retentionFooter, .storageUsage:
            return TGHubMessageHistorySection.storage.rawValue
        }
    }

    var stableId: Int32 {
        switch self {
        case .deleted:
            return 0
        case .edits:
            return 1
        case .media:
            return 2
        case .bots:
            return 3
        case .formatting:
            return 4
        case .reactions:
            return 5
        case .exceptions:
            return 6
        case .footer:
            return 7
        case .appearanceHeader:
            return 8
        case .useIcons:
            return 9
        case .deletedMark:
            return 10
        case .deletedMarks:
            return 11
        case .editedMark:
            return 12
        case .semiTransparent:
            return 13
        case .storageHeader:
            return 14
        case let .retention(kind, _, _):
            switch kind {
            case .privateChats:
                return 15
            case .groups:
                return 16
            case .channels:
                return 17
            }
        case .retentionFooter:
            return 18
        case .storageUsage:
            return 19
        }
    }

    private static func kindsEqual(_ lhs: [(String, String, Bool)], _ rhs: [(String, String, Bool)]) -> Bool {
        return lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 && $0.2 == $1.2 }
    }

    static func ==(lhs: TGHubMessageHistoryEntry, rhs: TGHubMessageHistoryEntry) -> Bool {
        switch lhs {
        case let .deleted(title, isOn, kinds, isExpanded):
            if case let .deleted(rhsTitle, rhsIsOn, rhsKinds, rhsIsExpanded) = rhs, title == rhsTitle, isOn == rhsIsOn, isExpanded == rhsIsExpanded, kindsEqual(kinds, rhsKinds) {
                return true
            }
            return false
        case let .edits(title, isOn, kinds, isExpanded):
            if case let .edits(rhsTitle, rhsIsOn, rhsKinds, rhsIsExpanded) = rhs, title == rhsTitle, isOn == rhsIsOn, isExpanded == rhsIsExpanded, kindsEqual(kinds, rhsKinds) {
                return true
            }
            return false
        case let .media(title, label):
            if case .media(title, label) = rhs {
                return true
            }
            return false
        case let .bots(text, value):
            if case .bots(text, value) = rhs {
                return true
            }
            return false
        case let .formatting(text, value):
            if case .formatting(text, value) = rhs {
                return true
            }
            return false
        case let .reactions(text, value):
            if case .reactions(text, value) = rhs {
                return true
            }
            return false
        case let .exceptions(title, label):
            if case .exceptions(title, label) = rhs {
                return true
            }
            return false
        case let .footer(text):
            if case .footer(text) = rhs {
                return true
            }
            return false
        case let .appearanceHeader(text):
            if case .appearanceHeader(text) = rhs {
                return true
            }
            return false
        case let .useIcons(text, value):
            if case .useIcons(text, value) = rhs {
                return true
            }
            return false
        case let .deletedMark(title, value):
            if case .deletedMark(title, value) = rhs {
                return true
            }
            return false
        case let .deletedMarks(title):
            if case .deletedMarks(title) = rhs {
                return true
            }
            return false
        case let .editedMark(title, value, placeholder):
            if case .editedMark(title, value, placeholder) = rhs {
                return true
            }
            return false
        case let .semiTransparent(text, value):
            if case .semiTransparent(text, value) = rhs {
                return true
            }
            return false
        case let .storageHeader(text):
            if case .storageHeader(text) = rhs {
                return true
            }
            return false
        case let .retention(kind, title, label):
            if case .retention(kind, title, label) = rhs {
                return true
            }
            return false
        case let .retentionFooter(text):
            if case .retentionFooter(text) = rhs {
                return true
            }
            return false
        case let .storageUsage(text):
            if case .storageUsage(text) = rhs {
                return true
            }
            return false
        }
    }

    static func <(lhs: TGHubMessageHistoryEntry, rhs: TGHubMessageHistoryEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    private func expandableItem(presentationData: ItemListPresentationData, arguments: TGHubMessageHistoryControllerArguments, which: TGHubExpandable, title: String, isOn: Bool, kinds: [(String, String, Bool)], isExpanded: Bool, toggle: @escaping (TGHubMessageHistorySettings, Bool) -> TGHubMessageHistorySettings, toggleKind: @escaping (TGHubMessageHistorySettings, String) -> TGHubMessageHistorySettings) -> ListViewItem {
        return ItemListExpandableSwitchItem(presentationData: presentationData, systemStyle: .glass, title: title, value: isOn, isExpanded: isExpanded, subItems: kinds.map { kind in
            return ItemListExpandableSwitchItem.SubItem(id: AnyHashable(kind.0), title: kind.1, isSelected: kind.2, isEnabled: true)
        }, sectionId: self.section, style: .blocks, updated: { value in
            arguments.update({ settings in
                return toggle(settings, value)
            })
        }, selectAction: {
            arguments.toggleExpanded(which)
        }, subAction: { item in
            guard let rawValue = item.id.base as? String else {
                return
            }
            arguments.update({ settings in
                return toggleKind(settings, rawValue)
            })
        })
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! TGHubMessageHistoryControllerArguments
        switch self {
        case let .deleted(title, isOn, kinds, isExpanded):
            return self.expandableItem(presentationData: presentationData, arguments: arguments, which: .deleted, title: title, isOn: isOn, kinds: kinds, isExpanded: isExpanded, toggle: { settings, value in
                var settings = settings
                settings.saveDeleted = value
                return settings
            }, toggleKind: { settings, rawValue in
                var settings = settings
                if settings.deletedIn.contains(rawValue) {
                    settings.deletedIn.remove(rawValue)
                } else {
                    settings.deletedIn.insert(rawValue)
                }
                return settings
            })
        case let .edits(title, isOn, kinds, isExpanded):
            return self.expandableItem(presentationData: presentationData, arguments: arguments, which: .edits, title: title, isOn: isOn, kinds: kinds, isExpanded: isExpanded, toggle: { settings, value in
                var settings = settings
                settings.saveEdits = value
                return settings
            }, toggleKind: { settings, rawValue in
                var settings = settings
                if settings.editsIn.contains(rawValue) {
                    settings.editsIn.remove(rawValue)
                } else {
                    settings.editsIn.insert(rawValue)
                }
                return settings
            })
        case let .media(title, label):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: label, sectionId: self.section, style: .blocks, action: {
                arguments.openMedia()
            })
        case let .bots(text, value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: text, value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.update({ settings in
                    var settings = settings
                    settings.saveInBots = value
                    return settings
                })
            })
        case let .formatting(text, value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: text, value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.update({ settings in
                    var settings = settings
                    settings.saveFormatting = value
                    return settings
                })
            })
        case let .reactions(text, value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: text, value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.update({ settings in
                    var settings = settings
                    settings.saveReactions = value
                    return settings
                })
            })
        case let .exceptions(title, label):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: label, sectionId: self.section, style: .blocks, action: {
                arguments.openExceptions()
            })
        case let .footer(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case let .appearanceHeader(text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: self.section)
        case let .useIcons(text, value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: text, value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.update({ settings in
                    var settings = settings
                    settings.useIcons = value
                    return settings
                })
            })
        case let .deletedMark(title, value):
            return ItemListSingleLineInputItem(presentationData: presentationData, systemStyle: .glass, title: NSAttributedString(string: title, textColor: presentationData.theme.list.itemPrimaryTextColor), text: value, placeholder: "", type: .regular(capitalization: false, autocorrection: false), spacing: 10.0, maxLength: 16, sectionId: self.section, textUpdated: { text in
                arguments.update({ settings in
                    var settings = settings
                    settings.deletedMark = text
                    return settings
                })
            }, action: {})
        case let .deletedMarks(title):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: "", sectionId: self.section, style: .blocks, action: {
                arguments.chooseDeletedMark()
            })
        case let .editedMark(title, value, placeholder):
            return ItemListSingleLineInputItem(presentationData: presentationData, systemStyle: .glass, title: NSAttributedString(string: title, textColor: presentationData.theme.list.itemPrimaryTextColor), text: value, placeholder: placeholder, type: .regular(capitalization: false, autocorrection: false), spacing: 10.0, maxLength: 16, sectionId: self.section, textUpdated: { text in
                arguments.update({ settings in
                    var settings = settings
                    settings.editedMark = text
                    return settings
                })
            }, action: {})
        case let .semiTransparent(text, value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: text, value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.update({ settings in
                    var settings = settings
                    settings.semiTransparent = value
                    return settings
                })
            })
        case let .storageHeader(text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: self.section)
        case let .retention(kind, title, label):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: label, sectionId: self.section, style: .blocks, action: {
                arguments.chooseRetention(kind)
            })
        case let .retentionFooter(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case let .storageUsage(text):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: text, label: "", sectionId: self.section, style: .blocks, action: {
                arguments.openStorageUsage()
            })
        }
    }
}

private func tghubMessageHistoryEntries(strings: TGHubStrings, settings: TGHubMessageHistorySettings, exceptions: String, expanded: Set<TGHubExpandable>, isSynced: Bool) -> [TGHubMessageHistoryEntry] {
    let chatKinds: (Set<String>) -> [(String, String, Bool)] = { selected in
        return TGHubChatKind.allCases.map { ($0.rawValue, $0.title(strings), selected.contains($0.rawValue)) }
    }
    var entries: [TGHubMessageHistoryEntry] = []
    entries.append(.deleted(title: strings.saveDeleted, isOn: settings.saveDeleted, kinds: chatKinds(settings.deletedIn), isExpanded: expanded.contains(.deleted)))
    entries.append(.edits(title: strings.saveEdits, isOn: settings.saveEdits, kinds: chatKinds(settings.editsIn), isExpanded: expanded.contains(.edits)))
    entries.append(.media(title: strings.saveMedia, label: settings.saveMedia ? "\(TGHubMediaChatKind.allCases.filter({ settings.mediaIn.contains($0.rawValue) }).count)/\(TGHubMediaChatKind.allCases.count)" : strings.mediaChatsOff))
    entries.append(.bots(strings.saveInBots, settings.saveInBots))
    entries.append(.formatting(strings.saveFormatting, settings.saveFormatting))
    entries.append(.reactions(strings.saveReactions, settings.saveReactions))
    entries.append(.exceptions(title: strings.chatExceptions, label: exceptions))
    entries.append(.footer(isSynced ? strings.messageHistorySyncFooter : strings.messageHistoryFooter))
    entries.append(.appearanceHeader(strings.appearance.uppercased()))
    entries.append(.useIcons(strings.useIcons, settings.useIcons))
    // The text marks are used while the icons are off (as AyuGram Desktop).
    if !settings.useIcons {
        entries.append(.deletedMark(strings.deletedMark, settings.deletedMark))
        entries.append(.deletedMarks(strings.chooseDeletedMark))
        entries.append(.editedMark(strings.editedMark, settings.editedMark, strings.editedMarkPlaceholder))
    }
    entries.append(.semiTransparent(strings.semiTransparent, settings.semiTransparent))
    entries.append(.storageHeader(strings.storage.uppercased()))
    for kind in TGHubChatKind.allCases {
        entries.append(.retention(kind, kind.title(strings), settings.retention(kind).title(strings)))
    }
    entries.append(.retentionFooter(strings.retentionFooter))
    entries.append(.storageUsage(strings.storageUsage))
    return entries
}

public func tghubMessageHistoryController(context: AccountContext) -> ViewController {
    let messageHistory = context.account.tghubMessageHistory!
    let expanded = ValuePromise<Set<TGHubExpandable>>(Set(), ignoreRepeated: true)
    let expandedValue = Atomic<Set<TGHubExpandable>>(value: Set())
    var pushControllerImpl: ((ViewController) -> Void)?
    var presentControllerImpl: ((ViewController) -> Void)?

    let arguments = TGHubMessageHistoryControllerArguments(update: { f in
        let _ = messageHistory.updateSettings(f).start()
    }, toggleExpanded: { which in
        expanded.set(expandedValue.modify { value in
            var value = value
            if value.contains(which) {
                value.remove(which)
            } else {
                value.insert(which)
            }
            return value
        })
    }, chooseDeletedMark: {
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
        let actionSheet = ActionSheetController(presentationData: presentationData)
        let dismissAction: () -> Void = { [weak actionSheet] in
            actionSheet?.dismissAnimated()
        }
        let current = messageHistory.current.deletedMark
        var items: [ActionSheetItem] = [ActionSheetTextItem(title: strings.deletedMark)]
        // Any other is typed in the row above (docs/spec/message-history.md).
        for value in ["", "🧹", "🗑", "✖", "👁‍🗨"] {
            items.append(ActionSheetButtonItem(title: (value == current ? "✓ " : "") + (value.isEmpty ? strings.noDeletedMark : value), color: .accent, action: {
                dismissAction()
                let _ = messageHistory.updateSettings({ settings in
                    var settings = settings
                    settings.deletedMark = value
                    return settings
                }).start()
            }))
        }
        actionSheet.setItemGroups([
            ActionSheetItemGroup(items: items),
            ActionSheetItemGroup(items: [ActionSheetButtonItem(title: presentationData.strings.Common_Cancel, action: { dismissAction() })])
        ])
        presentControllerImpl?(actionSheet)
    }, chooseRetention: { kind in
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
        let actionSheet = ActionSheetController(presentationData: presentationData)
        let dismissAction: () -> Void = { [weak actionSheet] in
            actionSheet?.dismissAnimated()
        }
        let current = messageHistory.current.retention(kind)
        var items: [ActionSheetItem] = [ActionSheetTextItem(title: kind.title(strings))]
        for value in TGHubRetention.allCases {
            items.append(ActionSheetButtonItem(title: (value == current ? "✓ " : "") + value.title(strings), color: .accent, action: {
                dismissAction()
                let _ = messageHistory.updateSettings({ settings in
                    var settings = settings
                    settings.retention[kind.rawValue] = value.rawValue
                    return settings
                }).start()
            }))
        }
        actionSheet.setItemGroups([
            ActionSheetItemGroup(items: items),
            ActionSheetItemGroup(items: [ActionSheetButtonItem(title: presentationData.strings.Common_Cancel, action: { dismissAction() })])
        ])
        presentControllerImpl?(actionSheet)
    }, openMedia: {
        pushControllerImpl?(tghubMediaSavingController(context: context))
    }, openStorageUsage: {
        pushControllerImpl?(tghubMessageHistoryStorageController(context: context))
    }, openExceptions: {
        pushControllerImpl?(tghubChatExceptionsController(context: context))
    })

    let isSynced: Signal<Bool, NoError>
    if let sync = context.account.tghubSync {
        isSynced = sync.state
        |> map { state -> Bool in
            return state.connection == .connected
        }
        |> distinctUntilChanged
    } else {
        isSynced = .single(false)
    }

    let signal = combineLatest(queue: .mainQueue(),
        context.sharedContext.presentationData,
        messageHistory.settings(),
        tghubChatExceptionsLabel(context: context),
        expanded.get(),
        isSynced
    )
    |> map { presentationData, settings, exceptions, expanded, isSynced -> (ItemListControllerState, (ItemListNodeState, Any)) in
        var presentationData = presentationData
        presentationData = presentationData.withUpdated(theme: presentationData.theme.withModalBlocksBackground())
        let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)

        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(strings.messageHistory), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: tghubMessageHistoryEntries(strings: strings, settings: settings, exceptions: exceptions, expanded: expanded, isSynced: isSynced), style: .blocks, animateChanges: true)
        return (controllerState, (listState, arguments))
    }

    let controller = ItemListController(context: context, state: signal)
    pushControllerImpl = { [weak controller] c in
        controller?.push(c)
    }
    presentControllerImpl = { [weak controller] c in
        controller?.present(c, in: .window(.root), with: ViewControllerPresentationArguments(presentationAnimation: .modalSheet))
    }
    return controller
}
