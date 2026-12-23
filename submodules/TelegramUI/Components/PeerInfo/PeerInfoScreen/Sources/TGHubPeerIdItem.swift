import Foundation
import UIKit
import Display
import TelegramCore
import TelegramPresentationData
import UndoUI
import TGHubInterface

/// TGHub: the profile's row of "Show ID and DC" (docs/spec/interface.md in the TGHub repository); a tap copies the ID.
/// nil while the setting hides it.
func tghubPeerIdItem(peer: EnginePeer, presentationData: PresentationData, interaction: PeerInfoInteraction) -> PeerInfoScreenItem? {
    let format = TGHubInterface.current.peerIdFormat
    guard format != .hidden else {
        return nil
    }
    let row = tghubProfileIdRow(peer, botApi: format == .botApi)
    return PeerInfoScreenLabeledValueItem(id: "tghubPeerId", label: row.label, text: row.text, textColor: .primary, action: { [weak interaction] _, _ in
        UIPasteboard.general.string = row.text
        interaction?.getController()?.present(UndoOverlayController(presentationData: presentationData, content: .copy(text: presentationData.strings.Conversation_TextCopied), elevatedLayout: false, animateInAsReplacement: false, action: { _ in return false }), in: .current)
    }, requestLayout: { [weak interaction] animated in
        interaction?.requestLayout(animated)
    })
}
