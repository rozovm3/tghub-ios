import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import ItemListUI
import PresentationDataUtils
import AccountContext

// TGHub: Settings ▸ TGHub ▸ Ghost Mode, laid out as AyuGram's screen: a "Ghost Mode N/N" switch that turns
// every option on or off, its options as check marks under it (a long press locks one), then the options that
// shape what Ghost Mode does around the user's own actions.

public let tghubGhostModeSettingsIcon: UIImage? = renderSettingsIcon(name: "Item List/Icons/LastSeen", backgroundColors: [UIColor(rgb: 0x5e5ce6)])

private extension TGHubGhostModeOption {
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
        case .offline:
            return strings.sendOfflineAfterOnline
        }
    }
}

/// Turns Ghost Mode on or off as its switch does, or one option of it. With other devices in TGHub Sync, turning off asks
/// first where. `ended`: it is done, or the user has thought better of it.
func tghubSetGhostMode(context: AccountContext, option: TGHubGhostModeOption?, value: Bool, ended: @escaping () -> Void = {}) {
    guard let ghostMode = context.account.tghubGhostMode else {
        ended()
        return
    }
    let set: (TGHubGhostModeScope) -> Void = { scope in
        let _ = (ghostMode.updateSettings({ settings in
            if let option {
                return settings.with(option, value)
            }
            return settings.withGhostMode(value)
        }, turnsOff: scope, repeatsOn: option == nil && value)
        |> deliverOnMainQueue).start(completed: {
            ended()
        })
    }
    guard !value, let state = context.account.tghubSync?.currentState, state.connection == .connected, state.devices.contains(where: { !$0.isThis && $0.isConnected }) else {
        set(.thisDevice)
        return
    }
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
    let text = option.flatMap { strings.ghostModeOffItemQuestion($0.title(strings)) } ?? strings.ghostModeOffQuestion
    context.sharedContext.presentGlobalController(textAlertController(context: context, title: nil, text: text, actions: [
        TextAlertAction(type: .genericAction, title: strings.ghostModeOffHere, action: {
            set(.thisDevice)
        }),
        TextAlertAction(type: .genericAction, title: strings.ghostModeOffEverywhere, action: {
            set(.everywhere)
        }),
        TextAlertAction(type: .defaultAction, title: presentationData.strings.Common_Cancel, action: {
            ended()
        })
    ], actionLayout: .vertical, dismissOnOutsideTap: false), nil)
}

private final class TGHubGhostModeControllerArguments {
    let update: (@escaping (TGHubGhostModeSettings) -> TGHubGhostModeSettings) -> Void
    /// The whole of it with nil.
    let setGhostMode: (TGHubGhostModeOption?, Bool) -> Void
    let toggleOption: (TGHubGhostModeOption) -> Void
    let toggleExpanded: () -> Void
    let openExceptions: () -> Void

    init(update: @escaping (@escaping (TGHubGhostModeSettings) -> TGHubGhostModeSettings) -> Void, setGhostMode: @escaping (TGHubGhostModeOption?, Bool) -> Void, toggleOption: @escaping (TGHubGhostModeOption) -> Void, toggleExpanded: @escaping () -> Void, openExceptions: @escaping () -> Void) {
        self.update = update
        self.setGhostMode = setGhostMode
        self.toggleOption = toggleOption
        self.toggleExpanded = toggleExpanded
        self.openExceptions = openExceptions
    }
}

private enum TGHubGhostModeSection: Int32 {
    case ghostMode
    case exceptions
    case readAfterAction
    case scheduled
    case sendWithoutSound
    case stories
    case title
}

private enum TGHubGhostModeEntry: ItemListNodeEntry {
    case header(String)
    case ghostMode(title: String, isOn: Bool, options: [(TGHubGhostModeOption, String, Bool)], isExpanded: Bool)
    case footer(String)
    case exceptions(title: String, label: String)
    case readAfterAction(String, Bool)
    case readAfterActionFooter(String)
    case scheduled(String, Bool)
    case scheduledFooter(String)
    case sendWithoutSoundHeader(String)
    case sendWithoutSound(TGHubSendWithoutSound, String, Bool)
    case suggestStories(String, Bool)
    case suggestStoriesFooter(String)
    case ghostInTitle(String, Bool)
    case ghostInTitleFooter(String)

    var section: ItemListSectionId {
        switch self {
        case .header, .ghostMode, .footer:
            return TGHubGhostModeSection.ghostMode.rawValue
        case .exceptions:
            return TGHubGhostModeSection.exceptions.rawValue
        case .readAfterAction, .readAfterActionFooter:
            return TGHubGhostModeSection.readAfterAction.rawValue
        case .scheduled, .scheduledFooter:
            return TGHubGhostModeSection.scheduled.rawValue
        case .sendWithoutSoundHeader, .sendWithoutSound:
            return TGHubGhostModeSection.sendWithoutSound.rawValue
        case .suggestStories, .suggestStoriesFooter:
            return TGHubGhostModeSection.stories.rawValue
        case .ghostInTitle, .ghostInTitleFooter:
            return TGHubGhostModeSection.title.rawValue
        }
    }

