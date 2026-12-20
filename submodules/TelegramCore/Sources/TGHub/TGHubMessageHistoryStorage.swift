import Foundation
import Postbox
import SwiftSignalKit

// TGHub: what the deleted message history keeps, as storage (TGHubMessageHistory.swift): how much each chat holds by
// kind, clearing it by chat and kind, the retention by chat type, and the list of a chat's kept copies. Only the
// copies' own files (the local resources made when they were kept) are removed; a medium that was not downloaded still
// points at Telegram's resource, which other messages may share, and is left alone.

/// The kinds the storage screen counts and clears.
public enum TGHubSavedKind: String, CaseIterable {
    case photos
    case videos
    case files
    case voice
    case music
    case gifs
    case text
}

public struct TGHubSavedChatUsage: Equatable {
    public let peer: EnginePeer
    public let chatKind: TGHubChatKind
    public let messageCount: Int
    /// Bytes on this device by kind; `.text` counts the kept text.
    public let bytes: [TGHubSavedKind: Int64]

    public var totalBytes: Int64 {
        return self.bytes.values.reduce(0, +)
    }
}

private func tghubSavedKind(_ media: Media) -> TGHubSavedKind? {
    if media is TelegramMediaImage {
        return .photos
    } else if let file = media as? TelegramMediaFile {
        if file.isSticker || file.isAnimatedSticker || file.isVideoSticker || file.isCustomEmoji {
            return nil
        } else if file.isInstantVideo || file.isVoice {
            return .voice
        } else if file.isMusic {
            return .music
        } else if file.isAnimated {
            return .gifs
        } else if file.isVideo {
            return .videos
        } else {
            return .files
        }
    }
    return nil
}

/// The local resources a kept copy made for this medium.
private func tghubLocalResources(_ media: Media) -> [LocalFileMediaResource] {
    var result: [LocalFileMediaResource] = []
    if let image = media as? TelegramMediaImage {
        for representation in image.representations {
            if let resource = representation.resource as? LocalFileMediaResource {
                result.append(resource)
            }
        }
    } else if let file = media as? TelegramMediaFile {
        if let resource = file.resource as? LocalFileMediaResource {
            result.append(resource)
        }
        for representation in file.previewRepresentations {
            if let resource = representation.resource as? LocalFileMediaResource {
                result.append(resource)
            }
        }
    }
    return result
}

private func tghubExpiredPlaceholder(_ media: Media) -> Media {
    if let file = media as? TelegramMediaFile {
        if file.isInstantVideo {
            return TelegramMediaExpiredContent(data: .videoMessage)
        } else if file.isVoice {
            return TelegramMediaExpiredContent(data: .voiceMessage)
        }
        return TelegramMediaExpiredContent(data: .file)
    }
    return TelegramMediaExpiredContent(data: .image)
}

private func tghubStoreMessage(_ message: Message, media: [Media]) -> StoreMessage {
    return StoreMessage(
        id: message.id,
        customStableId: nil,
        globallyUniqueId: nil,
        groupingKey: message.groupingKey,
        threadId: message.threadId,
        timestamp: message.timestamp,
        flags: StoreMessageFlags(message.flags),
        tags: message.tags,
        globalTags: message.globalTags,
        localTags: message.localTags,
        forwardInfo: message.forwardInfo.flatMap { StoreMessageForwardInfo($0) },
        authorId: message.author?.id,
        text: message.text,
        attributes: message.attributes,
        media: media
    )
}

extension TGHubMessageHistoryContext {
    private func keptPeerIds(_ transaction: Transaction) -> [PeerId] {
        let values = transaction.getPreferencesEntry(key: TGHubMessageHistoryKeys.peers)?.get([Int64].self) ?? []
        return values.map { PeerId($0) }
    }

    private func setKeptPeerIds(_ peerIds: [PeerId], transaction: Transaction) {
        transaction.updatePreferencesEntry(key: TGHubMessageHistoryKeys.peers, { _ in
            return PreferencesEntry(peerIds.map { $0.toInt64() }.sorted())
        })
    }

    private func keptCopies(peerId: PeerId, transaction: Transaction) -> [Message] {
        var result: [Message] = []
        transaction.withAllMessages(peerId: peerId, namespace: Namespaces.Message.TGHubDeleted, { message in
            result.append(message)
            return true
        })
        return result
    }

    /// Deletes kept copies and their own files; drops chats that keep nothing any more from the index.
    func removeKeptCopies(_ messages: [Message], transaction: Transaction) {
        if messages.isEmpty {
            return
        }
        var resourceIds: [MediaResourceId] = []
        for message in messages {
            for media in message.media {
                resourceIds.append(contentsOf: tghubLocalResources(media).map(\.id))
            }
        }
        transaction.deleteMessages(messages.map(\.id), forEachMedia: nil)
        if !resourceIds.isEmpty {
            let _ = self.postbox.mediaBox.removeCachedResources(Array(Set(resourceIds)), force: true).start()
        }
        let touched = Set(messages.map(\.id.peerId))
        let remaining = self.keptPeerIds(transaction).filter { peerId in
            if !touched.contains(peerId) {
                return true
            }
            var hasAny = false
            transaction.withAllMessages(peerId: peerId, namespace: Namespaces.Message.TGHubDeleted, { _ in
                hasAny = true
                return false
            })
            return hasAny
        }
        self.setKeptPeerIds(remaining, transaction: transaction)
    }

