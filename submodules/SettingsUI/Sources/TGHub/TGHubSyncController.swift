import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import TelegramStringFormatting
import ItemListUI
import PresentationDataUtils
import AccountContext

// TGHub: Settings ▸ TGHub ▸ Sync, each account's own. Until an invitation is opened and answered it only explains
// itself. Behaviour and texts: docs/spec/sync-clients.md in the TGHub repository.

public let tghubSyncSettingsIcon: UIImage? = renderSettingsIcon(name: "Item List/Icons/Devices", backgroundColors: [UIColor(rgb: 0x34aadc)])

/// The moment of a notice in words. Only `restored` tells one.
func tghubSyncNoticeText(_ notice: TGHubSyncNotice, strings: TGHubStrings, presentationData: PresentationData) -> String {
    let date = notice.date > 0 ? stringForMediumDate(timestamp: notice.date, strings: presentationData.strings, dateTimeFormat: presentationData.dateTimeFormat) : nil
    return strings.syncNotice(notice, date: date)
}

/// What is hidden with a disconnected device. `index`: the first row of these.
private func tghubSyncHiddenEntries(_ state: TGHubSyncState, section: ItemListSectionId, index: Int32, strings: TGHubStrings) -> [TGHubSyncEntry] {
    if state.hiddenCount <= 0 {
        return []
    }
    return [
        TGHubSyncEntry(section, index, .text(strings.syncHidden(state.hiddenCount, devices: state.hiddenDevices))),
        TGHubSyncEntry(section, index + 1, .screen(title: strings.syncShowHidden, label: ""), .showHidden),
        TGHubSyncEntry(section, index + 2, .button(title: strings.syncBringBack, isDestructive: false, isEnabled: true), .bringBack),
        TGHubSyncEntry(section, index + 3, .button(title: strings.syncDeleteHidden, isDestructive: true, isEnabled: true), .deleteHidden)
    ]
}

/// Nothing is deleted by age until the user has answered this. `index`: the first row of these.
private func tghubSyncTermsEntries(_ state: TGHubSyncState, section: ItemListSectionId, index: Int32, strings: TGHubStrings) -> [TGHubSyncEntry] {
    if !state.termsAreHeld {
        return []
    }
    return [
        TGHubSyncEntry(section, index, .text(strings.syncTermsHeld)),
        TGHubSyncEntry(section, index + 1, .button(title: strings.syncKeepTerms, isDestructive: false, isEnabled: true), .keepTerms),
        TGHubSyncEntry(section, index + 2, .button(title: strings.syncChangeTerms, isDestructive: false, isEnabled: true), .changeTerms)
    ]
}

/// Asks before this device is disconnected. What others have erased and is still here goes only if the user was told.
private func tghubSyncAskLeaving(context: AccountContext, sync: TGHubSyncContext, text: String, present: @escaping (ViewController) -> Void) {
    let _ = (sync.erasedCount()
    |> deliverOnMainQueue).start(next: { count in
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        let strings = tghubSyncStrings(context)
        if count == 0 {
            present(tghubSyncQuestion(context: context, title: strings.syncDisconnectThis, text: text, answer: strings.syncDisconnect, isDestructive: true, action: {
                sync.leave(withoutWaiting: false, deletesErased: false)
            }))
            return
        }
        present(textAlertController(context: context, title: strings.syncDisconnectThis, text: text + "\n\n" + strings.syncErasedElsewhere(count), actions: [
            TextAlertAction(type: .destructiveAction, title: strings.syncDisconnect, action: {
                sync.leave(withoutWaiting: false, deletesErased: true)
            }),
            TextAlertAction(type: .genericAction, title: strings.syncRestoreAndDisconnect, action: {
                sync.leave(withoutWaiting: false, deletesErased: false)
            }),
            TextAlertAction(type: .defaultAction, title: presentationData.strings.Common_Cancel, action: {})
        ], actionLayout: .vertical))
    })
}

