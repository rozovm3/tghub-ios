import Foundation
import UIKit
import Display
import TelegramCore
import TelegramPresentationData
import ItemListUI
import PresentationDataUtils
import AccountContext
import TGHubInterface

// TGHub: what the rows of Settings ▸ TGHub ▸ Appearance and ▸ Behavior are made of.

final class TGHubInterfaceArguments {
    let choose: (TGHubInterfaceEntry.Choice) -> Void
    let toggleMenuItems: () -> Void
    let clearTimes: () -> Void
    let selectAppIcon: (PresentationAppIcon) -> Void

    init(choose: @escaping (TGHubInterfaceEntry.Choice) -> Void, toggleMenuItems: @escaping () -> Void = {}, clearTimes: @escaping () -> Void = {}, selectAppIcon: @escaping (PresentationAppIcon) -> Void = { _ in }) {
        self.choose = choose
        self.toggleMenuItems = toggleMenuItems
        self.clearTimes = clearTimes
        self.selectAppIcon = selectAppIcon
    }
}

struct TGHubInterfaceEntry: ItemListNodeEntry {
    /// A row that opens a choice or another screen.
    enum Choice: Equatable {
        case peerIdFormat
        case targetLanguage
        case translationSettings
        case accountOrder
    }

    struct MenuItem: Equatable {
        let item: TGHubMessageMenuItem
        let title: String
        let isShown: Bool
    }

    enum Content {
        case header(String)
        case footer(String)
        case toggle(title: String, text: String?, path: WritableKeyPath<TGHubInterfaceSettings, Bool>, value: Bool, isEnabled: Bool)
        case choice(title: String, label: String, choice: Choice)
        case clearTimes(String)
        case menuItems(title: String, items: [MenuItem], isExpanded: Bool)
        case appIcon(theme: PresentationTheme, strings: PresentationStrings, icons: [PresentationAppIcon], current: String?)
    }

    let section: ItemListSectionId
    let stableId: Int32
    let content: Content

    static func ==(lhs: TGHubInterfaceEntry, rhs: TGHubInterfaceEntry) -> Bool {
        if lhs.section != rhs.section || lhs.stableId != rhs.stableId {
            return false
        }
        switch (lhs.content, rhs.content) {
        case let (.header(lhsText), .header(rhsText)):
            return lhsText == rhsText
        case let (.footer(lhsText), .footer(rhsText)):
            return lhsText == rhsText
        case let (.toggle(lhsTitle, lhsText, lhsPath, lhsValue, lhsIsEnabled), .toggle(rhsTitle, rhsText, rhsPath, rhsValue, rhsIsEnabled)):
            return lhsTitle == rhsTitle && lhsText == rhsText && lhsPath == rhsPath && lhsValue == rhsValue && lhsIsEnabled == rhsIsEnabled
        case let (.choice(lhsTitle, lhsLabel, lhsChoice), .choice(rhsTitle, rhsLabel, rhsChoice)):
            return lhsTitle == rhsTitle && lhsLabel == rhsLabel && lhsChoice == rhsChoice
        case let (.clearTimes(lhsTitle), .clearTimes(rhsTitle)):
            return lhsTitle == rhsTitle
        case let (.menuItems(lhsTitle, lhsItems, lhsIsExpanded), .menuItems(rhsTitle, rhsItems, rhsIsExpanded)):
            return lhsTitle == rhsTitle && lhsItems == rhsItems && lhsIsExpanded == rhsIsExpanded
        case let (.appIcon(lhsTheme, lhsStrings, lhsIcons, lhsCurrent), .appIcon(rhsTheme, rhsStrings, rhsIcons, rhsCurrent)):
            return lhsTheme === rhsTheme && lhsStrings === rhsStrings && lhsIcons == rhsIcons && lhsCurrent == rhsCurrent
        default:
            return false
        }
    }

    static func <(lhs: TGHubInterfaceEntry, rhs: TGHubInterfaceEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! TGHubInterfaceArguments
        switch self.content {
        case let .header(text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text.uppercased(), sectionId: self.section)
        case let .footer(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case let .toggle(title, text, path, value, isEnabled):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: title, text: text, value: value, enabled: isEnabled, maximumNumberOfLines: 2, sectionId: self.section, style: .blocks, updated: { value in
                TGHubInterface.update { settings in
                    settings[keyPath: path] = value
                }
            })
        case let .choice(title, label, choice):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: label, sectionId: self.section, style: .blocks, action: {
                arguments.choose(choice)
            })
        case let .clearTimes(title):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .destructive, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                arguments.clearTimes()
            })
        case let .menuItems(title, items, isExpanded):
            return ItemListExpandableSwitchItem(presentationData: presentationData, systemStyle: .glass, title: title, value: items.contains(where: { $0.isShown }), isExpanded: isExpanded, subItems: items.map { item in
                return ItemListExpandableSwitchItem.SubItem(id: AnyHashable(item.item.rawValue), title: item.title, isSelected: item.isShown, isEnabled: true)
            }, sectionId: self.section, style: .blocks, updated: { value in
                TGHubInterface.update { settings in
                    settings.hiddenMenuItems = value ? Set() : Set(TGHubMessageMenuItem.allCases)
                }
            }, selectAction: {
                arguments.toggleMenuItems()
            }, subAction: { subItem in
                guard let rawValue = subItem.id.base as? String, let item = TGHubMessageMenuItem(rawValue: rawValue) else {
                    return
                }
                TGHubInterface.update { settings in
                    if settings.hiddenMenuItems.contains(item) {
                        settings.hiddenMenuItems.remove(item)
                    } else {
                        settings.hiddenMenuItems.insert(item)
                    }
                }
            })
        case let .appIcon(theme, strings, icons, current):
            return ThemeSettingsAppIconItem(theme: theme, strings: strings, systemStyle: .glass, sectionId: self.section, icons: icons, isPremium: true, currentIconName: current, updated: { icon in
                arguments.selectAppIcon(icon)
            })
        }
    }
}

/// Numbers the rows in the order they are added.
struct TGHubInterfaceEntriesBuilder {
    private(set) var entries: [TGHubInterfaceEntry] = []
    private var section: ItemListSectionId = 0
    private var nextId: Int32 = 0

    mutating func startSection() {
        self.section += 1
    }

    /// The place of a row that comes and goes: the ones after it keep their numbers.
    mutating func skip() {
        self.nextId += 1
    }

    mutating func add(_ content: TGHubInterfaceEntry.Content) {
        self.entries.append(TGHubInterfaceEntry(section: self.section, stableId: self.nextId, content: content))
        self.nextId += 1
    }
}
