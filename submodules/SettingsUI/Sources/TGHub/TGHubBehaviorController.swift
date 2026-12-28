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
import TranslateUI
import TGHubInterface

// TGHub: Settings ▸ TGHub ▸ Behavior, how the app works. One value for the whole app.

public let tghubBehaviorSettingsIcon: UIImage? = renderSettingsIcon(name: "Item List/Icons/Hand", backgroundColors: [UIColor(rgb: 0xff9500)])

private extension TGHubMessageMenuItem {
    func title(_ strings: TGHubStrings) -> String {
        switch self {
        case .copyPhoto:
            return strings.menuCopyPhoto
        case .saveToSavedMessages:
            return strings.menuSaveToSavedMessages
        case .repeatMessage:
            return strings.menuRepeat
        case .clearFile:
            return strings.menuClear
        case .editHistory:
            return strings.editHistory
        case .report:
            return strings.menuReport
        case .details:
            return strings.menuDetails
        }
    }
}

/// The name of a translation language in the app's language.
private func tghubLanguageTitle(_ code: String, languageCode: String) -> String {
    var appLanguage = languageCode
    let rawSuffix = "-raw"
    if appLanguage.hasSuffix(rawSuffix) {
        appLanguage = String(appLanguage.dropLast(rawSuffix.count))
    }
    guard let title = Locale(identifier: appLanguage).localizedString(forLanguageCode: code) else {
        return code
    }
    return title.capitalized
}

public func tghubBehaviorController(context: AccountContext) -> ViewController {
    let isExpanded = ValuePromise<Bool>(false, ignoreRepeated: true)
    let isExpandedValue = Atomic<Bool>(value: false)

    var pushControllerImpl: ((ViewController) -> Void)?
    var presentControllerImpl: ((ViewController) -> Void)?

    let arguments = TGHubInterfaceArguments(choose: { choice in
        switch choice {
        case .targetLanguage:
            pushControllerImpl?(tghubTargetLanguageController(context: context))
        case .translationSettings:
            pushControllerImpl?(LocalizationListController(context: context))
        case .accountOrder:
            pushControllerImpl?(tghubAccountOrderController(context: context))
        case .peerIdFormat:
            break
        }
    }, toggleMenuItems: {
        isExpanded.set(isExpandedValue.modify { !$0 })
    }, clearTimes: {
        tghubConfirmClearTimes(context: context, present: { c in
            presentControllerImpl?(c)
        })
    })

    let hasSeveralAccounts: Signal<Bool, NoError> = context.sharedContext.activeAccountContexts
    |> map { _, accounts, _ -> Bool in
        return accounts.count > 1
    }
    |> distinctUntilChanged

    // The records of every account, also while the switches are off.
    let hasTimes: Signal<Bool, NoError> = context.sharedContext.activeAccountContexts
    |> mapToSignal { _, accounts, _ -> Signal<Bool, NoError> in
        return combineLatest(accounts.map { $0.1.account.tghubTimes.hasRecords() })
        |> map { values -> Bool in
            return values.contains(true)
        }
    }
    |> distinctUntilChanged

    let signal = combineLatest(queue: .mainQueue(),
        context.sharedContext.presentationData,
        TGHubInterface.settings(),
        isExpanded.get(),
        context.sharedContext.accountManager.sharedData(keys: [ApplicationSpecificSharedDataKeys.translationSettings]),
        hasSeveralAccounts,
        hasTimes
    )
    |> map { presentationData, settings, isExpanded, sharedData, hasSeveralAccounts, hasTimes -> (ItemListControllerState, (ItemListNodeState, Any)) in
        var presentationData = presentationData
        presentationData = presentationData.withUpdated(theme: presentationData.theme.withModalBlocksBackground())
        let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
        let translationSettings = sharedData.entries[ApplicationSpecificSharedDataKeys.translationSettings]?.get(TranslationSettings.self) ?? TranslationSettings.defaultSettings

        var builder = TGHubInterfaceEntriesBuilder()
        func addToggle(_ title: String, _ path: WritableKeyPath<TGHubInterfaceSettings, Bool>, isEnabled: Bool = true) {
            builder.add(.toggle(title: title, text: nil, path: path, value: settings[keyPath: path], isEnabled: isEnabled))
        }

        builder.add(.header(strings.sectionMessageMenu))
        let menuItems = TGHubMessageMenuItem.allCases
        builder.add(.menuItems(title: "\(strings.menuItems) \(menuItems.filter({ settings.showsMenuItem($0) }).count)/\(menuItems.count)", items: menuItems.map { item in
            return TGHubInterfaceEntry.MenuItem(item: item, title: item.title(strings), isShown: settings.showsMenuItem(item))
        }, isExpanded: isExpanded))
        addToggle(strings.groupMessageMenu, \.groupMessageMenu)
        builder.add(.footer(strings.messageMenuFooter))

        builder.startSection()
        builder.add(.header(strings.sectionArchive))
        addToggle(strings.hideArchive, \.hideArchive)
        addToggle(strings.openArchiveOnPull, \.openArchiveOnPull, isEnabled: !settings.hideArchive)
        addToggle(strings.disableUnarchiveSwipe, \.disableUnarchiveSwipe)
        builder.add(.footer(strings.archiveFooter))

        builder.startSection()
        builder.add(.header(strings.sectionTimes))
        addToggle(strings.saveLastSeen, \.saveLastSeen)
        addToggle(strings.saveReadDates, \.saveReadDates)
        if hasTimes {
            builder.add(.clearTimes(strings.clearTimes))
        } else {
            builder.skip()
        }
        builder.add(.footer(strings.timesFooter))

        builder.startSection()
        builder.add(.header(strings.sectionVibration))
        addToggle(strings.inAppVibration, \.vibration)

        builder.startSection()
        builder.add(.header(strings.sectionTranslation))
        let targetLanguage = translationSettings.translateToLanguage.flatMap { $0.isEmpty ? nil : tghubLanguageTitle($0, languageCode: presentationData.strings.baseLanguageCode) }
        builder.add(.choice(title: strings.translateTo, label: targetLanguage ?? strings.translateToAppLanguage, choice: .targetLanguage))
        builder.add(.choice(title: strings.translationSettings, label: "", choice: .translationSettings))

        if hasSeveralAccounts {
            builder.startSection()
            builder.add(.header(strings.sectionAccounts))
            builder.add(.choice(title: strings.accountOrder, label: "", choice: .accountOrder))
        }

        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(strings.interfaceBehavior), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: builder.entries, style: .blocks, animateChanges: true)
        return (controllerState, (listState, arguments))
    }

    let controller = ItemListController(context: context, state: signal)
    pushControllerImpl = { [weak controller] c in
        controller?.push(c)
    }
    presentControllerImpl = { [weak controller] c in
        controller?.present(c, in: .window(.root))
    }
    return controller
}

