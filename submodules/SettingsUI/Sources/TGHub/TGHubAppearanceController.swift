import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import ItemListUI
import PresentationDataUtils
import AccountContext
import TGHubInterface

// TGHub: Settings ▸ TGHub ▸ Appearance, what is seen on this device. One value for the whole app.

public let tghubAppearanceSettingsIcon: UIImage? = renderSettingsIcon(name: "Item List/Icons/Appearance", backgroundColors: [UIColor(rgb: 0x32ade6)])

private extension TGHubPeerIdFormat {
    func title(_ strings: TGHubStrings) -> String {
        switch self {
        case .hidden:
            return strings.showIdAndDcHidden
        case .telegramApi:
            return strings.showIdAndDcTelegramApi
        case .botApi:
            return strings.showIdAndDcBotApi
        }
    }
}

public func tghubAppearanceController(context: AccountContext) -> ViewController {
    let bindings = context.sharedContext.applicationBindings
    let appIcons = bindings.getAvailableAlternateIcons()
    let currentAppIconName = ValuePromise<String?>(ignoreRepeated: true)
    if let name = bindings.getAlternateIconName() {
        currentAppIconName.set(name)
    } else {
        currentAppIconName.set(appIcons.first(where: { $0.isDefault })?.name)
    }

    var presentControllerImpl: ((ViewController) -> Void)?

    let arguments = TGHubInterfaceArguments(choose: { choice in
        guard case .peerIdFormat = choice else {
            return
        }
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
        let actionSheet = ActionSheetController(presentationData: presentationData)
        let dismissAction: () -> Void = { [weak actionSheet] in
            actionSheet?.dismissAnimated()
        }
        let current = TGHubInterface.current.peerIdFormat
        var items: [ActionSheetItem] = [ActionSheetTextItem(title: strings.showIdAndDc)]
        for value in TGHubPeerIdFormat.allCases {
            items.append(ActionSheetButtonItem(title: (value == current ? "✓ " : "") + value.title(strings), color: .accent, action: {
                dismissAction()
                TGHubInterface.update { settings in
                    settings.peerIdFormat = value
                }
            }))
        }
        actionSheet.setItemGroups([
            ActionSheetItemGroup(items: items),
            ActionSheetItemGroup(items: [ActionSheetButtonItem(title: presentationData.strings.Common_Cancel, action: { dismissAction() })])
        ])
        presentControllerImpl?(actionSheet)
    }, selectAppIcon: { icon in
        currentAppIconName.set(icon.name)
        bindings.requestSetAlternateIconName(icon.isDefault ? nil : icon.name, { _ in })
    })

    let signal = combineLatest(queue: .mainQueue(),
        context.sharedContext.presentationData,
        TGHubInterface.settings(),
        currentAppIconName.get()
    )
    |> map { presentationData, settings, currentAppIconName -> (ItemListControllerState, (ItemListNodeState, Any)) in
        var presentationData = presentationData
        presentationData = presentationData.withUpdated(theme: presentationData.theme.withModalBlocksBackground())
        let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)

        var builder = TGHubInterfaceEntriesBuilder()
        func addToggle(_ title: String, _ path: WritableKeyPath<TGHubInterfaceSettings, Bool>, text: String? = nil) {
            builder.add(.toggle(title: title, text: text, path: path, value: settings[keyPath: path], isEnabled: true))
        }

        builder.add(.header(strings.sectionMessages))
        addToggle(strings.removeMessageTails, \.removeMessageTails)
        addToggle(strings.hideShareButton, \.hideShareButton)
        addToggle(strings.showForwardCount, \.showForwardCount)
        addToggle(strings.showOnlineIndicator, \.showOnlineIndicator)
        addToggle(strings.pollResultsBeforeVoting, \.showPollResults, text: strings.pollResultsBeforeVotingText)
        addToggle(strings.filterZalgo, \.filterZalgo, text: strings.filterZalgoText)
        builder.add(.footer(strings.messagesFooter))

        builder.startSection()
        builder.add(.header(strings.sectionTimeAndNumbers))
        addToggle(strings.timeWithSeconds, \.timeWithSeconds, text: strings.timeWithSecondsText)
        addToggle(strings.exactNumbers, \.exactNumbers, text: strings.exactNumbersText)
        addToggle(strings.relativeLastSeen, \.relativeLastSeen, text: strings.relativeLastSeenText(settings.relativeLastSeen))

        builder.startSection()
        builder.add(.header(strings.sectionProfile))
        builder.add(.choice(title: strings.showIdAndDc, label: settings.peerIdFormat.title(strings), choice: .peerIdFormat))
        addToggle(strings.hidePhoneNumber, \.hidePhoneNumber)
        builder.add(.footer(strings.profileFooter))

        if !appIcons.isEmpty {
            builder.startSection()
            builder.add(.header(strings.appIcon))
            builder.add(.appIcon(theme: presentationData.theme, strings: presentationData.strings, icons: appIcons, current: currentAppIconName))
        }

        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(strings.interfaceAppearance), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: builder.entries, style: .blocks, animateChanges: false)
        return (controllerState, (listState, arguments))
    }

    let controller = ItemListController(context: context, state: signal)
    presentControllerImpl = { [weak controller] c in
        controller?.present(c, in: .window(.root))
    }
    return controller
}