    var stableId: Int32 {
        switch self {
        case .header:
            return 0
        case .ghostMode:
            return 1
        case .footer:
            return 2
        case .exceptions:
            return 3
        case .readAfterAction:
            return 4
        case .readAfterActionFooter:
            return 5
        case .scheduled:
            return 6
        case .scheduledFooter:
            return 7
        case .sendWithoutSoundHeader:
            return 8
        case let .sendWithoutSound(value, _, _):
            return 9 + value.rawValue
        case .suggestStories:
            return 20
        case .suggestStoriesFooter:
            return 21
        case .ghostInTitle:
            return 22
        case .ghostInTitleFooter:
            return 23
        }
    }

    static func ==(lhs: TGHubGhostModeEntry, rhs: TGHubGhostModeEntry) -> Bool {
        switch lhs {
        case let .header(text):
            if case .header(text) = rhs {
                return true
            }
            return false
        case let .ghostMode(title, isOn, options, isExpanded):
            if case let .ghostMode(rhsTitle, rhsIsOn, rhsOptions, rhsIsExpanded) = rhs, title == rhsTitle, isOn == rhsIsOn, isExpanded == rhsIsExpanded, options.count == rhsOptions.count {
                return zip(options, rhsOptions).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 && $0.2 == $1.2 }
            }
            return false
        case let .footer(text):
            if case .footer(text) = rhs {
                return true
            }
            return false
        case let .exceptions(title, label):
            if case .exceptions(title, label) = rhs {
                return true
            }
            return false
        case let .readAfterAction(text, value):
            if case .readAfterAction(text, value) = rhs {
                return true
            }
            return false
        case let .readAfterActionFooter(text):
            if case .readAfterActionFooter(text) = rhs {
                return true
            }
            return false
        case let .scheduled(text, value):
            if case .scheduled(text, value) = rhs {
                return true
            }
            return false
        case let .scheduledFooter(text):
            if case .scheduledFooter(text) = rhs {
                return true
            }
            return false
        case let .sendWithoutSoundHeader(text):
            if case .sendWithoutSoundHeader(text) = rhs {
                return true
            }
            return false
        case let .sendWithoutSound(option, text, value):
            if case .sendWithoutSound(option, text, value) = rhs {
                return true
            }
            return false
        case let .suggestStories(text, value):
            if case .suggestStories(text, value) = rhs {
                return true
            }
            return false
        case let .suggestStoriesFooter(text):
            if case .suggestStoriesFooter(text) = rhs {
                return true
            }
            return false
        case let .ghostInTitle(text, value):
            if case .ghostInTitle(text, value) = rhs {
                return true
            }
            return false
        case let .ghostInTitleFooter(text):
            if case .ghostInTitleFooter(text) = rhs {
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
        case let .header(text), let .sendWithoutSoundHeader(text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: self.section)
        case let .ghostMode(title, isOn, options, isExpanded):
            return ItemListExpandableSwitchItem(presentationData: presentationData, systemStyle: .glass, title: title, value: isOn, isExpanded: isExpanded, subItems: options.map { entry in
                return ItemListExpandableSwitchItem.SubItem(id: AnyHashable(entry.0.rawValue), title: entry.1, isSelected: entry.2, isEnabled: true)
            }, sectionId: self.section, style: .blocks, updated: { value in
                arguments.setGhostMode(nil, value)
            }, selectAction: {
                arguments.toggleExpanded()
            }, subAction: { item in
                guard let rawValue = item.id.base as? String, let option = TGHubGhostModeOption(rawValue: rawValue) else {
                    return
                }
                arguments.toggleOption(option)
            }, subLongAction: { item in
                guard let rawValue = item.id.base as? String, let option = TGHubGhostModeOption(rawValue: rawValue) else {
                    return
                }
                UIImpactFeedbackGenerator(style: .medium).tghubImpactOccurred()
                arguments.update({ settings in
                    return settings.withLocked(option, !settings.isLocked(option))
                })
            })
        case let .footer(text), let .readAfterActionFooter(text), let .scheduledFooter(text), let .suggestStoriesFooter(text), let .ghostInTitleFooter(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case let .exceptions(title, label):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: label, sectionId: self.section, style: .blocks, action: {
                arguments.openExceptions()
            })
        case let .readAfterAction(text, value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: text, value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.update({ settings in
                    var settings = settings
                    settings.readAfterAction = value
                    // As in AyuGram: reading the chat at the moment of sending would show what the delay hides.
                    if value {
                        settings.useScheduledMessages = false
                    }
                    return settings
                })
            })
        case let .scheduled(text, value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: text, value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.update({ settings in
                    var settings = settings
                    settings.useScheduledMessages = value
                    if value {
                        settings.readAfterAction = false
                    }
                    return settings
                })
            })
        case let .sendWithoutSound(option, text, value):
            return ItemListCheckboxItem(presentationData: presentationData, systemStyle: .glass, title: text, style: .left, checked: value, zeroSeparatorInsets: false, sectionId: self.section, action: {
                arguments.update({ settings in
                    var settings = settings
                    settings.sendWithoutSound = option
                    return settings
                })
            })
        case let .suggestStories(text, value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: text, value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.update({ settings in
                    var settings = settings
                    settings.suggestGhostModeForStories = value
                    return settings
                })
            })
        case let .ghostInTitle(text, value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: text, value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.update({ settings in
                    var settings = settings
                    settings.showGhostInTitle = value
                    return settings
                })
            })
        }
    }
}

