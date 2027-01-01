import Foundation
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import AccountContext

/// TGHub: "Delete for everyone, keep for me". What could not be kept is not deleted, and a notice says so, over whatever
/// screen is open by then.
public func tghubDeleteKeepingCopies(context: AccountContext, messageIds: [EngineMessage.Id]) {
    let _ = (context.engine.messages.tghubDeleteMessagesKeepingCopies(messageIds: messageIds)
    |> deliverOnMainQueue).startStandalone(next: { leftCount in
        if leftCount == 0 {
            return
        }
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        let text = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode).notKept(leftCount)
        context.sharedContext.presentGlobalController(UndoOverlayController(presentationData: presentationData, content: .info(title: nil, text: text, timeout: nil, customUndoText: nil), elevatedLayout: true, animateInAsReplacement: false, action: { _ in return false }), nil)
    })
}
