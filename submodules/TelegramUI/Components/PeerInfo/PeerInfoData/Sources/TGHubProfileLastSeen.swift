import Foundation
import UIKit
import TelegramCore
import TelegramPresentationData
import TelegramStringFormatting
import AccountContext
import PeerInfoPaneNode

// TGHub: "Save Last Seen" in a profile: the last moment the person who hides the time was certainly there, in place of
// Telegram's status, which a tap on it says together with how it is known.

/// What a profile keeps free beside its status: its sides, the level and what may follow.
private let statusSideWidth: CGFloat = 150.0
private let statusFont = UIFont.systemFont(ofSize: 17.0)

/// `status`: Telegram's; nil if there is none.
func tghubStatusWithLastSeen(_ status: PeerInfoStatusData?, context: AccountContext, user: TelegramUser?, presence: TelegramUserPresence?, strings: PresentationStrings, dateTimeFormat: PresentationDateTimeFormat, width: CGFloat) -> PeerInfoStatusData? {
    guard let user, user.id != context.account.peerId, !(status?.isActivity ?? false) else {
        return status
    }
    let texts = TGHubStrings(languageCode: strings.baseLanguageCode)
    let isHiddenByMe = context.account.tghubTimes.isHiddenByMe(presence)
    var lines: [String] = []
    if let status {
        lines.append(texts.telegramSays(status.text))
    }
    guard let record = context.account.tghubTimes.lastSeen(peer: user, presence: presence) else {
        guard isHiddenByMe, var result = status else {
            return status
        }
        result.tghubNotice = TGHubStatusNotice(title: texts.youHideYours, text: lines.joined(separator: "\n"), offersPremium: false)
        return result
    }
    if isHiddenByMe {
        lines.append(texts.youHideYours)
    }
    let variants = TGHubTimesFormat(strings: strings, dateTimeFormat: dateTimeFormat).fullLastSeen(record.date)
    let text = variants.first(where: { NSAttributedString(string: $0, attributes: [.font: statusFont]).size().width <= width - statusSideWidth }) ?? variants.last ?? ""
    var result = PeerInfoStatusData(text: text, isActivity: false, key: nil)
    let reason = texts.seenBy(record.reason)
    result.tghubNotice = lines.isEmpty ? TGHubStatusNotice(title: nil, text: reason, offersPremium: false) : TGHubStatusNotice(title: reason, text: lines.joined(separator: "\n"), offersPremium: status?.isHiddenStatus ?? false)
    return result
}
