import Foundation
import UIKit
import Display
import TelegramCore
import TelegramPresentationData
import AccountContext
import AppBundle
import ProfileModel
import TGHubInterface

/// TGHub: the calendar of the row of "Show ID and DC".
let tghubCalendarImage: UIImage? = generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Calendar"), color: .white)

/// TGHub: the profile's row of "Show ID and DC" (docs/spec/interface.md in the TGHub repository); nil while the setting
/// hides it.
func tghubProfilePeerId(peer: EnginePeer, settings: PeerStatusSettings?, context: AccountContext, presentationData: PresentationData) -> TGHubProfilePeerId? {
    let format = TGHubInterface.current.peerIdFormat
    guard format != .hidden else {
        return nil
    }
    let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
    let row = tghubProfileIdRow(peer, botApi: format == .botApi, strings: strings)
    let hint = context.account.tghubRegistration.hint(peer: peer, settings: settings, strings: strings, countries: context.currentCountriesConfiguration.with { $0.countries })
    return TGHubProfilePeerId(label: row.label, text: row.text, registration: hint.map { TGHubProfileRegistration(created: $0.created, country: $0.country) })
}
