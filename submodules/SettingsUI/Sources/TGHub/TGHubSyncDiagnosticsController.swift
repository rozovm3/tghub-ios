import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import TelegramStringFormatting
import AccountContext
import UndoUI

// TGHub: Settings ▸ TGHub ▸ Sync ▸ Diagnostics: what this device knows of its own Sync. Looking at it asks the server for
// nothing, and the copy goes nowhere but the clipboard. Behaviour and texts: docs/spec/sync-clients.md in the TGHub
// repository.

private func tghubAppVersion() -> String {
    return (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? ""
}

private func tghubSyncDiagnosticsEntries(_ facts: TGHubSyncFacts, strings: TGHubStrings, presentationData: PresentationData) -> [TGHubSyncEntry] {
    var entries: [TGHubSyncEntry] = []
    if let media = facts.media, let texts = facts.texts {
        entries.append(TGHubSyncEntry(0, 0, .value(title: strings.syncServerMedia, label: tghubSyncSize(media, presentationData))))
        entries.append(TGHubSyncEntry(0, 1, .value(title: strings.syncServerTexts, label: tghubSyncSize(texts, presentationData))))
    }
    entries.append(TGHubSyncEntry(1, 0, .fact(title: strings.syncWaitUpload, details: strings.syncRecordsAndFiles(facts.records, facts.uploads))))
    entries.append(TGHubSyncEntry(1, 1, .fact(title: strings.syncWaitDownload, details: strings.syncFiles(facts.downloads))))

    var error = strings.syncNoError
    if let failure = facts.failure {
        let format = TGHubTimesFormat(strings: presentationData.strings, dateTimeFormat: presentationData.dateTimeFormat)
        error = "\(strings.syncFault(failure.fault.kind)), \(format.syncMoment(failure.date))"
    }
    entries.append(TGHubSyncEntry(2, 0, .fact(title: strings.syncLastError, details: error)))

    entries.append(TGHubSyncEntry(3, 0, .value(title: strings.syncCoreVersion, label: tghubSyncCoreVersion)))
    entries.append(TGHubSyncEntry(3, 1, .value(title: strings.syncAppVersion, label: tghubAppVersion())))

    entries.append(TGHubSyncEntry(4, 0, .button(title: strings.syncCopyDiagnostics, isDestructive: false, isEnabled: true), .copyDiagnostics))
    entries.append(TGHubSyncEntry(4, 1, .text(strings.syncCopyDiagnosticsFooter)))
    return entries
}

func tghubSyncDiagnosticsController(context: AccountContext, sync: TGHubSyncContext) -> ViewController {
    var presentImpl: ((ViewController) -> Void)?
    let copyDisposable = MetaDisposable()

    let arguments = TGHubSyncArguments(context: context, perform: { action in
        guard case .copyDiagnostics = action else {
            return
        }
        // As it is now, not when the screen last changed.
        copyDisposable.set((sync.facts()
        |> take(1)
        |> deliverOnMainQueue).start(next: { facts in
            let presentationData = context.sharedContext.currentPresentationData.with { $0 }
            let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
            UIPasteboard.general.string = tghubSyncDiagnosticsText(facts, app: tghubAppVersion(), core: tghubSyncCoreVersion, system: "iOS \(UIDevice.current.systemVersion)", strings: strings, size: { bytes in
                return tghubSyncSize(bytes, presentationData)
            })
            presentImpl?(UndoOverlayController(presentationData: presentationData, content: .copy(text: presentationData.strings.Conversation_TextCopied), elevatedLayout: false, action: { _ in return false }))
        }))
    })

    let entries = sync.facts()
    |> map { facts -> (PresentationData) -> [TGHubSyncEntry] in
        return { presentationData in
            return tghubSyncDiagnosticsEntries(facts, strings: TGHubStrings(languageCode: presentationData.strings.baseLanguageCode), presentationData: presentationData)
        }
    }
    let controller = tghubSyncScreen(context: context, title: { $0.syncDiagnostics }, arguments: arguments, entries: entries)
    presentImpl = { [weak controller] c in
        controller?.present(c, in: .current)
    }
    controller.left = {
        copyDisposable.dispose()
    }
    return controller
}
