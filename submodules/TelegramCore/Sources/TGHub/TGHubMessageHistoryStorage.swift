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

func tghubSavedKind(_ media: Media) -> TGHubSavedKind? {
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
func tghubLocalResources(_ media: Media) -> [LocalFileMediaResource] {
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
        if let cover = file.videoCover {
            result.append(contentsOf: tghubLocalResources(cover))
        }
    } else {
        for item in tghubPaidMedia(media) {
            result.append(contentsOf: tghubLocalResources(item))
        }
    }
    return result
}

/// The media in paid media, as far as it is paid for.
func tghubPaidMedia(_ media: Media) -> [Media] {
    return ((media as? TelegramMediaPaidContent)?.extendedMedia ?? []).compactMap { item -> Media? in
        if case let .full(media) = item {
            return media
        }
        return nil
    }
}

func tghubExpiredPlaceholder(_ media: Media) -> Media {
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

func tghubStoreMessage(_ message: Message, text: String? = nil, media: [Media], attributes: [MessageAttribute]? = nil) -> StoreMessage {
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
        text: text ?? message.text,
        attributes: attributes ?? message.attributes,
        media: media
    )
}

/// A chat's messages with previous versions (`TGHubMessageHistoryKeys.versionsIndex`).
private struct TGHubVersionsIndex: Codable {
    var namespaces: [Int32]
    var ids: [Int32]

    init(_ messageIds: [MessageId]) {
        self.namespaces = messageIds.map(\.namespace)
        self.ids = messageIds.map(\.id)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: StringCodingKey.self)
        self.namespaces = try container.decodeIfPresent([Int32].self, forKey: "n") ?? []
        self.ids = try container.decodeIfPresent([Int32].self, forKey: "i") ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: StringCodingKey.self)
        try container.encode(self.namespaces, forKey: "n")
        try container.encode(self.ids, forKey: "i")
    }

    func messageIds(peerId: PeerId) -> [MessageId] {
        if self.namespaces.count != self.ids.count {
            return []
        }
        return zip(self.namespaces, self.ids).map { MessageId(peerId: peerId, namespace: $0.0, id: $0.1) }
    }
}

extension TGHubMessageHistoryContext {
    func keptPeerIds(_ transaction: Transaction) -> [PeerId] {
        let values = transaction.getPreferencesEntry(key: TGHubMessageHistoryKeys.peers)?.get([Int64].self) ?? []
        return values.map { PeerId($0) }
    }

    private func setKeptPeerIds(_ peerIds: [PeerId], transaction: Transaction) {
        transaction.updatePreferencesEntry(key: TGHubMessageHistoryKeys.peers, { _ in
            return PreferencesEntry(peerIds.map { $0.toInt64() }.sorted())
        })
    }

    func keptCopies(peerId: PeerId, transaction: Transaction) -> [Message] {
        var result: [Message] = []
        transaction.withAllMessages(peerId: peerId, namespace: Namespaces.Message.TGHubDeleted, { message in
            result.append(message)
            return true
        })
        return result
    }

    /// Deletes kept copies, the previous versions of the messages they were, and their own files; drops chats that keep
    /// nothing any more from the index. `keepingErased`: without the versions another device has erased, which TGHub Sync
    /// deletes when it is certain.
    func removeKeptCopies(_ messages: [Message], keepingErased: Bool = false, transaction: Transaction) {
        if messages.isEmpty {
            return
        }
        var resourceIds: [MediaResourceId] = []
        for message in messages {
            for media in message.tghubFiles {
                resourceIds.append(contentsOf: tghubLocalResources(media).map(\.id))
            }
        }
        transaction.deleteMessages(messages.map(\.id), forEachMedia: nil)
        tghubForgetUnseenCopies(transaction: transaction, ids: messages.map(\.id))
        let originalIds = messages.map(\.tghubOriginalId)
        for peerId in Set(originalIds.map(\.peerId)) {
            let ids = Set(originalIds.filter { $0.peerId == peerId })
            resourceIds.append(contentsOf: self.rewriteVersions(peerId: peerId, transaction: transaction, { id, version in
                return ids.contains(id) && !(keepingErased && version.hiding != 0) ? nil : version
            }))
        }
        self.removeResources(resourceIds)
        self.pruneKeptPeers(Set(messages.map(\.id.peerId)), transaction: transaction)
    }

