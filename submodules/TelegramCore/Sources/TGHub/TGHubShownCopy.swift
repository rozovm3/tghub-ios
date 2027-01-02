import Foundation
import Postbox

// TGHub: how a kept copy of a deleted message is shown when the file of its photo or video is not here. Stored it has the
// "expired" placeholder, for which upstream draws a service line in place of the whole message. Shown it is an ordinary
// message: a line about the medium and its own text, with its time and mark (docs/spec/message-history.md in the TGHub
// repository).

/// Why a medium of a kept copy is not shown.
public enum TGHubAbsentMedia {
    /// It was cleared from what is saved.
    case removed
    /// It was not here when the copy was made, or another device has it, or it was cleared later.
    case notHere
}

/// On a message made for showing only (`tghubShownCopy`), never stored: the copy as it is stored.
private final class TGHubShownCopyMessageAttribute: MessageAttribute {
    let stored: Message?

    init(stored: Message) {
        self.stored = stored
    }

    init(decoder: PostboxDecoder) {
        self.stored = nil
    }

    func encode(_ encoder: PostboxEncoder) {
    }
}

public extension Message {
    /// nil when this is no kept copy or nothing of it is absent.
    var tghubAbsentMedia: TGHubAbsentMedia? {
        guard self.id.namespace == Namespaces.Message.TGHubDeleted, self.media.contains(where: { $0 is TelegramMediaExpiredContent }) else {
            return nil
        }
        return self.tghubDeleted?.mediaInfo == nil ? .removed : .notHere
    }

    /// The message with `note` before its text in place of the media that is absent. It is a message of its own then, not a
    /// part of an album: it has no place among photos.
    func tghubShown(note: String) -> Message {
        let noteLength = (note as NSString).length
        var entities = [MessageTextEntity(range: 0 ..< noteLength, type: .Italic)]
        var text = note
        if !self.text.isEmpty {
            text += "\n" + self.text
            for entity in self.textEntitiesAttribute?.entities ?? [] {
                entities.append(MessageTextEntity(range: entity.range.lowerBound + noteLength + 1 ..< entity.range.upperBound + noteLength + 1, type: entity.type))
            }
        }
        var attributes = self.attributes.filter { !($0 is TextEntitiesMessageAttribute) }
        attributes.append(TextEntitiesMessageAttribute(entities: entities))
        return self.tghubShown(text: text, attributes: attributes)
    }

    private func tghubShown(text: String, attributes: [MessageAttribute]) -> Message {
        let attributes = attributes + [TGHubShownCopyMessageAttribute(stored: self)]
        return Message(stableId: self.stableId, stableVersion: self.stableVersion, id: self.id, globallyUniqueId: self.globallyUniqueId, groupingKey: nil, groupInfo: nil, threadId: self.threadId, timestamp: self.timestamp, flags: self.flags, tags: self.tags, globalTags: self.globalTags, localTags: self.localTags, customTags: self.customTags, forwardInfo: self.forwardInfo, author: self.author, text: text, attributes: attributes, media: self.media.filter { !($0 is TelegramMediaExpiredContent) }, peers: self.peers, associatedMessages: self.associatedMessages, associatedMessageIds: self.associatedMessageIds, associatedMedia: self.associatedMedia, associatedThreadInfo: self.associatedThreadInfo, associatedStories: self.associatedStories)
    }

    /// A kept copy as the chat shows it; any other message is returned as it is.
    func tghubShownCopy(languageCode: String) -> Message {
        guard let absent = self.tghubAbsentMedia else {
            return self.id.namespace == Namespaces.Message.TGHubDeleted ? self.tghubShownRich(languageCode: languageCode) : self
        }
        return self.tghubShown(note: TGHubStrings(languageCode: languageCode).absentMedia(absent))
    }

    /// A kept copy or version of a rich message, which says what is missing of it; any other is returned as it is.
    func tghubShownRich(languageCode: String) -> Message {
        guard let richText = self.richText, let shown = tghubShownPage(richText, languageCode: languageCode) else {
            return self
        }
        return self.tghubShown(text: self.text, attributes: self.attributes.map { attribute -> MessageAttribute in
            return attribute is RichTextMessageAttribute ? shown : attribute
        })
    }

    /// The message as it is stored, if this one was made for showing (`tghubShownCopy`).
    var tghubStoredCopy: Message {
        for attribute in self.attributes {
            if let attribute = attribute as? TGHubShownCopyMessageAttribute {
                return attribute.stored ?? self
            }
        }
        return self
    }
}
