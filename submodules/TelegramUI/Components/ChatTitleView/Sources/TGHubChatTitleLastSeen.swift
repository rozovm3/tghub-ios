import Foundation
import UIKit
import TelegramCore
import TelegramPresentationData
import TelegramStringFormatting
import AccountContext

// TGHub: "Save Last Seen" in a chat's title, for a person who hides the time: short, "last seen ≈ 19:50". By what it is
// known is said in the profile, which a tap on the title opens as always.

/// The longest form that `width` holds, and the full one for VoiceOver; nil: Telegram's own status is shown.
func tghubChatTitleLastSeen(context: AccountContext, user: TelegramUser, presence: TelegramUserPresence, strings: PresentationStrings, dateTimeFormat: PresentationDateTimeFormat, font: UIFont, width: CGFloat) -> (short: String, full: String)? {
    guard let record = context.account.tghubTimes.lastSeen(peer: user, presence: presence) else {
        return nil
    }
    let format = TGHubTimesFormat(strings: strings, dateTimeFormat: dateTimeFormat)
    let variants = format.shortLastSeen(record.date)
    let short = variants.first(where: { NSAttributedString(string: $0, attributes: [.font: font]).size().width <= width })
    guard let text = short ?? variants.last else {
        return nil
    }
    return (text, format.fullLastSeen(record.date).first ?? text)
}