    /// Writes what was learnt of a kept message after its copy was made; the copy itself stays as it is.
    func updateFacts(copyId: MessageId, transaction: Transaction, _ f: (TGHubDeletedMessageAttribute) -> TGHubDeletedMessageAttribute) {
        guard let facts = transaction.getMessage(copyId)?.tghubDeleted else {
            return
        }
        let updated = f(facts)
        if updated.isSame(as: facts) {
            return
        }
        transaction.updateMessage(copyId, update: { current in
            var attributes = current.attributes.filter { !($0 is TGHubDeletedMessageAttribute) }
            attributes.append(updated)
            return .update(tghubStoreMessage(current, media: current.media, attributes: attributes))
        })
    }

    /// The files copied for copies that were not stored.
    func removeFiles(of copies: [StoreMessage]) {
        self.removeResources(copies.flatMap(\.tghubFiles).flatMap { tghubLocalResources($0).map(\.id) })
    }

    func removeResources(_ resourceIds: [MediaResourceId]) {
        if !resourceIds.isEmpty {
            let _ = self.postbox.mediaBox.removeCachedResources(Array(Set(resourceIds)), force: true).start()
        }
    }

    /// Drops from the index the chats among `touched` that keep neither copies nor versions any more.
    func pruneKeptPeers(_ touched: Set<PeerId>, transaction: Transaction) {
        if touched.isEmpty {
            return
        }
        let remaining = self.keptPeerIds(transaction).filter { peerId in
            if !touched.contains(peerId) {
                return true
            }
            if !self.versionedMessageIds(peerId: peerId, transaction: transaction).isEmpty {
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

    // MARK: - Edit versions

    func versionedMessageIds(peerId: PeerId, transaction: Transaction) -> [MessageId] {
        return transaction.getPreferencesEntry(key: TGHubMessageHistoryKeys.versionsIndex(peerId))?.get(TGHubVersionsIndex.self)?.messageIds(peerId: peerId) ?? []
    }

    private func setVersionedMessageIds(_ ids: [MessageId], peerId: PeerId, transaction: Transaction) {
        transaction.setPreferencesEntry(key: TGHubMessageHistoryKeys.versionsIndex(peerId), value: ids.isEmpty ? nil : PreferencesEntry(TGHubVersionsIndex(ids)))
        let shownIds = self.idsWithShownVersions(ids, transaction: transaction)
        let _ = self.versionedIds.modify { current in
            return current.filter { $0.peerId != peerId }.union(shownIds)
        }
    }

    /// Versions another device has erased stay for a while, but are not shown (Sync/TGHubSyncApply.swift).
    private func idsWithShownVersions(_ ids: [MessageId], transaction: Transaction) -> [MessageId] {
        return ids.filter { id in
            return tghubDecodeVersions(transaction.retrieveItemCacheEntry(id: tghubVersionsEntryId(id))).contains(where: { $0.hiding == 0 })
        }
    }

    /// After a version of `id` was hidden or shown again.
    func refreshShownVersions(of id: MessageId, transaction: Transaction) {
        let isShown = !self.idsWithShownVersions([id], transaction: transaction).isEmpty
        let _ = self.versionedIds.modify { current in
            var current = current
            if isShown {
                current.insert(id)
            } else {
                current.remove(id)
            }
            return current
        }
    }

    /// The chat has something kept.
    func addKeptPeer(_ peerId: PeerId, transaction: Transaction) {
        var peerIds = self.keptPeerIds(transaction)
        if !peerIds.contains(peerId) {
            peerIds.append(peerId)
            self.setKeptPeerIds(peerIds, transaction: transaction)
        }
    }

    /// Every message with previous versions, for `versionedIds`.
    func allVersionedMessageIds(transaction: Transaction) -> Set<MessageId> {
        var result = Set<MessageId>()
        for peerId in self.keptPeerIds(transaction) {
            result.formUnion(self.idsWithShownVersions(self.versionedMessageIds(peerId: peerId, transaction: transaction), transaction: transaction))
        }
        return result
    }

    func removeVersion(id: MessageId, index: Int, erasing: TGHubSyncErasing, transaction: Transaction) {
        if let applier = self.syncApplier(transaction: transaction) {
            let shown = tghubDecodeVersions(transaction.retrieveItemCacheEntry(id: tghubVersionsEntryId(id))).filter { $0.hiding == 0 }
            if index >= 0 && index < shown.count {
                applier.willErase(shown[index], id: id, erasing)
            }
        }
        var position = 0
        let resourceIds = self.rewriteVersions(peerId: id.peerId, transaction: transaction, { versionId, version in
            if versionId != id || version.hiding != 0 {
                return version
            }
            defer {
                position += 1
            }
            return position == index ? nil : version
        })
        self.removeResources(resourceIds)
        self.pruneKeptPeers([id.peerId], transaction: transaction)
    }

    /// After a version of `id` was stored: the message and its chat go into the indexes.
    func indexVersions(of id: MessageId, transaction: Transaction) {
        var ids = self.versionedMessageIds(peerId: id.peerId, transaction: transaction)
        if !ids.contains(id) {
            ids.append(id)
            self.setVersionedMessageIds(ids, peerId: id.peerId, transaction: transaction)
        }
        self.addKeptPeer(id.peerId, transaction: transaction)
    }

    /// A chat's messages with their previous versions, oldest version first.
    func keptVersions(peerId: PeerId, transaction: Transaction) -> [(MessageId, [TGHubMessageVersion])] {
        return self.versionedMessageIds(peerId: peerId, transaction: transaction).map { id in
            return (id, tghubDecodeVersions(transaction.retrieveItemCacheEntry(id: tghubVersionsEntryId(id))))
        }
    }

    /// Passes each previous version of a chat's messages through `f`, which keeps it, changes it or drops it (nil),
    /// and stores the result. Returns the files of the versions' media that nothing keeps any more; the caller removes
    /// them and prunes the chat index.
    func rewriteVersions(peerId: PeerId, transaction: Transaction, _ f: (MessageId, TGHubMessageVersion) -> TGHubMessageVersion?) -> [MediaResourceId] {
        var removedResources: [MediaResourceId] = []
        var remainingIds: [MessageId] = []
        var changed = false
        for (id, versions) in self.keptVersions(peerId: peerId, transaction: transaction) {
            var updated: [TGHubMessageVersion] = []
            var kept = Set<MediaResourceId>()
            var before = Set<MediaResourceId>()
            for version in versions {
                for media in version.files {
                    before.formUnion(tghubLocalResources(media).map(\.id))
                }
                if let version = f(id, version) {
                    updated.append(version)
                    for media in version.files {
                        kept.formUnion(tghubLocalResources(media).map(\.id))
                    }
                }
            }
            removedResources.append(contentsOf: before.subtracting(kept))
            let isSame = updated.count == versions.count && zip(updated, versions).allSatisfy({ $0.0 === $0.1 })
            if isSame {
                if !versions.isEmpty {
                    remainingIds.append(id)
                }
                continue
            }
            changed = true
            if updated.isEmpty {
                transaction.removeItemCacheEntry(id: tghubVersionsEntryId(id))
            } else {
                transaction.putItemCacheEntry(id: tghubVersionsEntryId(id), entry: tghubEncodeVersions(updated))
                remainingIds.append(id)
            }
        }
        if changed {
            self.setVersionedMessageIds(remainingIds, peerId: peerId, transaction: transaction)
        }
        return removedResources
    }

    // MARK: - Retention

    /// Removes the copies and previous versions kept longer than their chat type's retention, counted from the deletion
    /// or the edit. What TGHub Sync has hidden is left to it, also after its end: some of it waits for the user's decision.
    func applyRetention(transaction: Transaction) {
        if transaction.tghubSyncRows?.get(TGHubSyncRow.termsHeld) != nil {
            // Until the user has confirmed the terms on the Sync screen.
            return
        }
        let settings = transaction.getPreferencesEntry(key: TGHubMessageHistoryKeys.account)?.get(TGHubMessageHistorySettings.self) ?? .default
        if settings.retention.isEmpty {
            return
        }
        let now = self.serverTime
        let privateDays = settings.retention(.privateChats).rawValue
        if privateDays > 0 {
            self.times.applyRetention(transaction: transaction, limit: now - privateDays * 24 * 60 * 60)
        }
        var expired: [Message] = []
        var resourceIds: [MediaResourceId] = []
        var touched = Set<PeerId>()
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
            resourceIds.append(contentsOf: self.rewriteVersions(peerId: peerId, transaction: transaction, { _, version in
                return version.replacedAt < limit && version.hiding == 0 ? nil : version
            }))
            touched.insert(peerId)
        }
        self.removeResources(resourceIds)
        self.removeKeptCopies(expired, keepingErased: true, transaction: transaction)
        self.pruneKeptPeers(touched, transaction: transaction)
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
        return self.postbox.transaction { transaction -> [(Peer, TGHubChatKind, [Message], [TGHubMessageVersion])] in
            var result: [(Peer, TGHubChatKind, [Message], [TGHubMessageVersion])] = []
            for peerId in self.keptPeerIds(transaction) {
                guard let peer = transaction.getPeer(peerId), let kinds = self.chatKinds(peer: peer) else {
                    continue
                }
                let copies = self.keptCopies(peerId: peerId, transaction: transaction)
                let versions = self.keptVersions(peerId: peerId, transaction: transaction).flatMap { $0.1 }.filter { $0.hiding == 0 }
                if !copies.isEmpty || !versions.isEmpty {
                    result.append((peer, kinds.kind, copies, versions))
                }
            }
            return result
        }
        |> deliverOn(Queue.concurrentDefaultQueue())
        |> map { chats -> [TGHubSavedChatUsage] in
            var result: [TGHubSavedChatUsage] = []
            for (peer, chatKind, copies, versions) in chats {
                var bytes: [TGHubSavedKind: Int64] = [:]
                // Previous versions of edited messages count with the kept copies: their text as text, their media by kind.
                var items: [(text: String, media: [Media])] = []
                for copy in copies {
                    items.append((copy.tghubWords, copy.tghubFiles))
                }
                for version in versions {
                    items.append((version.words, version.files))
                }
                for message in items {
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
    /// cleared from a copy that stays leaves an "expired" placeholder in its place. With `includingVersions`, the
    /// previous versions of edited messages are cleared the same way (the storage screen); without, only what deleted
    /// messages left ("Clear deleted" in a chat).
    /// `erasing` matters while TGHub Sync is on: whether the user's other devices lose it too.
    public func clear(peerIds: [EnginePeer.Id]?, kinds: Set<TGHubSavedKind>, includingVersions: Bool = true, erasing: TGHubSyncErasing = .thisDevice) -> Signal<Never, NoError> {
        return self.postbox.transaction { transaction -> Void in
            if includingVersions && kinds.contains(.text) {
                self.times.clear(transaction: transaction, peerIds: peerIds)
                self.registration.clear(transaction: transaction, peerIds: peerIds)
            }
            let peers = peerIds ?? self.keptPeerIds(transaction)
            self.mediaCompletion?.cancel(where: { item in
                if case .version = item.target, !includingVersions {
                    return false
                }
                return peers.contains(item.target.peerId) && (tghubSavedKind(item.media).map { kinds.contains($0) } ?? false)
            })
            var keepsErased = false
            if let applier = self.syncApplier(transaction: transaction) {
                for peerId in peers {
                    applier.willClear(peerId: peerId, kinds: kinds, includingVersions: includingVersions, erasing)
                }
                if case .thisDevice = erasing {
                    // What another device has erased is not shown, and Sync deletes it when it is certain.
                    keepsErased = true
                }
            }
            let keepingErased = keepsErased
            var removed: [Message] = []
            var resourceIds: [MediaResourceId] = []
            for peerId in peers {
                // Previous versions of edited messages: whole messages go with "text", a cleared medium leaves the same
                // placeholder as in a copy.
                resourceIds.append(contentsOf: self.rewriteVersions(peerId: peerId, transaction: transaction, { _, version in
                    if !includingVersions || (keepingErased && version.hiding != 0) {
                        return version
                    }
                    if kinds.contains(.text) {
                        return nil
                    }
                    return self.withoutMedia(version, kinds: kinds)
                }))
                for message in self.keptCopies(peerId: peerId, transaction: transaction) {
                    if kinds.contains(.text) {
                        removed.append(message)
                        continue
                    }
                    resourceIds.append(contentsOf: self.clearMedia(of: message, kinds: kinds, transaction: transaction))
                }
            }
            self.removeResources(resourceIds)
            self.removeKeptCopies(removed, keepingErased: keepingErased, transaction: transaction)
            self.pruneKeptPeers(Set(peers), transaction: transaction)
        }
        |> ignoreValues
    }

    /// The version with placeholders for its media of these kinds; the same one if it has none.
    private func withoutMedia(_ version: TGHubMessageVersion, kinds: Set<TGHubSavedKind>) -> TGHubMessageVersion {
        var changed = false
        let media = version.media.map { item -> Media in
            if let kind = tghubSavedKind(item), kinds.contains(kind) {
                changed = true
                return tghubExpiredPlaceholder(item)
            }
            return item
        }
        let cleared = changed ? version.with(media: media, mediaInfo: nil) : version
        if let richText = version.richText?.tghubRemoving(kinds) {
            return cleared.with(richText: richText.attribute)
        }
        return cleared
    }

    /// Puts placeholders in place of the copy's media of these kinds. Returns their files, for the caller to remove.
    private func clearMedia(of message: Message, kinds: Set<TGHubSavedKind>, transaction: Transaction) -> [MediaResourceId] {
        var resourceIds: [MediaResourceId] = []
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
        var attributes = message.attributes
        if let richText = message.richText?.tghubRemoving(kinds) {
            resourceIds.append(contentsOf: richText.removed.flatMap(tghubLocalResources).map(\.id))
            attributes = attributes.filter { !($0 is RichTextMessageAttribute) } + [richText.attribute]
            changed = true
        }
        if changed {
            transaction.updateMessage(message.id, update: { current in
                return .update(tghubStoreMessage(current, media: media, attributes: attributes))
            })
        }
        return resourceIds
    }

    /// Clears the media of these kinds kept at these places alone.
    func deleteMedia(at places: Set<TGHubKeptFilePlace>, kinds: Set<TGHubSavedKind>, transaction: Transaction) {
        var resourceIds: [MediaResourceId] = []
        for peerId in Set(places.map(\.peerId)) {
            resourceIds.append(contentsOf: self.rewriteVersions(peerId: peerId, transaction: transaction, { id, version in
                return places.contains(.version(id, date: version.date, text: version.text)) ? self.withoutMedia(version, kinds: kinds) : version
            }))
        }
        for place in places {
            if case let .copy(id) = place, let message = transaction.getMessage(id) {
                resourceIds.append(contentsOf: self.clearMedia(of: message, kinds: kinds, transaction: transaction))
            }
        }
        self.removeResources(resourceIds)
    }

    /// A chat's kept copies of deleted messages, newest first.
    public func deletedMessages(peerId: EnginePeer.Id) -> Signal<[EngineMessage], NoError> {
        return self.postbox.transaction { transaction -> [EngineMessage] in
            return self.keptCopies(peerId: peerId, transaction: transaction).sorted(by: { $0.index > $1.index }).map(EngineMessage.init)
        }
    }
}
