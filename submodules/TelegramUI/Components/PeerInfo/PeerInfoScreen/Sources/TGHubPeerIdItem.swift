import Foundation
import UIKit
import Display
import TelegramCore
import TelegramPresentationData
import AccountContext
import UndoUI
import TGHubInterface

/// TGHub: the profile's row of "Show ID and DC" (docs/spec/interface.md in the TGHub repository); a tap copies the ID,
/// its calendar, of people only, says when the account was created. nil while the setting hides it.
func tghubPeerIdItem(peer: EnginePeer, settings: PeerStatusSettings? = nil, context: AccountContext, presentationData: PresentationData, interaction: PeerInfoInteraction) -> PeerInfoScreenItem? {
    let format = TGHubInterface.current.peerIdFormat
    guard format != .hidden else {
        return nil
    }
    let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
    let row = tghubProfileIdRow(peer, botApi: format == .botApi, strings: strings)
    let hint = context.account.tghubRegistration.hint(peer: peer, settings: settings, strings: strings, countries: context.currentCountriesConfiguration.with { $0.countries })
    return PeerInfoScreenLabeledValueItem(id: "tghubPeerId", label: row.label, text: row.text, textColor: .primary, icon: hint == nil ? nil : .tghubCalendar(strings.accountCreatedTitle), action: { [weak interaction] _, _ in
        UIPasteboard.general.string = row.text
        interaction?.getController()?.present(UndoOverlayController(presentationData: presentationData, content: .copy(text: presentationData.strings.Conversation_TextCopied), elevatedLayout: false, animateInAsReplacement: false, action: { _ in return false }), in: .current)
    }, iconAction: { [weak interaction] in
        if let hint {
            interaction?.getController()?.present(UndoOverlayController(presentationData: presentationData, content: tghubRegistrationToast(created: hint.created, country: hint.country), elevatedLayout: false, animateInAsReplacement: false, action: { _ in return false }), in: .current)
        }
    }, requestLayout: { [weak interaction] animated in
        interaction?.requestLayout(animated)
    })
}
