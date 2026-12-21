import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import ItemListUI
import PresentationDataUtils
import AccountContext
import AppBundle
import ContextUI
import TGHubSyncCore

// TGHub: Settings ▸ TGHub, our own settings in one place (as AyuGram keeps its own): Ghost Mode, Message history,
// the app icon.

public let tghubSettingsIcon: UIImage? = {
    guard let image = UIImage(named: "TGHub", in: getAppBundle(), compatibleWith: nil) else {
        return nil
    }
    return generateImage(CGSize(width: 30.0, height: 30.0), contextGenerator: { size, context in
        let bounds = CGRect(origin: CGPoint(), size: size)
        context.clear(bounds)
        context.addPath(UIBezierPath(roundedRect: bounds, cornerRadius: 7.0).cgPath)
        context.clip()
        if let cgImage = image.cgImage {
            context.draw(cgImage, in: bounds)
        }
    })
}()

private final class TGHubSettingsControllerArguments {
    let openGhostMode: () -> Void
    let openMessageHistory: () -> Void
    let selectAppIcon: (PresentationAppIcon) -> Void

    init(openGhostMode: @escaping () -> Void, openMessageHistory: @escaping () -> Void, selectAppIcon: @escaping (PresentationAppIcon) -> Void) {
        self.openGhostMode = openGhostMode
        self.openMessageHistory = openMessageHistory
        self.selectAppIcon = selectAppIcon
    }
}

private enum TGHubSettingsSection: Int32 {
    case ghostMode
    case appIcon
}

private enum TGHubSettingsEntry: ItemListNodeEntry {
    case ghostMode(title: String, label: String)
    case messageHistory(String)
    case appIconHeader(String)
    case appIcon(PresentationTheme, PresentationStrings, [PresentationAppIcon], String?)
    case syncCore(String)

    var section: ItemListSectionId {
        switch self {
        case .ghostMode, .messageHistory:
            return TGHubSettingsSection.ghostMode.rawValue
        case .appIconHeader, .appIcon, .syncCore:
            return TGHubSettingsSection.appIcon.rawValue
        }
    }

    var stableId: Int32 {
        switch self {
        case .ghostMode:
            return 0
        case .messageHistory:
            return 1
        case .appIconHeader:
            return 2
        case .appIcon:
            return 3
        case .syncCore:
            return 4
        }
    }

    static func ==(lhs: TGHubSettingsEntry, rhs: TGHubSettingsEntry) -> Bool {
        switch lhs {
        case let .ghostMode(title, label):
            if case .ghostMode(title, label) = rhs {
                return true
            }
            return false
        case let .messageHistory(title):
            if case .messageHistory(title) = rhs {
                return true
            }
            return false
        case let .appIconHeader(text):
            if case .appIconHeader(text) = rhs {
                return true
            }
            return false
        case let .appIcon(lhsTheme, lhsStrings, lhsIcons, lhsCurrent):
            if case let .appIcon(rhsTheme, rhsStrings, rhsIcons, rhsCurrent) = rhs, lhsTheme === rhsTheme, lhsStrings === rhsStrings, lhsIcons == rhsIcons, lhsCurrent == rhsCurrent {
                return true
            }
            return false
        case let .syncCore(text):
            if case .syncCore(text) = rhs {
                return true
            }
            return false
        }
    }

    static func <(lhs: TGHubSettingsEntry, rhs: TGHubSettingsEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! TGHubSettingsControllerArguments
        switch self {
        case let .ghostMode(title, label):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, icon: tghubGhostModeSettingsIcon, title: title, label: label, sectionId: self.section, style: .blocks, action: {
                arguments.openGhostMode()
            })
        case let .messageHistory(title):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, icon: tghubMessageHistorySettingsIcon, title: title, label: "", sectionId: self.section, style: .blocks, action: {
                arguments.openMessageHistory()
            })
        case let .appIconHeader(text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: self.section)
        case let .appIcon(theme, strings, icons, current):
            return ThemeSettingsAppIconItem(theme: theme, strings: strings, systemStyle: .glass, sectionId: self.section, icons: icons, isPremium: true, currentIconName: current, updated: { icon in
                arguments.selectAppIcon(icon)
            })
        case let .syncCore(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        }
    }
}

