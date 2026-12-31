import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import TelegramStringFormatting
import TextFormat
import ItemListUI
import PresentationDataUtils
import AccountContext
import ChatTimerScreen

// TGHub: Settings ▸ TGHub ▸ Sync ▸ "Connect a Device" and "Devices".

// MARK: - Connect a Device

func tghubSyncPairingController(context: AccountContext, sync: TGHubSyncContext) -> ViewController {
    let arguments = TGHubSyncArguments(context: context, perform: { action in
        switch action {
        case .newCode:
            sync.invite(insists: false)
        case .codeAnyway:
            sync.invite(insists: true)
        case .approve:
            sync.approve(true)
        case .decline:
            sync.approve(false)
        default:
            break
        }
    })

    // "Connect" cannot be pressed at once: the name has to be read first.
    let pairing = sync.state
    |> map { state -> TGHubSyncState.Pairing in
        return state.pairing
    }
    |> distinctUntilChanged
    let entries = pairing
    |> mapToSignal { pairing -> Signal<(TGHubSyncState.Pairing, Bool), NoError> in
        let disabled: Signal<(TGHubSyncState.Pairing, Bool), NoError> = .single((pairing, false))
        guard case .asks = pairing else {
            return disabled
        }
        let enabled: Signal<(TGHubSyncState.Pairing, Bool), NoError> = .single((pairing, true))
        return disabled
        |> then(enabled
        |> delay(2.0, queue: Queue.mainQueue()))
    }
    |> map { pairing, isEnabled -> (PresentationData) -> [TGHubSyncEntry] in
        return { presentationData in
            let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
            switch pairing {
            case .idle, .starting:
                return [TGHubSyncEntry(0, 0, .text(strings.syncGettingCode))]
            case let .code(code, until):
                let time = stringForMessageTimestamp(timestamp: until, dateTimeFormat: presentationData.dateTimeFormat)
                return [
                    TGHubSyncEntry(1, 0, .text(strings.syncEnterThisCode)),
                    TGHubSyncEntry(2, 0, .code(code)),
                    TGHubSyncEntry(3, 0, .text(strings.syncCodeValidUntil(time)))
                ]
            case let .asks(name, platform, created):
                let date = stringForMediumDate(timestamp: created, strings: presentationData.strings, dateTimeFormat: presentationData.dateTimeFormat)
                return [
                    TGHubSyncEntry(4, 0, .header(strings.syncConnectDeviceQuestion)),
                    TGHubSyncEntry(4, 1, .device(title: name, details: "\(platform)\n\(strings.syncLoggedInOn(date))", isEnabled: false)),
                    TGHubSyncEntry(4, 2, .text(strings.syncConnectDeviceText)),
                    TGHubSyncEntry(5, 0, .button(title: strings.syncConnect, isDestructive: false, isEnabled: isEnabled), .approve),
                    TGHubSyncEntry(5, 1, .button(title: strings.syncDecline, isDestructive: true, isEnabled: true), .decline)
                ]
            case .done:
                return [TGHubSyncEntry(6, 0, .text(strings.syncDeviceConnected))]
            case let .failed(failure):
                if failure == .suspicious {
                    return [
                        TGHubSyncEntry(7, 0, .text(strings.syncThreeFailures)),
                        TGHubSyncEntry(7, 1, .button(title: strings.syncInviteAnyway, isDestructive: true, isEnabled: true), .codeAnyway)
                    ]
                }
                return [
                    TGHubSyncEntry(8, 0, .text(strings.syncPairingFailed(failure))),
                    TGHubSyncEntry(8, 1, .button(title: strings.syncNewCode, isDestructive: false, isEnabled: true), .newCode)
                ]
            case .tooManyAttempts:
                return [
                    TGHubSyncEntry(7, 0, .text(strings.syncThreeFailures)),
                    TGHubSyncEntry(7, 1, .button(title: strings.syncInviteAnyway, isDestructive: true, isEnabled: true), .codeAnyway)
                ]
            case .tooYoung:
                return [TGHubSyncEntry(9, 0, .text(strings.syncInviteTooYoung))]
            case .unavailable:
                return [
                    TGHubSyncEntry(8, 0, .text(strings.syncCodeUnavailable)),
                    TGHubSyncEntry(8, 1, .button(title: strings.syncNewCode, isDestructive: false, isEnabled: true), .newCode)
                ]
            }
        }
    }

    let controller = tghubSyncScreen(context: context, title: { $0.syncConnectDevice }, arguments: arguments, entries: entries)
    controller.didAppear = { [weak controller] firstTime in
        if firstTime {
            controller?.hideFromScreenshots()
        }
    }
    controller.left = {
        sync.stopPairing()
    }
    sync.invite(insists: false)
    return controller
}

// MARK: - Devices

