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
    // TGHub: v1.1.
    case hideRead
    case readAfterAction
    case scheduled
    case sendWithoutSound
    case stories
}

private enum TGHubGhostModeEntry: ItemListNodeEntry {
    case header(String)
    case ghostMode(title: String, isOn: Bool, options: [(TGHubGhostModeOption, String, Bool)], isExpanded: Bool)
    case footer(String)
    // TGHub: v1.1, "Hide read on my side": its own row, outside the switch's options.
    case hideRead(String, Bool)
    case hideReadFooter(String)
    case readAfterAction(String, Bool)
    case readAfterActionFooter(String)
    case scheduled(String, Bool)
    case scheduledFooter(String)
    case sendWithoutSoundHeader(String)
    case sendWithoutSound(TGHubSendWithoutSound, String, Bool)
    case suggestStories(String, Bool)
    case suggestStoriesFooter(String)

    var section: ItemListSectionId {
        switch self {
        case .header, .ghostMode, .footer:
            return TGHubGhostModeSection.ghostMode.rawValue
        case .hideRead, .hideReadFooter:
            return TGHubGhostModeSection.hideRead.rawValue
        case .readAfterAction, .readAfterActionFooter:
            return TGHubGhostModeSection.readAfterAction.rawValue
        case .scheduled, .scheduledFooter:
            return TGHubGhostModeSection.scheduled.rawValue
        case .sendWithoutSoundHeader, .sendWithoutSound:
            return TGHubGhostModeSection.sendWithoutSound.rawValue
        case .suggestStories, .suggestStoriesFooter:
            return TGHubGhostModeSection.stories.rawValue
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
        case .hideRead:
            return 3
        case .hideReadFooter:
            return 4
        case .readAfterAction:
            return 5
        case .readAfterActionFooter:
            return 6
        case .scheduled:
            return 7
        case .scheduledFooter:
            return 8
        case .sendWithoutSoundHeader:
            return 9
        case let .sendWithoutSound(value, _, _):
            return 10 + value.rawValue
        case .suggestStories:
            return 20
        case .suggestStoriesFooter:
            return 21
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
        case let .hideRead(text, value):
            if case .hideRead(text, value) = rhs {
                return true
            }
            return false
        case let .hideReadFooter(text):
            if case .hideReadFooter(text) = rhs {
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
                arguments.update({ settings in
                    return settings.withGhostMode(value)
                })
            }, selectAction: {
                arguments.toggleExpanded()
            }, subAction: { item in
                guard let rawValue = item.id.base as? String, let option = TGHubGhostModeOption(rawValue: rawValue) else {
                    return
                }
                arguments.update({ settings in
                    return settings.with(option, !settings.value(option))
                })
            }, subLongAction: { item in
                guard let rawValue = item.id.base as? String, let option = TGHubGhostModeOption(rawValue: rawValue) else {
                    return
                }
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                arguments.update({ settings in
                    return settings.withLocked(option, !settings.isLocked(option))
                })
            })
        case let .footer(text), let .hideReadFooter(text), let .readAfterActionFooter(text), let .scheduledFooter(text), let .suggestStoriesFooter(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case let .hideRead(text, value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: text, value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.update({ settings in
                    var settings = settings
                    settings.hideReadLocally = value
                    return settings
                })
            })
        case let .readAfterAction(text, value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: text, value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.update({ settings in
                    var settings = settings
                    settings.readAfterAction = value
                    return settings
                })
            })
        case let .scheduled(text, value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: text, value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.update({ settings in
                    var settings = settings
                    settings.useScheduledMessages = value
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
        }
    }
}

private func tghubGhostModeEntries(strings: TGHubStrings, settings: TGHubGhostModeSettings, isExpanded: Bool) -> [TGHubGhostModeEntry] {
    var entries: [TGHubGhostModeEntry] = []
    let options = TGHubGhostModeOption.allCases
    let enabledCount = options.filter({ settings.value($0) }).count
    entries.append(.header(strings.ghostMode.uppercased()))
    entries.append(.ghostMode(title: "\(strings.ghostMode) \(enabledCount)/\(options.count)", isOn: settings.isGhostModeActive, options: options.map { option in
        let title = settings.isLocked(option) ? "\(option.title(strings)) 🔒" : option.title(strings)
        return (option, title, settings.value(option))
    }, isExpanded: isExpanded))
    entries.append(.footer(strings.lockHint + "\n\n" + strings.ghostModeFooter))
    // TGHub: v1.1, not counted in N/N and not changed by the switch.
    entries.append(.hideRead(strings.hideReadLocally, settings.hideReadLocally))
    entries.append(.hideReadFooter(strings.hideReadLocallyFooter))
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
