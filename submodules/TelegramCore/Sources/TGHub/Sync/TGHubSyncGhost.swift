import Foundation
import Postbox
import SwiftSignalKit

// TGHub Sync: Ghost Mode on several devices. Turning it on goes to all of them, wherever it was turned on. Turning it
// off goes to the others only if the user says so, and there it waits until the application is open on the screen: it is
// applied together with a notice, and by itself sends nothing to Telegram. All of this is about the five options of the
// "Ghost Mode" switch; the other settings only ever become more private through Sync.

/// Where the options of Ghost Mode that the user turns off are turned off. Turning on is always for all devices.
public enum TGHubGhostModeScope {
    case thisDevice
    case everywhere
}

extension TGHubGhostModeOption {
    var tghubSyncItem: TGHubSyncGhostItem {
        switch self {
        case .readMessages:
            return .read
        case .readStories:
            return .stories
        case .online:
            return .online
        case .typing:
            return .typing
        case .offline:
            return .offline
        }
    }

    init?(_ item: TGHubSyncGhostItem) {
        guard let option = TGHubGhostModeOption.allCases.first(where: { $0.tghubSyncItem == item }) else {
            return nil
        }
        self = option
    }
}

/// What the user's change of Ghost Mode tells the other devices. `repeatsOn`: every option that is on and not locked is
/// passed, also if it was on before: on another device it may be off.
func tghubSyncGhostValues(from previous: TGHubGhostModeSettings, to settings: TGHubGhostModeSettings, turnsOff scope: TGHubGhostModeScope, repeatsOn: Bool) -> [(item: TGHubSyncGhostItem, value: UInt32)] {
    var result: [(item: TGHubSyncGhostItem, value: UInt32)] = []
    let old = previous.tghubSyncValues
    for (item, value) in settings.tghubSyncValues {
        guard let oldValue = old.first(where: { $0.item == item })?.value else {
            continue
        }
        let isPassed: Bool
        if let option = TGHubGhostModeOption(item) {
            if value != 0 {
                isPassed = oldValue == 0 || (repeatsOn && !settings.isLocked(option))
            } else {
                isPassed = oldValue != 0 && scope == .everywhere
            }
        } else {
            isPassed = item.privacy(value) > item.privacy(oldValue)
        }
        if isPassed {
            result.append((item: item, value: value))
        }
    }
    return result
}

/// What becomes of a value set on another device.
enum TGHubSyncGhostChange: Equatable {
    case ignore
    case apply
    /// Turning off waits for the open screen.
    case wait
    /// It is on everywhere again: what waited is not wanted any more.
    case forget
}

/// `common`: the last value the devices had in common, if this one has heard of any; the engine also tells what was so
/// already. `isRepeating`: it tells all it has once more, because this device has asked for it. `isCatchingUp`: this
/// device has just been connected and has not read everything yet. In doubt the more private value counts.
func tghubSyncGhostChange(_ item: TGHubSyncGhostItem, _ value: UInt32, common: UInt32?, settings: TGHubGhostModeSettings, isRepeating: Bool, isCatchingUp: Bool) -> TGHubSyncGhostChange {
    guard let current = settings.tghubSyncValues.first(where: { $0.item == item })?.value else {
        return .ignore
    }
    guard let option = TGHubGhostModeOption(item) else {
        return item.privacy(value) > item.privacy(current) ? .apply : .ignore
    }
    if value != 0 {
        return current == 0 ? .apply : .forget
    }
    // It was off already: whoever has it on here has decided so since.
    if common == 0 || isRepeating || isCatchingUp || current == 0 || settings.isLocked(option) {
        return .ignore
    }
    return .wait
}

/// Turns off what waited for it, as far as it is still on and not locked; returns what was turned off.
func tghubSyncTurnOff(_ items: [TGHubSyncGhostItem], in settings: inout TGHubGhostModeSettings) -> [TGHubGhostModeOption] {
    var result: [TGHubGhostModeOption] = []
    for option in items.compactMap({ TGHubGhostModeOption($0) }) {
        if settings.value(option) && !settings.isLocked(option) {
            settings = settings.with(option, false)
            result.append(option)
        }
    }
    return result
}

/// The row of an option another device has turned off, while it waits.
func tghubSyncGhostOffRow(_ item: TGHubSyncGhostItem) -> Data {
    return TGHubSyncRow.key(TGHubSyncRow.ghostOff, number: Int64(item.rawValue))
}

public extension TGHubGhostModeContext {
    /// Turns off here what another device has turned off everywhere, and tells what that was. Only while the application
    /// is open on the screen, together with a notice. Neither "online" nor "typing" goes out before the user's next action.
    func applyTurnedOffElsewhere() -> Signal<[TGHubGhostModeOption], NoError> {
        return self.postbox.transaction { transaction -> [TGHubGhostModeOption] in
            guard let rows = transaction.tghubSyncRows else {
                return []
            }
            let waiting = rows.rows(prefix: TGHubSyncRow.ghostOff)
            if waiting.isEmpty {
                return []
            }
            var items: [TGHubSyncGhostItem] = []
            for row in waiting {
                rows.remove(row.key)
                if let number = TGHubSyncRow.number(row.key), let rawValue = UInt64(exactly: number), let item = TGHubSyncGhostItem(rawValue: rawValue) {
                    items.append(item)
                }
            }
            var settings = transaction.getPreferencesEntry(key: TGHubGhostModeKeys.account)?.get(TGHubGhostModeSettings.self) ?? .default
            let options = tghubSyncTurnOff(items, in: &settings)
            if options.isEmpty {
                return []
            }
            // Before the settings are in effect.
            self.holdActions(online: options.contains(.online), typing: options.contains(.typing))
            transaction.setPreferencesEntry(key: TGHubGhostModeKeys.account, value: PreferencesEntry(settings))
            return options
        }
    }

    /// "Keep On Here": turns them on again on this device only.
    func keepOnHere(_ options: [TGHubGhostModeOption]) -> Signal<Never, NoError> {
        return self.postbox.transaction { transaction -> Void in
            var settings = transaction.getPreferencesEntry(key: TGHubGhostModeKeys.account)?.get(TGHubGhostModeSettings.self) ?? .default
            for option in options {
                settings = settings.with(option, true)
            }
            transaction.setPreferencesEntry(key: TGHubGhostModeKeys.account, value: PreferencesEntry(settings))
        }
        |> ignoreValues
    }
}
