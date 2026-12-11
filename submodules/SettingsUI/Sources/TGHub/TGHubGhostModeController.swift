import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import ItemListUI
import PresentationDataUtils
import AccountContext

// TGHub: Settings ▸ Ghost Mode, laid out as AyuGram's screen: a "Ghost Mode N/N" switch that turns
// every option on or off, and its options as check marks under it.

public let tghubGhostModeSettingsIcon: UIImage? = renderSettingsIcon(name: "Item List/Icons/LastSeen", backgroundColors: [UIColor(rgb: 0x5e5ce6)])

private enum TGHubGhostModeOption: Int32, CaseIterable {
    case readMessages
    case readStories
    case online
    case typing

    func title(_ strings: TGHubStrings) -> String {
        switch self {
        case .readMessages:
            return strings.dontReadMessages
        case .readStories:
            return strings.dontReadStories
        case .online:
            return strings.dontSendOnline
        case .typing:
            return strings.dontSendTyping
        }
    }

    func value(_ settings: TGHubGhostModeSettings) -> Bool {
        switch self {
        case .readMessages:
            return settings.dontReadMessages
        case .readStories:
            return settings.dontReadStories
        case .online:
            return settings.dontSendOnline
        case .typing:
            return settings.dontSendTyping
        }
    }

    func with(_ value: Bool, _ settings: TGHubGhostModeSettings) -> TGHubGhostModeSettings {
        var settings = settings
        switch self {
        case .readMessages:
            settings.dontReadMessages = value
        case .readStories:
            settings.dontReadStories = value
        case .online:
            settings.dontSendOnline = value
        case .typing:
            settings.dontSendTyping = value
        }
        return settings
    }
}

private final class TGHubGhostModeControllerArguments {
    let update: (@escaping (TGHubGhostModeSettings) -> TGHubGhostModeSettings) -> Void
    let toggleExpanded: () -> Void

    init(update: @escaping (@escaping (TGHubGhostModeSettings) -> TGHubGhostModeSettings) -> Void, toggleExpanded: @escaping () -> Void) {
        self.update = update
        self.toggleExpanded = toggleExpanded
    }
}

private enum TGHubGhostModeSection: Int32 {
    case ghostMode
}

private enum TGHubGhostModeEntry: ItemListNodeEntry {
    case header(String)
    case ghostMode(title: String, options: [(TGHubGhostModeOption, String, Bool)], isExpanded: Bool)
    case footer(String)

    var section: ItemListSectionId {
        return TGHubGhostModeSection.ghostMode.rawValue
    }

    var stableId: Int32 {
        switch self {
        case .header:
            return 0
        case .ghostMode:
            return 1
        case .footer:
            return 2
        }
    }

    static func ==(lhs: TGHubGhostModeEntry, rhs: TGHubGhostModeEntry) -> Bool {
        switch lhs {
        case let .header(text):
            if case .header(text) = rhs {
                return true
            }
            return false
        case let .ghostMode(title, options, isExpanded):
            if case let .ghostMode(rhsTitle, rhsOptions, rhsIsExpanded) = rhs, title == rhsTitle, isExpanded == rhsIsExpanded, options.count == rhsOptions.count {
                return zip(options, rhsOptions).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 && $0.2 == $1.2 }
            }
            return false
        case let .footer(text):
            if case .footer(text) = rhs {
                return true
            }
            return false
        }
    }

    static func <(lhs: TGHubGhostModeEntry, rhs: TGHubGhostModeEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! TGHubGhostModeControllerArguments
        switch self {
        case let .header(text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: self.section)
        case let .ghostMode(title, options, isExpanded):
            return ItemListExpandableSwitchItem(presentationData: presentationData, systemStyle: .glass, title: title, value: options.contains(where: { $0.2 }), isExpanded: isExpanded, subItems: options.map { entry in
                return ItemListExpandableSwitchItem.SubItem(id: AnyHashable(entry.0.rawValue), title: entry.1, isSelected: entry.2, isEnabled: true)
            }, sectionId: self.section, style: .blocks, updated: { value in
                arguments.update({ settings in
                    var settings = settings
                    for option in TGHubGhostModeOption.allCases {
                        settings = option.with(value, settings)
                    }
                    return settings
                })
            }, selectAction: {
                arguments.toggleExpanded()
            }, subAction: { item in
                guard let rawValue = item.id.base as? Int32, let option = TGHubGhostModeOption(rawValue: rawValue) else {
                    return
                }
                arguments.update({ settings in
                    return option.with(!option.value(settings), settings)
                })
            })
        case let .footer(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        }
    }
}

private func tghubGhostModeEntries(strings: TGHubStrings, settings: TGHubGhostModeSettings, isExpanded: Bool) -> [TGHubGhostModeEntry] {
    var entries: [TGHubGhostModeEntry] = []
    entries.append(.header(strings.ghostMode))
    entries.append(.ghostMode(title: strings.ghostMode, options: TGHubGhostModeOption.allCases.map { option in
        return (option, option.title(strings), option.value(settings))
    }, isExpanded: isExpanded))
    entries.append(.footer(strings.ghostModeFooter))
    return entries
}

public func tghubGhostModeController(context: AccountContext) -> ViewController {
    let ghostMode = context.account.tghubGhostMode!
    let isExpanded = ValuePromise<Bool>(false, ignoreRepeated: true)
    let isExpandedValue = Atomic<Bool>(value: false)

    let arguments = TGHubGhostModeControllerArguments(update: { f in
        let _ = ghostMode.updateSettings(f).start()
    }, toggleExpanded: {
        isExpanded.set(isExpandedValue.modify { !$0 })
    })

    let signal = combineLatest(queue: .mainQueue(),
        context.sharedContext.presentationData,
        ghostMode.settings(),
        isExpanded.get()
    )
    |> map { presentationData, settings, isExpanded -> (ItemListControllerState, (ItemListNodeState, Any)) in
        var presentationData = presentationData
        presentationData = presentationData.withUpdated(theme: presentationData.theme.withModalBlocksBackground())
        let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)

        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(strings.ghostMode), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: tghubGhostModeEntries(strings: strings, settings: settings, isExpanded: isExpanded), style: .blocks, animateChanges: true)
        return (controllerState, (listState, arguments))
    }

    return ItemListController(context: context, state: signal)
}
