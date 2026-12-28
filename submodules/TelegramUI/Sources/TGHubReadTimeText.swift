import Foundation
import TelegramCore
import TelegramPresentationData
import TelegramStringFormatting
import AccountContext

/// TGHub: "Save Read Time" in the menu of a message of mine, for when Telegram has no answer or is not asked: when it was
/// read, as far as this device saw it.
func tghubReadTimeText(context: AccountContext, message: EngineRawMessage, strings: PresentationStrings, dateTimeFormat: PresentationDateTimeFormat) -> String? {
    guard !message.flags.contains(.Incoming), !message.media.contains(where: { $0 is TelegramMediaAction }), let record = context.account.tghubTimes.readTime(messageId: message.id) else {
        return nil
    }
    // Telegram says nothing of a voice or video message that is not played yet: "read" would be taken for "listened".
    if message.media.contains(where: { media in (media as? TelegramMediaFile).map { $0.isVoice || $0.isInstantVideo } ?? false }), !message.attributes.contains(where: { ($0 as? ConsumableContentMessageAttribute)?.consumed ?? false }) {
        return nil
    }
    return TGHubTimesFormat(strings: strings, dateTimeFormat: dateTimeFormat).read(record, sentAt: message.timestamp)
}