private func tghubSyncOffEntries(_ state: TGHubSyncState, strings: TGHubStrings) -> [TGHubSyncEntry] {
    var entries: [TGHubSyncEntry] = []
    if let stop = state.stop {
        entries.append(TGHubSyncEntry(0, 0, .text(strings.syncStop(stop, device: state.stopDevice))))
        if state.previousServer != nil {
            entries.append(TGHubSyncEntry(0, 1, .button(title: strings.syncCreateAgain, isDestructive: false, isEnabled: true), .createAgain))
            entries.append(TGHubSyncEntry(0, 2, .button(title: strings.syncConnectByCode, isDestructive: false, isEnabled: true), .connectByCode))
        }
    }
    entries.append(contentsOf: tghubSyncHiddenEntries(state, section: 0, index: 3, strings: strings))
    entries.append(contentsOf: tghubSyncTermsEntries(state, section: 0, index: 7, strings: strings))
    entries.append(TGHubSyncEntry(1, 0, .text(strings.syncIntro)))
    entries.append(TGHubSyncEntry(2, 0, .button(title: strings.syncPasteLink, isDestructive: false, isEnabled: true), .paste))
    entries.append(TGHubSyncEntry(2, 1, .text(strings.syncPasteLinkFooter)))
    if let problem = state.proxyProblem {
        entries.append(TGHubSyncEntry(3, 0, .text(strings.syncProxy(problem))))
    }
    return entries
}

func tghubSyncSize(_ bytes: Int64, _ presentationData: PresentationData) -> String {
    return dataSizeString(bytes, formatting: DataSizeStringFormatting(presentationData: presentationData))
}

private func tghubSyncConnectedEntries(_ state: TGHubSyncState, facts: TGHubSyncFacts?, strings: TGHubStrings, presentationData: PresentationData) -> [TGHubSyncEntry] {
    var entries: [TGHubSyncEntry] = []
    if state.stop == .fork {
        entries.append(TGHubSyncEntry(10, 0, .text(strings.syncStop(.fork, device: state.stopDevice))))
        entries.append(TGHubSyncEntry(10, 1, .button(title: strings.syncTryAgain, isDestructive: false, isEnabled: true), .tryAgain))
    }
    if !state.notices.isEmpty {
        for (index, notice) in state.notices.enumerated() {
            entries.append(TGHubSyncEntry(11, Int32(index), .text(tghubSyncNoticeText(notice, strings: strings, presentationData: presentationData))))
        }
    }
    if state.refusedServer != nil {
        entries.append(TGHubSyncEntry(11, 899, .button(title: strings.syncPasteLink, isDestructive: false, isEnabled: true), .paste))
    }
    if !state.notices.isEmpty {
        entries.append(TGHubSyncEntry(11, 900, .button(title: strings.syncHideWarnings, isDestructive: false, isEnabled: true), .hideNotices))
    }
    entries.append(contentsOf: tghubSyncHiddenEntries(state, section: 11, index: 901, strings: strings))
    entries.append(contentsOf: tghubSyncTermsEntries(state, section: 11, index: 905, strings: strings))

    entries.append(TGHubSyncEntry(12, 0, .value(title: strings.syncStatus, label: strings.syncStatusTitle(state.status))))
    if let facts {
        let format = TGHubTimesFormat(strings: presentationData.strings, dateTimeFormat: presentationData.dateTimeFormat)
        entries.append(TGHubSyncEntry(12, 1, .fact(title: strings.syncLast, details: facts.syncedAt == 0 ? strings.syncNever : format.syncMoment(facts.syncedAt))))
        // The numbers may be a second old.
        let records = state.status == .upToDate ? 0 : facts.records
        if records > 0 || facts.uploads > 0 {
            entries.append(TGHubSyncEntry(12, 2, .fact(title: strings.syncWaitUpload, details: strings.syncRecordsAndFiles(records, facts.uploads))))
        }
    }
    if let problem = state.proxyProblem {
        entries.append(TGHubSyncEntry(12, 4, .text(strings.syncProxy(problem))))
    }

    let isStopped = state.stop != nil
    entries.append(TGHubSyncEntry(13, 0, .button(title: strings.syncConnectDevice, isDestructive: false, isEnabled: !isStopped && !state.isLeaving), .connectDevice))
    let devices = state.devices.filter { $0.isConnected }
    entries.append(TGHubSyncEntry(13, 1, .screen(title: strings.syncDevices, label: devices.isEmpty ? "" : "\(devices.count)"), .devices))

    entries.append(TGHubSyncEntry(14, 0, .toggle(title: strings.syncUploadMedia, value: state.uploadsMedia), .uploadsMedia))
    entries.append(TGHubSyncEntry(14, 1, .toggle(title: strings.syncWifiOnly, value: state.wifiOnly), .wifiOnly))
    entries.append(TGHubSyncEntry(14, 2, .toggle(title: strings.syncDownloadMedia, value: state.downloadsMedia), .downloadsMedia))

    if let facts, let used = facts.used {
        entries.append(TGHubSyncEntry(15, 0, .value(title: strings.syncUsed, label: strings.syncUsedOf(tghubSyncSize(used, presentationData), facts.limit.map { tghubSyncSize($0, presentationData) }))))
    }
    entries.append(TGHubSyncEntry(15, 1, .value(title: strings.syncServer, label: state.host ?? "")))
    entries.append(TGHubSyncEntry(15, 2, .screen(title: strings.syncDiagnostics, label: ""), .diagnostics))

    if state.isLeaving {
        entries.append(TGHubSyncEntry(16, 1, .button(title: strings.syncLeaveNow, isDestructive: true, isEnabled: true), .leaveNow))
        entries.append(TGHubSyncEntry(16, 2, .text(strings.syncLeaving)))
    } else {
        entries.append(TGHubSyncEntry(16, 0, .button(title: strings.syncDisconnectThis, isDestructive: true, isEnabled: true), .disconnect))
    }
    return entries
}

