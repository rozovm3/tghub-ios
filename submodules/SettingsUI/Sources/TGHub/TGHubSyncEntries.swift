import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import ItemListUI
import PresentationDataUtils
import AccountContext
import UIKitRuntimeUtils

// TGHub: what the screens of Settings ▸ TGHub ▸ Sync are made of. All of them show rows of a few kinds, so they share
// one entry; what a press does is the screen's own (`TGHubSyncArguments`).

enum TGHubSyncAction: Equatable {
    case none
    case paste
    case createAgain
    case connectByCode
    case cancelConnecting
    case hideNotices
    case tryAgain
    case bringBack
    case deleteHidden
    case connectDevice
    case devices
    case uploadsMedia
    case wifiOnly
    case downloadsMedia
    case disconnect
    case leaveNow
    case newCode
    case codeAnyway
    case approve
    case decline
    case device(Int)
    case showHidden
    case keepTerms
    case changeTerms
    case hidden(Data)
    case selfTest
    case diagnostics
    case copyDiagnostics
}

final class TGHubSyncArguments {
    let context: AccountContext
    let perform: (TGHubSyncAction) -> Void
    let toggle: (TGHubSyncAction, Bool) -> Void
    let input: (String) -> Void
    let submit: () -> Void

    init(context: AccountContext, perform: @escaping (TGHubSyncAction) -> Void, toggle: @escaping (TGHubSyncAction, Bool) -> Void = { _, _ in }, input: @escaping (String) -> Void = { _ in }, submit: @escaping () -> Void = {}) {
        self.context = context
        self.perform = perform
        self.toggle = toggle
        self.input = input
        self.submit = submit
    }
}

struct TGHubSyncEntry: ItemListNodeEntry {
    enum Content: Equatable {
        case header(String)
        case text(String)
        /// Large, in the middle.
        case code(String)
        case value(title: String, label: String)
        case screen(title: String, label: String)
        case device(title: String, details: String, isEnabled: Bool)
        /// Like `value`, with more words than fit beside the title.
        case fact(title: String, details: String)
        case button(title: String, isDestructive: Bool, isEnabled: Bool)
        case toggle(title: String, value: Bool)
        case input(placeholder: String, value: String)
    }

    let section: ItemListSectionId
    /// Fixed for each row of a screen: a row never changes its kind.
    let stableId: Int32
    let content: Content
    let action: TGHubSyncAction

    init(_ section: ItemListSectionId, _ index: Int32, _ content: Content, _ action: TGHubSyncAction = .none) {
        self.section = section
        self.stableId = section * 1000 + index
        self.content = content
        self.action = action
    }

    static func ==(lhs: TGHubSyncEntry, rhs: TGHubSyncEntry) -> Bool {
        return lhs.section == rhs.section && lhs.stableId == rhs.stableId && lhs.content == rhs.content && lhs.action == rhs.action
    }

    static func <(lhs: TGHubSyncEntry, rhs: TGHubSyncEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! TGHubSyncArguments
        let action = self.action
        switch self.content {
        case let .header(text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text.uppercased(), sectionId: self.section)
        case let .text(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case let .code(text):
            let string = NSAttributedString(string: text, font: Font.monospace(30.0), textColor: presentationData.theme.list.itemPrimaryTextColor)
            return ItemListTextItem(presentationData: presentationData, text: .custom(context: arguments.context, string: string), sectionId: self.section, textAlignment: .center)
        case let .value(title, label):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: label, sectionId: self.section, style: .blocks, disclosureStyle: .none, action: nil)
        case let .screen(title, label):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: label, sectionId: self.section, style: .blocks, action: {
                arguments.perform(action)
            })
        case let .device(title, details, isEnabled):
            var press: (() -> Void)?
            if isEnabled {
                press = {
                    arguments.perform(action)
                }
            }
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: details, labelStyle: .multilineDetailText, sectionId: self.section, style: .blocks, disclosureStyle: .none, action: press)
        case let .fact(title, details):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: details, labelStyle: .multilineDetailText, sectionId: self.section, style: .blocks, disclosureStyle: .none, action: nil)
        case let .button(title, isDestructive, isEnabled):
            let kind: ItemListActionKind
            if !isEnabled {
                kind = .disabled
            } else if isDestructive {
                kind = .destructive
            } else {
                kind = .generic
            }
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: kind, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                if isEnabled {
                    arguments.perform(action)
                }
            })
        case let .toggle(title, value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: title, value: value, maximumNumberOfLines: 2, sectionId: self.section, style: .blocks, updated: { value in
                arguments.toggle(action, value)
            })
        case let .input(placeholder, value):
            return ItemListSingleLineInputItem(presentationData: presentationData, systemStyle: .glass, title: NSAttributedString(), text: value, placeholder: placeholder, type: .regular(capitalization: false, autocorrection: false), returnKeyType: .done, clearType: .always, maxLength: 64, sectionId: self.section, textUpdated: { value in
                arguments.input(value)
            }, action: {
                arguments.submit()
            })
        }
    }
}

final class TGHubSyncScreen: ItemListController {
    /// Whether this is the first of the Sync screens.
    var isRoot = false
    /// Called when the screen has gone for good.
    var left: (() -> Void)?

    override func viewWillLeaveNavigation() {
        super.viewWillLeaveNavigation()
        if let navigation = self.navigationController as? NavigationController, !navigation.viewControllers.contains(where: { $0 === self }) {
            self.left?()
            self.left = nil
        }
    }

    /// Leaves the screen out of screenshots and recordings, where the system can.
    func hideFromScreenshots() {
        setLayerDisableScreenshots(self.displayNode.layer, true)
    }

    deinit {
        self.left?()
    }
}

func tghubSyncStrings(_ context: AccountContext) -> TGHubStrings {
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    return TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
}

/// A text with "OK".
func tghubSyncAlert(context: AccountContext, text: String) -> ViewController {
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    return textAlertController(context: context, title: nil, text: text, actions: [
        TextAlertAction(type: .defaultAction, title: presentationData.strings.Common_OK, action: {})
    ])
}

/// A question with one answer besides "Cancel".
func tghubSyncQuestion(context: AccountContext, title: String?, text: String, answer: String, isDestructive: Bool, action: @escaping () -> Void) -> ViewController {
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    return textAlertController(context: context, title: title, text: text, actions: [
        TextAlertAction(type: .genericAction, title: presentationData.strings.Common_Cancel, action: {}),
        TextAlertAction(type: isDestructive ? .destructiveAction : .defaultAction, title: answer, action: action)
    ])
}

/// The screen of these entries.
func tghubSyncScreen(context: AccountContext, title: @escaping (TGHubStrings) -> String, rightButton: @escaping (PresentationData) -> ItemListNavigationButton? = { _ in nil }, arguments: TGHubSyncArguments, entries: Signal<(PresentationData) -> [TGHubSyncEntry], NoError>) -> TGHubSyncScreen {
    let signal = combineLatest(queue: .mainQueue(),
        context.sharedContext.presentationData,
        entries
    )
    |> map { presentationData, entries -> (ItemListControllerState, (ItemListNodeState, Any)) in
        var presentationData = presentationData
        presentationData = presentationData.withUpdated(theme: presentationData.theme.withModalBlocksBackground())
        let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(title(strings)), leftNavigationButton: nil, rightNavigationButton: rightButton(presentationData), backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: entries(presentationData), style: .blocks, animateChanges: false)
        return (controllerState, (listState, arguments))
    }
    return TGHubSyncScreen(context: context, state: signal)
}