    // MARK: - Retention

    /// Removes the copies kept longer than their chat type's retention, counted from the deletion.
    func applyRetention(transaction: Transaction) {
        let settings = transaction.getPreferencesEntry(key: TGHubMessageHistoryKeys.account)?.get(TGHubMessageHistorySettings.self) ?? .default
        if settings.retention.isEmpty {
            return
        }
        let now = Int32(Date().timeIntervalSince1970)
        var expired: [Message] = []
        for peerId in self.keptPeerIds(transaction) {
            guard let peer = transaction.getPeer(peerId), let kinds = self.chatKinds(peer: peer) else {
                continue
            }
            let days = settings.retention(kinds.kind).rawValue
            if days <= 0 {
                continue
            }
            let limit = now - days * 24 * 60 * 60
            for message in self.keptCopies(peerId: peerId, transaction: transaction) {
                let deletedAt = message.tghubDeleted?.deletedAt ?? message.timestamp
                if deletedAt < limit {
                    expired.append(message)
                }
            }
        }
        self.removeKeptCopies(expired, transaction: transaction)
    }

    /// Runs the retention now and once a day while the account is open.
    func startRetention() -> Disposable {
        let postbox = self.postbox
        let run: () -> Void = { [weak self] in
            let _ = postbox.transaction { transaction -> Void in
                self?.applyRetention(transaction: transaction)
            }.start()
        }
        let timer = SwiftSignalKit.Timer(timeout: 24.0 * 60.0 * 60.0, repeat: true, completion: {
            run()
        }, queue: Queue.concurrentDefaultQueue())
        timer.start()
        let first = (Signal<Void, NoError>.single(Void()) |> delay(15.0, queue: Queue.concurrentDefaultQueue())).start(next: { _ in
            run()
        })
        return ActionDisposable {
            timer.invalidate()
            first.dispose()
        }
    }

    // MARK: - Storage

    /// What each chat keeps, largest first.
    public func usage() -> Signal<[TGHubSavedChatUsage], NoError> {
        let mediaBox = self.postbox.mediaBox
        return self.postbox.transaction { transaction -> [(Peer, TGHubChatKind, [Message])] in
            var result: [(Peer, TGHubChatKind, [Message])] = []
            for peerId in self.keptPeerIds(transaction) {
                guard let peer = transaction.getPeer(peerId), let kinds = self.chatKinds(peer: peer) else {
                    continue
                }
                let copies = self.keptCopies(peerId: peerId, transaction: transaction)
                if !copies.isEmpty {
                    result.append((peer, kinds.kind, copies))
                }
            }
            return result
        }
        |> deliverOn(Queue.concurrentDefaultQueue())
        |> map { chats -> [TGHubSavedChatUsage] in
            var result: [TGHubSavedChatUsage] = []
            for (peer, chatKind, copies) in chats {
                var bytes: [TGHubSavedKind: Int64] = [:]
                for message in copies {
                    bytes[.text, default: 0] += Int64(message.text.utf8.count)
                    for media in message.media {
                        guard let kind = tghubSavedKind(media) else {
                            continue
                        }
                        for resource in tghubLocalResources(media) {
                            if let path = mediaBox.completedResourcePath(resource), let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber {
                                bytes[kind, default: 0] += size.int64Value
                            }
                        }
                    }
                }
                result.append(TGHubSavedChatUsage(peer: EnginePeer(peer), chatKind: chatKind, messageCount: copies.count, bytes: bytes))
            }
            return result.sorted(by: { $0.totalBytes > $1.totalBytes })
        }
    }

    /// Clears the chosen kinds in these chats (all chats when nil). Text removes the kept copies themselves; a medium
    /// cleared from a copy that stays leaves an "expired" placeholder in its place.
    public func clear(peerIds: [EnginePeer.Id]?, kinds: Set<TGHubSavedKind>) -> Signal<Never, NoError> {
        return self.postbox.transaction { transaction -> Void in
            let peers = peerIds ?? self.keptPeerIds(transaction)
            var removed: [Message] = []
            var resourceIds: [MediaResourceId] = []
            for peerId in peers {
                for message in self.keptCopies(peerId: peerId, transaction: transaction) {
                    if kinds.contains(.text) {
                        removed.append(message)
                        continue
                    }
                    var changed = false
                    var media: [Media] = []
                    for item in message.media {
                        if let kind = tghubSavedKind(item), kinds.contains(kind) {
                            resourceIds.append(contentsOf: tghubLocalResources(item).map(\.id))
                            media.append(tghubExpiredPlaceholder(item))
                            changed = true
                        } else {
                            media.append(item)
                        }
                    }
                    if changed {
                        transaction.updateMessage(message.id, update: { current in
                            return .update(tghubStoreMessage(current, media: media))
                        })
                    }
                }
            }
            if !resourceIds.isEmpty {
                let _ = self.postbox.mediaBox.removeCachedResources(Array(Set(resourceIds)), force: true).start()
            }
            self.removeKeptCopies(removed, transaction: transaction)
        }
        |> ignoreValues
    }

    /// A chat's kept copies of deleted messages, newest first.
    public func deletedMessages(peerId: EnginePeer.Id) -> Signal<[EngineMessage], NoError> {
        return self.postbox.transaction { transaction -> [EngineMessage] in
            return self.keptCopies(peerId: peerId, transaction: transaction).sorted(by: { $0.index > $1.index }).map(EngineMessage.init)
        }
    }
}
