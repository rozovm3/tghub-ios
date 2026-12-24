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

// TGHub: Settings ▸ TGHub, our own settings in one place (as AyuGram keeps its own): Ghost Mode, Message saving and Sync,
// each account's own, then Appearance and Behavior, one value for the whole app.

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
    let open: (TGHubSettingsEntry.Screen) -> Void

    init(open: @escaping (TGHubSettingsEntry.Screen) -> Void) {
        self.open = open
    }
}

private enum TGHubSettingsSection: Int32 {
    case account
    case shared
}

private enum TGHubSettingsEntry: ItemListNodeEntry {
    enum Screen: Int32 {
        case ghostMode
        case messageHistory
        case sync
        case appearance
        case behavior

        var section: TGHubSettingsSection {
            switch self {
            case .ghostMode, .messageHistory, .sync:
                return .account
            case .appearance, .behavior:
                return .shared
            }
        }

        var icon: UIImage? {
            switch self {
            case .ghostMode:
                return tghubGhostModeSettingsIcon
            case .messageHistory:
                return tghubMessageHistorySettingsIcon
            case .sync:
                return tghubSyncSettingsIcon
            case .appearance:
                return tghubAppearanceSettingsIcon
            case .behavior:
                return tghubBehaviorSettingsIcon
            }
        }
    }

    case screen(Screen, title: String, label: String)
    case footer(TGHubSettingsSection, String)

    var section: ItemListSectionId {
        switch self {
        case let .screen(screen, _, _):
            return screen.section.rawValue
        case let .footer(section, _):
            return section.rawValue
        }
    }

    var stableId: Int32 {
        switch self {
        case let .screen(screen, _, _):
            return screen.section.rawValue * 100 + screen.rawValue
        case let .footer(section, _):
            return section.rawValue * 100 + 99
        }
    }

    static func ==(lhs: TGHubSettingsEntry, rhs: TGHubSettingsEntry) -> Bool {
        switch lhs {
        case let .screen(screen, title, label):
            if case .screen(screen, title, label) = rhs {
                return true
            }
            return false
        case let .footer(section, text):
            if case .footer(section, text) = rhs {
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
        case let .screen(screen, title, label):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, icon: screen.icon, title: title, label: label, sectionId: self.section, style: .blocks, action: {
                arguments.open(screen)
            })
        case let .footer(_, text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        }
    }
}

public func tghubSettingsController(context: AccountContext) -> ViewController {
    let ghostMode = context.account.tghubGhostMode!

    var pushControllerImpl: ((ViewController) -> Void)?

    let arguments = TGHubSettingsControllerArguments(open: { screen in
        switch screen {
        case .ghostMode:
            pushControllerImpl?(tghubGhostModeController(context: context))
        case .messageHistory:
            pushControllerImpl?(tghubMessageHistoryController(context: context))
        case .sync:
            pushControllerImpl?(tghubSyncController(context: context))
        case .appearance:
            pushControllerImpl?(tghubAppearanceController(context: context))
        case .behavior:
            pushControllerImpl?(tghubBehaviorController(context: context))
        }
    })

    let signal = combineLatest(queue: .mainQueue(),
        context.sharedContext.presentationData,
        ghostMode.settings()
    )
    |> map { presentationData, settings -> (ItemListControllerState, (ItemListNodeState, Any)) in
        var presentationData = presentationData
        presentationData = presentationData.withUpdated(theme: presentationData.theme.withModalBlocksBackground())
        let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)

        let options = TGHubGhostModeOption.allCases
        var entries: [TGHubSettingsEntry] = []
        entries.append(.screen(.ghostMode, title: strings.ghostMode, label: "\(options.filter({ settings.value($0) }).count)/\(options.count)"))
        entries.append(.screen(.messageHistory, title: strings.messageHistory, label: ""))
        if context.account.tghubSync != nil {
            entries.append(.screen(.sync, title: strings.sync, label: ""))
        }
        entries.append(.footer(.account, strings.accountSettingsFooter))
        entries.append(.screen(.appearance, title: strings.interfaceAppearance, label: ""))
        entries.append(.screen(.behavior, title: strings.interfaceBehavior, label: ""))
        entries.append(.footer(.shared, strings.sharedSettingsFooter))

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
        f(.default)
        tghubSetGhostMode(context: context, option: nil, value: !isActive)
    }))
}