func tghubSyncDevicesController(context: AccountContext, sync: TGHubSyncContext) -> ViewController {
    let present: (ViewController) -> Void = { c in
        context.sharedContext.presentGlobalController(c, nil)
    }
    // Telegram's own list, for the comparison: nil until it has come.
    let sessions = Atomic<[RecentAccountSession]?>(value: nil)
    let sessionsPromise = Promise<[RecentAccountSession]?>()
    let noSessions: Signal<[RecentAccountSession]?, NoError> = .single(nil)
    sessionsPromise.set(noSessions
    |> then(
        tghubSyncTelegramSessions(engine: context.engine)
        |> map { value -> [RecentAccountSession]? in
            return value
        }
    )
    |> beforeNext { value in
        let _ = sessions.swap(value)
    })

    let hasEnded: (TGHubSyncDevice, [RecentAccountSession]?) -> Bool = { device, sessions in
        // An empty list is no answer: this session itself is always in it.
        guard let sessions, !sessions.isEmpty else {
            return false
        }
        return !sessions.contains(where: { device.isSame(as: $0) })
    }

    func revoke(_ device: TGHubSyncDevice, _ since: Int32?) {
        let ended = hasEnded(device, sessions.with { $0 })
        let _ = (sync.revoke(device, sessionHasEnded: ended, since: since)
        |> deliverOnMainQueue).start(next: { problem in
            let strings = tghubSyncStrings(context)
            guard let problem else {
                var texts: [String] = []
                if since != nil {
                    texts.append(strings.syncCheckTerms)
                }
                if !ended {
                    texts.append(strings.syncEndSession)
                }
                if !texts.isEmpty {
                    present(tghubSyncAlert(context: context, text: texts.joined(separator: "\n\n")))
                }
                return
            }
            switch problem {
            case .tooYoung:
                present(tghubSyncAlert(context: context, text: strings.syncTooYoung))
            case .notKnown:
                if device.isConnected {
                    present(tghubSyncQuestion(context: context, title: device.name, text: strings.syncUndoNotKnown, answer: strings.syncDisconnect, isDestructive: true, action: {
                        revoke(device, nil)
                    }))
                } else {
                    present(tghubSyncAlert(context: context, text: strings.syncUndoNotKnownDisconnected))
                }
            case .failed:
                present(tghubSyncAlert(context: context, text: strings.syncRevokeFailed))
            }
        })
    }

    let askSince: (TGHubSyncDevice) -> Void = { device in
        let now = Int32(Date().timeIntervalSince1970)
        let controller = ChatTimerScreen(
            context: context,
            configuration: ChatTimerScreen.Configuration(
                style: .default,
                title: { strings in
                    return TGHubStrings(languageCode: strings.baseLanguageCode).syncLastHad
                },
                picker: .dateTime,
                currentValue: now,
                minimumDate: Date(timeIntervalSince1970: Double(min(device.joined, now))),
                maximumDate: Date(timeIntervalSince1970: Double(now)),
                pickerValueMapping: .rawTimestamp,
                primaryActionTitle: { strings, _, _ in
                    return strings.Common_Next
                }
            ),
            completion: { value in
                guard let value else {
                    return
                }
                let presentationData = context.sharedContext.currentPresentationData.with { $0 }
                let strings = tghubSyncStrings(context)
                let date = stringForMediumDate(timestamp: value, strings: presentationData.strings, dateTimeFormat: presentationData.dateTimeFormat)
                present(tghubSyncQuestion(context: context, title: "\(device.name), \(date)", text: "\(strings.syncUndoText)\n\n\(strings.syncUndoSoon)", answer: strings.syncDisconnect, isDestructive: true, action: {
                    revoke(device, value)
                }))
            }
        )
        present(controller)
    }

    let arguments = TGHubSyncArguments(context: context, perform: { action in
        guard case let .device(index) = action else {
            return
        }
        let devices = sync.currentState.devices
        guard index >= 0, index < devices.count, !devices[index].isThis else {
            return
        }
        let device = devices[index]
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        let strings = tghubSyncStrings(context)
        var actions: [TextAlertAction] = []
        if device.isConnected {
            actions.append(TextAlertAction(type: .destructiveAction, title: strings.syncDisconnectDevice, action: {
                revoke(device, nil)
            }))
        }
        // Also for one that is disconnected already: what it wrote can still be taken back.
        actions.append(TextAlertAction(type: .destructiveAction, title: strings.syncStolen, action: {
            askSince(device)
        }))
        actions.append(TextAlertAction(type: .defaultAction, title: presentationData.strings.Common_Cancel, action: {}))
        present(textAlertController(context: context, title: device.name, text: strings.syncDisconnectDeviceText, actions: actions, actionLayout: .vertical))
    })

    let entries = combineLatest(queue: .mainQueue(), sync.state, sessionsPromise.get())
    |> map { state, sessions -> (PresentationData) -> [TGHubSyncEntry] in
        return { presentationData in
            let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
            var entries: [TGHubSyncEntry] = []
            for (index, device) in state.devices.enumerated() {
                let date = stringForMediumDate(timestamp: device.joined, strings: presentationData.strings, dateTimeFormat: presentationData.dateTimeFormat)
                var details = [device.platform]
                if device.isThis {
                    details.append(strings.syncThisDevice)
                }
                details.append(device.isConnected ? strings.syncConnectedOn(date) : strings.syncDisconnected)
                if device.isPending {
                    details.append(device.isConnected ? strings.syncDevicePending : strings.syncDeviceUndoing)
                }
                if !device.isThis && device.isConnected && hasEnded(device, sessions) {
                    details.append(strings.syncSessionEnded)
                }
                entries.append(TGHubSyncEntry(0, Int32(index), .device(title: device.name, details: details.joined(separator: "\n"), isEnabled: !device.isThis), .device(index)))
            }
            if state.devices.contains(where: { !$0.isThis }) {
                entries.append(TGHubSyncEntry(0, 900, .text(strings.syncDevicesFooter)))
            }
            return entries
        }
    }
    return tghubSyncScreen(context: context, title: { $0.syncDevices }, arguments: arguments, entries: entries)
}