/// A debug build can check the core and the encoding on the device.
private func tghubSyncDebugEntries() -> [TGHubSyncEntry] {
    #if DEBUG
    return [TGHubSyncEntry(30, 0, .button(title: "Self-Test", isDestructive: false, isEnabled: true), .selfTest)]
    #else
    return []
    #endif
}

public func tghubSyncController(context: AccountContext) -> ViewController {
    guard let sync = context.account.tghubSync else {
        return tghubSyncAlert(context: context, text: tghubSyncStrings(context).syncJoinFailed)
    }

    var pushControllerImpl: ((ViewController) -> Void)?
    var navigationControllerImpl: (() -> NavigationController?)?
    let present: (ViewController) -> Void = { c in
        context.sharedContext.presentGlobalController(c, nil)
    }

    let arguments = TGHubSyncArguments(context: context, perform: { action in
        let strings = tghubSyncStrings(context)
        switch action {
        case .paste:
            guard let text = UIPasteboard.general.string, TGHubSyncInvitation.isInvitation(text) else {
                present(tghubSyncAlert(context: context, text: strings.syncNoLink))
                return
            }
            tghubOpenSyncLink(context: context, url: text, navigationController: navigationControllerImpl?())
        case .createAgain:
            if let invitation = sync.currentState.previousServer {
                sync.connect(invitation, code: nil)
            }
        case .connectByCode:
            if let invitation = sync.currentState.previousServer {
                pushControllerImpl?(tghubSyncCodeController(context: context, sync: sync, invitation: invitation))
            }
        case .cancelConnecting:
            sync.cancelConnecting()
        case .hideNotices:
            for notice in sync.currentState.notices {
                sync.dismissNotice(notice)
            }
        case .showHidden:
            pushControllerImpl?(tghubSyncHiddenController(context: context, sync: sync))
        case .keepTerms:
            sync.keepTerms()
        case .changeTerms:
            pushControllerImpl?(tghubMessageHistoryController(context: context))
        case .bringBack:
            sync.bringBack()
        case .deleteHidden:
            present(tghubSyncQuestion(context: context, title: nil, text: strings.syncDeleteHiddenText, answer: strings.syncDeleteHidden, isDestructive: true, action: {
                sync.deleteHidden()
            }))
        case .tryAgain:
            present(tghubSyncQuestion(context: context, title: strings.syncTryAgain, text: strings.syncTryAgainText, answer: strings.syncTryAgain, isDestructive: false, action: {
                sync.resume()
            }))
        case .connectDevice:
            pushControllerImpl?(tghubSyncPairingController(context: context, sync: sync))
        case .devices:
            pushControllerImpl?(tghubSyncDevicesController(context: context, sync: sync))
        case .diagnostics:
            pushControllerImpl?(tghubSyncDiagnosticsController(context: context, sync: sync))
        case .disconnect:
            // Without its own data Sync cannot tell the server.
            tghubSyncAskLeaving(context: context, sync: sync, text: sync.currentState.cannotOpen ? strings.syncLeaveNowText : strings.syncDisconnectThisText, present: present)
        case .leaveNow:
            present(tghubSyncQuestion(context: context, title: strings.syncLeaveNow, text: strings.syncLeaveNowText, answer: strings.syncDisconnect, isDestructive: true, action: {
                sync.leave(withoutWaiting: true, deletesErased: nil)
            }))
        #if DEBUG
        case .selfTest:
            let _ = (Signal<[String], NoError> { subscriber in
                subscriber.putNext(tghubSyncSelfTest())
                subscriber.putCompletion()
                return EmptyDisposable
            }
            |> runOn(Queue.concurrentDefaultQueue())
            |> deliverOnMainQueue).start(next: { failures in
                present(tghubSyncAlert(context: context, text: failures.isEmpty ? "OK" : failures.joined(separator: "\n")))
            })
        #endif
        default:
            break
        }
    }, toggle: { action, value in
        switch action {
        case .uploadsMedia:
            sync.updateSettings(uploadsMedia: value)
        case .wifiOnly:
            sync.updateSettings(wifiOnly: value)
        case .downloadsMedia:
            sync.updateSettings(downloadsMedia: value)
        default:
            break
        }
    })

    let facts: Signal<TGHubSyncFacts?, NoError> = Signal<TGHubSyncFacts?, NoError>.single(nil)
    |> then(sync.facts()
    |> map(Optional.init))
    let entries = combineLatest(sync.state, facts)
    |> map { state, facts -> (PresentationData) -> [TGHubSyncEntry] in
        return { presentationData in
            let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
            var entries: [TGHubSyncEntry]
            switch state.connection {
            case .loading:
                if state.cannotOpen {
                    entries = [
                        TGHubSyncEntry(1, 1, .text(strings.syncCannotOpen)),
                        TGHubSyncEntry(15, 2, .screen(title: strings.syncDiagnostics, label: ""), .diagnostics),
                        TGHubSyncEntry(16, 0, .button(title: strings.syncDisconnectThis, isDestructive: true, isEnabled: true), .disconnect)
                    ]
                } else {
                    entries = [TGHubSyncEntry(1, 0, .text(strings.syncIntro))]
                }
            case .off:
                entries = tghubSyncOffEntries(state, strings: strings)
            case .joining:
                entries = [
                    TGHubSyncEntry(20, 0, .value(title: strings.syncConnecting, label: "")),
                    TGHubSyncEntry(20, 1, .button(title: strings.syncStopConnecting, isDestructive: true, isEnabled: true), .cancelConnecting),
                    TGHubSyncEntry(20, 2, .text(strings.syncApproveOnOther))
                ]
            case .connected:
                entries = tghubSyncConnectedEntries(state, facts: facts, strings: strings, presentationData: presentationData)
            }
            entries.append(contentsOf: tghubSyncDebugEntries())
            return entries
        }
    }

    let controller = tghubSyncScreen(context: context, title: { $0.sync }, arguments: arguments, entries: entries)
    controller.isRoot = true
    pushControllerImpl = { [weak controller] c in
        controller?.push(c)
    }
    navigationControllerImpl = { [weak controller] in
        return controller?.navigationController as? NavigationController
    }
    // The screen shows what is so now, not what was at the last attempt, which may be hours ago.
    sync.tryNow()
    // Asked anew each time the screen opens or the device has just been connected.
    let usageDisposable = (sync.state
    |> map { state -> Bool in
        return state.connection == .connected && state.stop == nil
    }
    |> distinctUntilChanged).start(next: { isConnected in
        if isConnected {
            sync.requestUsage()
        }
    })
    let problemDisposable = (sync.state
    |> map { state -> TGHubSyncJoinProblem? in
        return state.joinProblem
    }
    |> distinctUntilChanged
    |> deliverOnMainQueue).start(next: { problem in
        guard let problem else {
            return
        }
        present(tghubSyncAlert(context: context, text: tghubSyncStrings(context).syncJoinProblem(problem, proxy: sync.currentState.proxyProblem)))
        sync.forgetJoinProblem()
    })
    controller.left = {
        usageDisposable.dispose()
        problemDisposable.dispose()
    }
    return controller
}