public func tghubSettingsController(context: AccountContext) -> ViewController {
    let ghostMode = context.account.tghubGhostMode!
    let bindings = context.sharedContext.applicationBindings
    let appIcons = bindings.getAvailableAlternateIcons()
    let currentAppIconName = ValuePromise<String?>(ignoreRepeated: true)
    if let name = bindings.getAlternateIconName() {
        currentAppIconName.set(name)
    } else {
        currentAppIconName.set(appIcons.first(where: { $0.isDefault })?.name)
    }

    var pushControllerImpl: ((ViewController) -> Void)?

    let arguments = TGHubSettingsControllerArguments(openGhostMode: {
        pushControllerImpl?(tghubGhostModeController(context: context))
    }, openMessageHistory: {
        pushControllerImpl?(tghubMessageHistoryController(context: context))
    }, selectAppIcon: { icon in
        currentAppIconName.set(icon.name)
        bindings.requestSetAlternateIconName(icon.isDefault ? nil : icon.name, { _ in })
    })

    let signal = combineLatest(queue: .mainQueue(),
        context.sharedContext.presentationData,
        ghostMode.settings(),
        currentAppIconName.get()
    )
    |> map { presentationData, settings, currentAppIconName -> (ItemListControllerState, (ItemListNodeState, Any)) in
        var presentationData = presentationData
        presentationData = presentationData.withUpdated(theme: presentationData.theme.withModalBlocksBackground())
        let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)

        let options = TGHubGhostModeOption.allCases
        var entries: [TGHubSettingsEntry] = []
        entries.append(.ghostMode(title: strings.ghostMode, label: "\(options.filter({ settings.value($0) }).count)/\(options.count)"))
        entries.append(.messageHistory(strings.messageHistory))
        if !appIcons.isEmpty {
            entries.append(.appIconHeader(strings.appIcon.uppercased()))
            entries.append(.appIcon(presentationData.theme, presentationData.strings, appIcons, currentAppIconName))
        }
        entries.append(.syncCore(tghubSyncCoreStatus))

        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text("TGHub"), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: entries, style: .blocks, animateChanges: false)
        return (controllerState, (listState, arguments))
    }

    let controller = ItemListController(context: context, state: signal)
    pushControllerImpl = { [weak controller] c in
        controller?.push(c)
    }
    return controller
}

/// TGHub: the TGHub Sync client core (third-party/tghub-sync), for now only its version and a known-answer self-test
/// of its primitives, run once: "TGHub Sync core 0.1.0 · self-test OK".
private let tghubSyncCoreStatus: String = {
    let abi = tgsync_abi_version()
    if abi != UInt32(TGSYNC_ABI_VERSION) {
        return "TGHub Sync core: ABI \(abi) != \(TGSYNC_ABI_VERSION)"
    }
    let version = String(cString: tgsync_version())
    let failure = tgsync_selftest()
    return "TGHub Sync core \(version) · " + (failure == 0 ? "self-test OK" : "self-test failed: \(failure)")
}()

/// TGHub: "Turn Ghost Mode on/off" for the Settings tab's long-press menu, a quick switch outside the settings
/// (AyuGram keeps one in its side menu). It does what the "Ghost Mode" switch does: locked options stay.
public func tghubGhostModeContextMenuItem(context: AccountContext) -> ContextMenuItem? {
    guard let ghostMode = context.account.tghubGhostMode else {
        return nil
    }
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
    let isActive = ghostMode.current.isGhostModeActive
    return .action(ContextMenuActionItem(text: isActive ? strings.turnGhostModeOff : strings.turnGhostModeOn, icon: { theme in
        return generateTintedImage(image: UIImage(bundleImageName: isActive ? "Chat/Context Menu/Eye" : "Chat/Context Menu/EyeLocked"), color: theme.contextMenu.primaryColor)
    }, action: { _, f in
        let _ = ghostMode.updateSettings({ settings in
            return settings.withGhostMode(!isActive)
        }).start()
        f(.default)
    }))
}
