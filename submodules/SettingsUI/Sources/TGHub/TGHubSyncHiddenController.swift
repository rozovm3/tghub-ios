import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import TelegramStringFormatting
import LocalizedPeerData
import ItemListUI
import PresentationDataUtils
import AccountContext

// TGHub: Settings ▸ TGHub ▸ Sync ▸ "Show What Is Hidden". What is hidden after a device was disconnected, until the user
// decides. Seen one by one, what is real (the user's own old records can be among it) can be told from what is made up.

private let tghubSyncHiddenTextLength = 300

func tghubSyncHiddenController(context: AccountContext, sync: TGHubSyncContext) -> ViewController {
    let present: (ViewController) -> Void = { c in
        context.sharedContext.presentGlobalController(c, nil)
    }
    let arguments = TGHubSyncArguments(context: context, perform: { action in
        guard case let .hidden(id) = action else {
            return
        }
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        let strings = tghubSyncStrings(context)
        let actions: [TextAlertAction] = [
            TextAlertAction(type: .genericAction, title: strings.syncBringBack, action: {
                sync.bringBack([id])
            }),
            TextAlertAction(type: .destructiveAction, title: strings.syncDeleteHidden, action: {
                present(tghubSyncQuestion(context: context, title: nil, text: strings.syncDeleteHiddenText, answer: strings.syncDeleteHidden, isDestructive: true, action: {
                    sync.deleteHidden([id])
                }))
            }),
            TextAlertAction(type: .defaultAction, title: presentationData.strings.Common_Cancel, action: {})
        ]
        present(textAlertController(context: context, title: nil, text: strings.syncHiddenTitle, actions: actions, actionLayout: .vertical))
    })

    let entries = sync.state
    |> map { state -> Int in
        return state.hiddenCount
    }
    |> distinctUntilChanged
    |> mapToSignal { _ -> Signal<[TGHubSyncHiddenItem], NoError> in
        return sync.hiddenItems()
    }
    |> map { items -> (PresentationData) -> [TGHubSyncEntry] in
        return { presentationData in
            let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
            if items.isEmpty {
                return [TGHubSyncEntry(0, 0, .text(strings.syncHiddenNone))]
            }
            var entries: [TGHubSyncEntry] = [TGHubSyncEntry(0, 1, .text(strings.syncHiddenFooter))]
            for (index, item) in items.enumerated() {
                let title = item.peer?.compactDisplayTitle ?? ""
                var details = [stringForMediumDate(timestamp: item.date, strings: presentationData.strings, dateTimeFormat: presentationData.dateTimeFormat)]
                if !item.text.isEmpty {
                    details.append(item.text.count > tghubSyncHiddenTextLength ? "\(item.text.prefix(tghubSyncHiddenTextLength))…" : item.text)
                }
                if item.hasMedia {
                    details.append(strings.syncHiddenMedia)
                }
                if !item.devices.isEmpty {
                    details.append(strings.syncHiddenBy(item.devices))
                }
                // The last section: there may be more than a thousand rows.
                entries.append(TGHubSyncEntry(1, Int32(index), .device(title: title.isEmpty ? strings.syncHiddenChat : title, details: details.joined(separator: "\n"), isEnabled: true), .hidden(item.id)))
            }
            return entries
        }
    }
    return tghubSyncScreen(context: context, title: { $0.syncHiddenTitle }, arguments: arguments, entries: entries)
}
