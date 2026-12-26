import Foundation
import Postbox
import SwiftSignalKit

// TGHub: which photos and files are downloaded as soon as their message comes (docs/spec/media-download.md in the TGHub
// repository). Here it is decided; the application downloads them, with Telegram's own downloads and after everything
// else (TelegramUI/Sources/TGHubAheadDownloads.swift). Nothing is sent, nothing is marked as read, viewed or listened to.

/// Older messages than this, in seconds, are not downloaded at once.
private let tghubAheadMaxAge: Int32 = 24 * 60 * 60

/// A photo or file to download at once.
public struct TGHubAheadMedia {
    public let message: EngineMessage
    public let kind: TGHubMediaKinds
    public let reference: AnyMediaReference
    public let resource: EngineMediaResource
}

extension TGHubMessageHistoryContext {
    /// New media to download at once. Until somebody asks for it nothing is looked for.
    public func arrivedMedia() -> Signal<[TGHubAheadMedia], NoError> {
        let _ = self.collectsArrivedMedia.swap(true)
        return self.arrivedMediaPipe.signal()
    }

    /// Whether the network and Telegram's own settings allow downloading at once now. The application says so.
    public func setAllowsMediaAhead(_ value: Bool) {
        let _ = self.allowsMediaAhead.swap(value)
    }

    /// The medium of this message that is to be downloaded at once by the settings as they are now; nil if there is none.
    public func mediaAhead(in message: EngineMessage) -> TGHubAheadMedia? {
        return self.mediaAhead(in: message._asMessage(), settings: self.current, exceptions: self.chatExceptions.current)
    }

    private func mediaAhead(in message: Message, settings: TGHubMessageHistorySettings, exceptions: TGHubChatExceptions) -> TGHubAheadMedia? {
        guard let (media, kind) = self.wantedAhead(message, settings: settings, exceptions: exceptions), let resource = tghubMainResource(media) else {
            return nil
        }
        return TGHubAheadMedia(message: EngineMessage(message), kind: kind, reference: .message(message: MessageReference(message), media: media), resource: EngineMediaResource(resource))
    }

    /// Whether one download may be begun for a message that is being deleted or edited: what would have been downloaded at
    /// once had there been time.
    func beginsForDeleted(_ message: Message) -> Bool {
        return self.allowsMediaAhead.with { $0 } && self.wantedAhead(message, settings: self.current, exceptions: self.chatExceptions.current) != nil
    }

    private func wantedAhead(_ message: Message, settings: TGHubMessageHistorySettings, exceptions: TGHubChatExceptions) -> (media: Media, kind: TGHubMediaKinds)? {
        guard message.flags.contains(.Incoming), message.timestamp > self.serverTime - tghubAheadMaxAge else {
            return nil
        }
        guard let peer = message.peers[message.id.peerId], let kinds = self.chatKinds(peer: peer) else {
            return nil
        }
        let settings = settings.forChat(exceptions.exception(message.id.peerId).save)
        // Where neither deleted nor edited messages are saved there is nothing to download for.
        guard self.isSaved(message: message, isBot: kinds.isBot, settings: settings), (settings.saveDeleted && settings.deletedIn.contains(kinds.kind.rawValue)) || (settings.saveEdits && settings.editsIn.contains(kinds.kind.rawValue)) else {
            return nil
        }
        let choice = settings.media(kinds.mediaKind)
        for media in message.media {
            guard settings.savesMedia(media, in: kinds.mediaKind), let kind = TGHubMediaKinds(media), choice.downloadsAhead(kind) else {
                continue
            }
            if TGHubMediaKinds.limited.contains(kind) {
                guard let size = (media as? TelegramMediaFile)?.size, size <= Int64(choice.limit) * 1024 * 1024 else {
                    continue
                }
            }
            return (media, kind)
        }
        return nil
    }

    func observeArrivedMessages() {
        let limit = tghubAheadMaxAge
        let pushedMessages = self.pushedMessages
        self.postbox.tghubSetArrivedMessagesObserver(isWanted: { [weak self] message, id, location in
            // Whatever is stored need not be remembered any longer (TGHubPushedMessages.swift).
            pushedMessages.noteStored(id)
            guard message.flags.contains(.Incoming), !message.media.isEmpty else {
                return false
            }
            switch id.namespace {
            case Namespaces.Message.Cloud:
                // As the updates bring them; what fills the history is not new.
                guard location == .InOrder || location == .UpperHistoryBlock else {
                    return false
                }
            case Namespaces.Message.SecretIncoming:
                break
            default:
                return false
            }
            guard let self, self.collectsArrivedMedia.with({ $0 }) else {
                return false
            }
            return message.timestamp > self.serverTime - limit
        }, { [weak self] transaction, ids in
            guard let self else {
                return
            }
            // Read here: right after the start the last seen ones may still be the defaults.
            let settings = transaction.getPreferencesEntry(key: TGHubMessageHistoryKeys.account)?.get(TGHubMessageHistorySettings.self) ?? .default
            let exceptions = tghubChatExceptions(transaction.getPreferencesEntry(key: TGHubChatExceptionsKeys.account))
            let media = ids.compactMap { id -> TGHubAheadMedia? in
                return transaction.getMessage(id).flatMap { self.mediaAhead(in: $0, settings: settings, exceptions: exceptions) }
            }
            if !media.isEmpty {
                self.arrivedMediaPipe.putNext(media)
            }
        })
    }
}