/// Deletes the saved read and last seen times of all accounts, after a question.
private func tghubConfirmClearTimes(context: AccountContext, present: (ViewController) -> Void) {
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
    let actionSheet = ActionSheetController(presentationData: presentationData)
    let dismissAction: () -> Void = { [weak actionSheet] in
        actionSheet?.dismissAnimated()
    }
    actionSheet.setItemGroups([
        ActionSheetItemGroup(items: [
            ActionSheetTextItem(title: strings.clearTimesConfirm),
            ActionSheetButtonItem(title: strings.clearTimes, color: .destructive, action: {
                dismissAction()
                let _ = (context.sharedContext.activeAccountContexts
                |> take(1)).start(next: { _, accounts, _ in
                    for (_, accountContext, _) in accounts {
                        let _ = accountContext.account.tghubTimes.clear().start()
                    }
                })
            })
        ]),
        ActionSheetItemGroup(items: [ActionSheetButtonItem(title: presentationData.strings.Common_Cancel, action: { dismissAction() })])
    ])
    present(actionSheet)
}

// MARK: - The target language

private final class TGHubTargetLanguageArguments {
    let select: (String?) -> Void

    init(select: @escaping (String?) -> Void) {
        self.select = select
    }
}

private struct TGHubTargetLanguageEntry: ItemListNodeEntry {
    let index: Int32
    let code: String?
    let title: String
    let isSelected: Bool

    var section: ItemListSectionId {
        return self.code == nil ? 0 : 1
    }

    var stableId: String {
        return self.code ?? ""
    }

    static func <(lhs: TGHubTargetLanguageEntry, rhs: TGHubTargetLanguageEntry) -> Bool {
        return lhs.index < rhs.index
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! TGHubTargetLanguageArguments
        let code = self.code
        return ItemListCheckboxItem(presentationData: presentationData, systemStyle: .glass, title: self.title, style: .left, checked: self.isSelected, zeroSeparatorInsets: false, sectionId: self.section, action: {
            arguments.select(code)
        })
    }
}

/// The languages of the Translation sheet's "To" menu. The choice is the one that menu keeps
/// (`TranslationSettings.translateToLanguage`); "App language" clears it.
private func tghubTargetLanguageController(context: AccountContext) -> ViewController {
    let arguments = TGHubTargetLanguageArguments(select: { code in
        let _ = updateTranslationSettingsInteractively(accountManager: context.sharedContext.accountManager, { settings in
            return settings.withUpdatedTranslateToLanguage(code)
        }).start()
    })

    let signal = combineLatest(queue: .mainQueue(),
        context.sharedContext.presentationData,
        context.sharedContext.accountManager.sharedData(keys: [ApplicationSpecificSharedDataKeys.translationSettings])
    )
    |> map { presentationData, sharedData -> (ItemListControllerState, (ItemListNodeState, Any)) in
        var presentationData = presentationData
        presentationData = presentationData.withUpdated(theme: presentationData.theme.withModalBlocksBackground())
        let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
        let settings = sharedData.entries[ApplicationSpecificSharedDataKeys.translationSettings]?.get(TranslationSettings.self) ?? TranslationSettings.defaultSettings
        let current = settings.translateToLanguage.flatMap { $0.isEmpty ? nil : $0 }

        var entries: [TGHubTargetLanguageEntry] = []
        entries.append(TGHubTargetLanguageEntry(index: 0, code: nil, title: strings.translateToAppLanguage, isSelected: current == nil))
        var addedLanguages = Set<String>()
        for code in popularTranslationLanguages + supportedTranslationLanguages {
            if supportedTranslationLanguages.contains(code), !addedLanguages.contains(code) {
                addedLanguages.insert(code)
                entries.append(TGHubTargetLanguageEntry(index: Int32(entries.count), code: code, title: tghubLanguageTitle(code, languageCode: presentationData.strings.baseLanguageCode), isSelected: current == code))
            }
        }

        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(strings.translateTo), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: entries, style: .blocks, animateChanges: false)
        return (controllerState, (listState, arguments))
    }

    return ItemListController(context: context, state: signal)
}