private func tghubGhostModeEntries(strings: TGHubStrings, settings: TGHubGhostModeSettings, exceptions: String, isTurningOff: Bool, isExpanded: Bool) -> [TGHubGhostModeEntry] {
    var entries: [TGHubGhostModeEntry] = []
    let options = TGHubGhostModeOption.allCases
    let enabledCount = options.filter({ settings.value($0) }).count
    entries.append(.header(strings.ghostMode.uppercased()))
    entries.append(.ghostMode(title: "\(strings.ghostMode) \(enabledCount)/\(options.count)", isOn: settings.isGhostModeActive && !isTurningOff, options: options.map { option in
        let title = settings.isLocked(option) ? "\(option.title(strings)) 🔒" : option.title(strings)
        return (option, title, settings.value(option))
    }, isExpanded: isExpanded))
    entries.append(.footer(strings.lockHint + "\n\n" + strings.ghostModeFooter))
    entries.append(.exceptions(title: strings.chatExceptions, label: exceptions))
    entries.append(.readAfterAction(strings.readAfterAction, settings.readAfterAction))
    entries.append(.readAfterActionFooter(strings.readAfterActionFooter))
    entries.append(.scheduled(strings.useScheduledMessages, settings.useScheduledMessages))
    entries.append(.scheduledFooter(strings.useScheduledMessagesFooter))
    entries.append(.sendWithoutSoundHeader(strings.sendWithoutSound.uppercased()))
    for (option, title) in [(TGHubSendWithoutSound.never, strings.sendWithoutSoundNever), (.inGhostMode, strings.sendWithoutSoundInGhostMode), (.always, strings.sendWithoutSoundAlways)] {
        entries.append(.sendWithoutSound(option, title, settings.sendWithoutSound == option))
    }
    entries.append(.suggestStories(strings.suggestGhostModeForStories, settings.suggestGhostModeForStories))
    entries.append(.suggestStoriesFooter(strings.suggestGhostModeForStoriesFooter))
    entries.append(.ghostInTitle(strings.showGhostInTitle, settings.showGhostInTitle))
    entries.append(.ghostInTitleFooter(strings.showGhostInTitleFooter))
    return entries
}

public func tghubGhostModeController(context: AccountContext) -> ViewController {
    let ghostMode = context.account.tghubGhostMode!
    let isExpanded = ValuePromise<Bool>(false, ignoreRepeated: true)
    let isExpandedValue = Atomic<Bool>(value: false)
    // The switch has moved already while the user is asked where; if they cancel, it goes back.
    let isTurningOff = ValuePromise<Bool>(false, ignoreRepeated: true)
    var pushControllerImpl: ((ViewController) -> Void)?

    let arguments = TGHubGhostModeControllerArguments(update: { f in
        let _ = ghostMode.updateSettings(f).start()
    }, setGhostMode: { option, value in
        isTurningOff.set(option == nil && !value)
        tghubSetGhostMode(context: context, option: option, value: value, ended: {
            isTurningOff.set(false)
        })
    }, toggleOption: { option in
        tghubSetGhostMode(context: context, option: option, value: !ghostMode.current.value(option))
    }, toggleExpanded: {
        isExpanded.set(isExpandedValue.modify { !$0 })
    }, openExceptions: {
        pushControllerImpl?(tghubChatExceptionsController(context: context))
    })

    let signal = combineLatest(queue: .mainQueue(),
        context.sharedContext.presentationData,
        ghostMode.settings(),
        tghubChatExceptionsLabel(context: context),
        isTurningOff.get(),
        isExpanded.get()
    )
    |> map { presentationData, settings, exceptions, isTurningOff, isExpanded -> (ItemListControllerState, (ItemListNodeState, Any)) in
        var presentationData = presentationData
        presentationData = presentationData.withUpdated(theme: presentationData.theme.withModalBlocksBackground())
        let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)

        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(strings.ghostMode), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: tghubGhostModeEntries(strings: strings, settings: settings, exceptions: exceptions, isTurningOff: isTurningOff, isExpanded: isExpanded), style: .blocks, animateChanges: true)
        return (controllerState, (listState, arguments))
    }

    let controller = ItemListController(context: context, state: signal)
    pushControllerImpl = { [weak controller] c in
        controller?.push(c)
    }
    return controller
}
