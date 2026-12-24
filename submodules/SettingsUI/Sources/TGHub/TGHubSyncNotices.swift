import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import PresentationDataUtils
import AccountContext
import UndoUI

// TGHub Sync outside its own screen: what is important is told once as a window wherever the user is, and "Delete" on
// something saved asks which devices are meant.

/// Shows what is important as long as the result is not disposed of.
public func tghubSyncShowNotices(context: AccountContext) -> Disposable {
    guard let sync = context.account.tghubSync else {
        return EmptyDisposable
    }
    var shown: [String] = []
    var wasGhostChanged = false
    var isTurningOff = false
    // On the screen and not behind the passcode.
    let isOpen = combineLatest(context.sharedContext.applicationBindings.applicationInForeground, context.sharedContext.appLockContext.isPasscodeLocked)
    |> map { isInForeground, isLocked -> Bool in
        return isInForeground && !isLocked
    }
    |> distinctUntilChanged
    return (combineLatest(sync.state, isOpen)
    |> deliverOnMainQueue).start(next: { state, isOpen in
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
        var texts: [String] = []
        if let stop = state.stop, !state.stopWasShown {
            texts.append(strings.syncStop(stop, device: state.stopDevice))
        }
        for notice in state.notices {
            if notice.isImportant && !notice.wasShown {
                texts.append(tghubSyncNoticeText(notice, strings: strings, presentationData: presentationData))
            }
        }
        // The state comes again before it is known that they were shown. What nobody can see now waits.
        let new = isOpen ? texts.filter { !shown.contains($0) } : []
        if isOpen {
            shown = texts
        }
        if !new.isEmpty {
            context.sharedContext.presentGlobalController(textAlertController(context: context, title: strings.sync, text: new.joined(separator: "\n\n"), actions: [
                TextAlertAction(type: .defaultAction, title: presentationData.strings.Common_OK, action: {})
            ]), nil)
            sync.importantWasShown()
        }
        if !state.ghostChanged {
            wasGhostChanged = false
        } else if isOpen && !wasGhostChanged {
            wasGhostChanged = true
            context.sharedContext.presentGlobalController(UndoOverlayController(presentationData: presentationData, content: .info(title: nil, text: strings.ghostModeChangedElsewhere, timeout: nil, customUndoText: nil), elevatedLayout: true, animateInAsReplacement: false, action: { _ in return false }), nil)
            sync.ghostChangeWasShown()
        }
        // Turned off from another device: it takes effect here only now, together with the notice.
        if state.ghostOffWaits && isOpen && !isTurningOff, let ghostMode = context.account.tghubGhostMode {
            isTurningOff = true
            let _ = (ghostMode.applyTurnedOffElsewhere()
            |> deliverOnMainQueue).start(next: { options in
                isTurningOff = false
                sync.ghostOffWasApplied()
                if options.isEmpty {
                    return
                }
                context.sharedContext.presentGlobalController(UndoOverlayController(presentationData: presentationData, content: .info(title: nil, text: strings.ghostModeOffElsewhere, timeout: 10.0, customUndoText: strings.ghostModeKeepOnHere), elevatedLayout: true, animateInAsReplacement: false, action: { action in
                    if case .undo = action {
                        let _ = ghostMode.keepOnHere(options).start()
                    }
                    return false
                }), nil)
            })
        }
    })
}

/// Asks before something saved is deleted: with Sync on, whether on all devices or here only. `text` and `answer` are
/// the question without Sync; with `text` nil nothing is asked then.
public func tghubAskErasing(context: AccountContext, text: String?, answer: String, present: @escaping (ViewController) -> Void, action: @escaping (TGHubSyncErasing) -> Void) {
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
    guard let sync = context.account.tghubSync, sync.currentState.connection == .connected else {
        guard let text else {
            action(.thisDevice)
            return
        }
        present(tghubSyncQuestion(context: context, title: nil, text: text, answer: answer, isDestructive: true, action: {
            action(.thisDevice)
        }))
        return
    }
    present(textAlertController(context: context, title: nil, text: text ?? strings.syncEraseQuestion, actions: [
        TextAlertAction(type: .destructiveAction, title: strings.syncEraseEverywhere, action: {
            action(.everywhere)
        }),
        TextAlertAction(type: .destructiveAction, title: strings.syncEraseHere, action: {
            action(.thisDevice)
        }),
        TextAlertAction(type: .defaultAction, title: presentationData.strings.Common_Cancel, action: {})
    ], actionLayout: .vertical))
}