// MARK: - A link

/// Opens the Sync screen, or goes back to it.
private func tghubSyncShowScreen(context: AccountContext, navigationController: NavigationController?) -> NavigationController? {
    guard let navigationController = navigationController ?? (context.sharedContext.mainWindow?.viewController as? NavigationController) else {
        return nil
    }
    if let top = navigationController.viewControllers.last as? TGHubSyncScreen, top.isRoot {
        return navigationController
    }
    navigationController.pushViewController(tghubSyncController(context: context))
    return navigationController
}

/// tghub-sync://…, pressed in a chat or pasted. Nothing is sent before the user has chosen.
public func tghubOpenSyncLink(context: AccountContext, url: String, navigationController: NavigationController?) {
    let strings = tghubSyncStrings(context)
    let present: (ViewController) -> Void = { c in
        context.sharedContext.presentGlobalController(c, nil)
    }
    guard let sync = context.account.tghubSync, let invitation = TGHubSyncInvitation(url) else {
        present(tghubSyncAlert(context: context, text: strings.syncWrongLink))
        return
    }
    switch sync.currentState.connection {
    case .connected:
        if let server = sync.currentState.refusedServer, server.serverKey == invitation.serverKey, invitation.token != nil {
            present(tghubSyncQuestion(context: context, title: strings.syncRenewQuestion, text: invitation.host, answer: strings.syncRenew, isDestructive: false, action: {
                sync.renew(invitation)
            }))
            return
        }
        present(tghubSyncAlert(context: context, text: strings.syncAlreadyConnected))
        return
    case .loading:
        present(tghubSyncAlert(context: context, text: strings.syncAlreadyConnected))
        return
    case .joining:
        let _ = tghubSyncShowScreen(context: context, navigationController: navigationController)
        return
    case .off:
        break
    }
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    var actions: [TextAlertAction] = []
    if invitation.canCreate {
        actions.append(TextAlertAction(type: .genericAction, title: strings.syncFirstDevice, action: {
            let _ = tghubSyncShowScreen(context: context, navigationController: navigationController)
            sync.connect(invitation, code: nil)
        }))
    }
    actions.append(TextAlertAction(type: .genericAction, title: strings.syncFurtherDevice, action: {
        if let navigationController = tghubSyncShowScreen(context: context, navigationController: navigationController) {
            navigationController.pushViewController(tghubSyncCodeController(context: context, sync: sync, invitation: invitation))
        }
    }))
    actions.append(TextAlertAction(type: .defaultAction, title: presentationData.strings.Common_Cancel, action: {}))
    present(textAlertController(context: context, title: strings.syncConnectQuestion, text: invitation.host, actions: actions, actionLayout: .vertical))
}

// MARK: - The code from another device

func tghubSyncCodeController(context: AccountContext, sync: TGHubSyncContext, invitation: TGHubSyncInvitation) -> ViewController {
    let code = ValuePromise<String>("", ignoreRepeated: true)
    let codeValue = Atomic<String>(value: "")
    var closeImpl: (() -> Void)?

    let submit: () -> Void = {
        let value = codeValue.with { $0 }.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty {
            return
        }
        closeImpl?()
        sync.connect(invitation, code: value)
    }
    let arguments = TGHubSyncArguments(context: context, perform: { _ in }, input: { value in
        let _ = codeValue.swap(value)
        code.set(value)
    }, submit: submit)

    let entries = code.get()
    |> map { value -> (PresentationData) -> [TGHubSyncEntry] in
        return { presentationData in
            let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
            return [
                TGHubSyncEntry(0, 0, .header(strings.syncEnterCode)),
                TGHubSyncEntry(0, 1, .input(placeholder: strings.syncCodeTitle, value: value)),
                TGHubSyncEntry(0, 2, .text(strings.syncEnterCodeFooter))
            ]
        }
    }
    let controller = tghubSyncScreen(context: context, title: { $0.syncCodeTitle }, rightButton: { presentationData in
        return ItemListNavigationButton(content: .text(presentationData.strings.Common_Done), style: .bold, enabled: true, action: submit)
    }, arguments: arguments, entries: entries)
    closeImpl = { [weak controller] in
        guard let controller, let navigationController = controller.navigationController as? NavigationController else {
            return
        }
        controller.view.endEditing(true)
        navigationController.filterController(controller, animated: true)
    }
    return controller
}
