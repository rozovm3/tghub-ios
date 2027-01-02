import Foundation
import Postbox
import SwiftSignalKit

// TGHub: a message was deleted or edited while its photo or file was still being downloaded. The download goes on, and
// the finished file takes the place of the placeholder in the kept copy (docs/spec/media-download.md in the TGHub
// repository, "Deletion before the file is ready"). An unfinished file is never taken for a finished one. Kept in memory
// only: what the app's end interrupts stays a placeholder.

/// The representation of a photo the chat downloads and shows in full (`largestRepresentationForPhoto` of
/// PhotoResources); the smaller ones are previews.
func tghubMainRepresentation(_ image: TelegramMediaImage) -> TelegramMediaImageRepresentation? {
    return progressiveImageRepresentation(image.representations) ?? image.representationForDisplayAtSize(PixelDimensions(width: 1280, height: 1280))
}

/// Those of `representations` that are the photo itself, at least as large as its main representation.
func tghubWholeRepresentations(of image: TelegramMediaImage, among representations: [TelegramMediaImageRepresentation]) -> [TelegramMediaImageRepresentation] {
    guard let main = tghubMainRepresentation(image) else {
        return representations
    }
    return representations.filter { $0.dimensions.width >= main.dimensions.width && $0.dimensions.height >= main.dimensions.height }
}

/// The resource without which a photo or file is not saved; nil for what the history does not copy.
func tghubMainResource(_ media: Media) -> TelegramMediaResource? {
    if tghubSavedKind(media) == nil {
        return nil
    }
    if let image = media as? TelegramMediaImage {
        return tghubMainRepresentation(image)?.resource
    }
    return (media as? TelegramMediaFile)?.resource
}

/// Whether the file comes from Telegram's server. One just sent from here may still point at a file or a photo outside the
/// app's storage, which may have been changed since: that is not what was sent.
func tghubIsFromServer(_ resource: TelegramMediaResource) -> Bool {
    return resource is TelegramMultipartFetchableResource
}

/// A placeholder that waits for its file.
struct TGHubUnfinishedMedia {
    enum Target: Equatable {
        /// The id of the kept copy.
        case copy(MessageId)
        case version(MessageId, date: Int32, text: String)

        var peerId: PeerId {
            switch self {
            case let .copy(id), let .version(id, _, _):
                return id.peerId
            }
        }
    }

    let target: Target
    /// As it was in the message.
    let media: Media
    let resource: TelegramMediaResource
    /// The files the deletion would have removed at once (a secret chat's); they go when nothing waits for them.
    let originalIds: [MediaResourceId]
    /// The file may be asked for, once, if nobody was downloading it.
    let mayBegin: Bool
}

/// So many downloads at most are begun in a chat for messages that are gone, however many go at once.
private let tghubMaxBegunDownloads = 50

final class TGHubMediaCompletion {
    private struct State {
        var nextId = 0
        var items: [Int: (item: TGHubUnfinishedMedia, disposable: MetaDisposable)] = [:]
    }

    private let mediaBox: MediaBox
    private let state = Atomic<State>(value: State())
    /// Called once for each item, with whether its file is here now.
    private let ended: (TGHubUnfinishedMedia, Bool) -> Void

    init(mediaBox: MediaBox, ended: @escaping (TGHubUnfinishedMedia, Bool) -> Void) {
        self.mediaBox = mediaBox
        self.ended = ended
    }

    deinit {
        for (_, value) in self.state.with({ $0.items }) {
            value.disposable.dispose()
        }
    }

    /// Joins the download of the item's file if one is running, so that it does not stop with the message, or begins one
    /// if the item allows it.
    func add(_ item: TGHubUnfinishedMedia) {
        let disposable = MetaDisposable()
        var id = 0
        var mayBegin = item.mayBegin
        let _ = self.state.modify { state in
            var state = state
            mayBegin = item.mayBegin && state.items.values.filter({ $0.item.mayBegin && $0.item.target.peerId == item.target.peerId }).count < tghubMaxBegunDownloads
            id = state.nextId
            state.nextId += 1
            state.items[id] = (item, disposable)
            return state
        }
        let itemId = id
        disposable.set(self.isFinished(item, mayBegin: mayBegin).start(next: { [weak self] isFinished in
            self?.end(itemId, isFinished: isFinished)
        }))
    }

    /// What was cleared or erased meanwhile must not come back.
    func cancel(where f: (TGHubUnfinishedMedia) -> Bool) {
        for (id, value) in self.state.with({ $0.items }) where f(value.item) {
            value.disposable.dispose()
            self.end(id, isFinished: false)
        }
    }

    private func end(_ id: Int, isFinished: Bool) {
        var ended: TGHubUnfinishedMedia?
        let _ = self.state.modify { state in
            var state = state
            ended = state.items.removeValue(forKey: id)?.item
            return state
        }
        if let ended {
            self.ended(ended, isFinished)
        }
    }

    private func isFinished(_ item: TGHubUnfinishedMedia, mayBegin: Bool) -> Signal<Bool, NoError> {
        let mediaBox = self.mediaBox
        return mediaBox.tghubIsFetchedInFull(item.resource)
        |> mapToSignal { isFetched -> Signal<Bool, NoError> in
            if !isFetched && !mayBegin {
                return .single(false)
            }
            return tghubFetchInFull(item, mediaBox: mediaBox)
        }
    }
}

/// Telegram's own download of the item's file; it joins the one that runs, if there is one. The message is gone, so
/// nobody is asked for a new reference to the file: without a valid one the download just fails.
private func tghubFetchInFull(_ item: TGHubUnfinishedMedia, mediaBox: MediaBox) -> Signal<Bool, NoError> {
    var contentType: MediaResourceUserContentType = .image
    var statsCategory: MediaResourceStatsCategory = .image
    if let file = item.media as? TelegramMediaFile {
        contentType = MediaResourceUserContentType(file: file)
        statsCategory = statsCategoryForFileWithAttributes(file.attributes)
    }
    return fetchedMediaResource(mediaBox: mediaBox, userLocation: .peer(item.target.peerId), userContentType: contentType, reference: .standalone(resource: item.resource), statsCategory: statsCategory)
    |> ignoreValues
    |> map { _ -> Bool in }
    |> then(.single(true))
    |> `catch` { _ -> Signal<Bool, NoError> in
        return .single(false)
    }
}

extension TGHubMessageHistoryContext {
    /// If the file of this message's photo or file is still on its way, the placeholder kept in its stead waits for it.
    /// False if nothing is missing; then `originalIds` are left to the caller.
    func completeLater(_ message: Message, keptMedia: [Media]?, target: TGHubUnfinishedMedia.Target, originalIds: [MediaResourceId] = []) -> Bool {
        guard let keptMedia, keptMedia.contains(where: { $0 is TelegramMediaExpiredContent }) else {
            return false
        }
        for media in message.media {
            if let resource = tghubMainResource(media), tghubIsFromServer(resource) {
                self.mediaCompletion?.add(TGHubUnfinishedMedia(target: target, media: media, resource: resource, originalIds: originalIds, mayBegin: self.beginsForDeleted(message)))
                return true
            }
        }
        return false
    }

    /// The download of a file a placeholder waited for has ended.
    func mediaEnded(_ item: TGHubUnfinishedMedia, isFinished: Bool) {
        let _ = self.postbox.transaction({ transaction -> Void in
            if isFinished {
                self.fillPlaceholder(item, transaction: transaction)
            }
            // The copy has its own file by now.
            self.removeResources(item.originalIds)
        }).start()
    }

    private func fillPlaceholder(_ item: TGHubUnfinishedMedia, transaction: Transaction) {
        guard let media = self.copyMedia(item.media), !(media is TelegramMediaExpiredContent) else {
            return
        }
        let isFilled: Bool
        switch item.target {
        case let .copy(id):
            isFilled = self.fillCopy(id, with: media, transaction: transaction)
            if isFilled {
                tghubSyncSavedCopies(transaction: transaction, ids: [id])
            }
        case let .version(id, date, text):
            isFilled = self.fillVersion(of: id, date: date, text: text, with: media, transaction: transaction)
            if isFilled {
                tghubSyncSavedVersions(transaction: transaction, id: id)
            }
        }
        if !isFilled {
            self.removeResources(tghubLocalResources(media).map(\.id))
        }
    }

    /// TGHub Sync's view of what is kept, also after the connection has ended: something may still be hidden.
    func rowsApplier(transaction: Transaction) -> TGHubSyncApplier? {
        guard let rows = transaction.tghubSyncRows else {
            return nil
        }
        return TGHubSyncApplier(history: self, transaction: transaction, rows: rows, downloadsMedia: false, isRepeating: false)
    }

    /// The server's medium among these if the finished file in `media` takes its place: another device has passed on a
    /// smaller one, which is not the whole.
    func smallerServerMedium(_ shown: [Media], than media: Media) -> Int? {
        let mediaBox = self.postbox.mediaBox
        guard let index = shown.firstIndex(where: { $0.id?.namespace == Namespaces.Media.TGHubSync }), let resource = tghubLocalResources(shown[index]).first else {
            return nil
        }
        guard let own = tghubSyncOwnResource([media]), let path = mediaBox.completedResourceStoragePath(id: own.id), let size = MediaBoxContent.contentSize(path: path) else {
            return nil
        }
        return tghubSyncTakesPlace(own: size, shown: resource.size, isShownHere: mediaBox.completedResourceStoragePath(id: resource.id) != nil) ? index : nil
    }

    /// Which of these media the finished file takes the place of.
    private func indexToFill(_ shown: [Media], with media: Media) -> Int? {
        return shown.firstIndex(where: { $0 is TelegramMediaExpiredContent }) ?? self.smallerServerMedium(shown, than: media)
    }

    /// Whether the media of this kept copy were erased from another device.
    func isMediaErased(ofCopy copy: Message, transaction: Transaction) -> Bool {
        guard let applier = self.rowsApplier(transaction: transaction), let key = tghubSyncMessageKey(id: copy.tghubOriginalId, timestamp: copy.timestamp, accountPeerId: self.accountPeerId) else {
            return false
        }
        return applier.isMediaErased(.copy(key))
    }

    /// Puts the medium in place of the kept copy's placeholder, or of a smaller file from another device. False if there is
    /// no such copy any more, if its media is erased, or if it shows a file at least as large.
    func fillCopy(_ id: MessageId, with media: Media, transaction: Transaction) -> Bool {
        guard let message = transaction.getMessage(id), let facts = message.tghubDeleted, let index = self.indexToFill(message.media, with: media) else {
            return false
        }
        let applier = self.rowsApplier(transaction: transaction)
        let target = tghubSyncMessageKey(id: message.tghubOriginalId, timestamp: message.timestamp, accountPeerId: self.accountPeerId).map { TGHubSyncTarget.copy($0) }
        if let applier, let target, applier.isMediaErased(target) {
            return false
        }
        var updated = message.media
        updated[index] = media
        transaction.updateMessage(id, update: { current in
            var attributes = current.attributes.filter { !($0 is TGHubDeletedMessageAttribute) }
            attributes.append(facts.with(mediaInfo: nil))
            return .update(tghubStoreMessage(current, media: updated, attributes: attributes))
        })
        if let applier, let target {
            applier.ownFileCame(target, insteadOf: message.media[index])
        }
        return true
    }

    private func fillVersion(of id: MessageId, date: Int32, text: String, with media: Media, transaction: Transaction) -> Bool {
        let entryId = tghubVersionsEntryId(id)
        var versions = tghubDecodeVersions(transaction.retrieveItemCacheEntry(id: entryId))
        guard let index = versions.firstIndex(where: { $0.date == date && $0.text == text && $0.hiding == 0 }), let mediaIndex = self.indexToFill(versions[index].media, with: media) else {
            return false
        }
        let applier = self.rowsApplier(transaction: transaction)
        let target = applier?.key(of: versions[index], id: id).map { TGHubSyncTarget.version($0) }
        if let applier, let target, applier.isMediaErased(target) {
            return false
        }
        var updated = versions[index].media
        let shown = updated[mediaIndex]
        updated[mediaIndex] = media
        versions[index] = versions[index].with(media: updated, mediaInfo: nil)
        transaction.putItemCacheEntry(id: entryId, entry: tghubEncodeVersions(versions))
        self.refreshShownVersions(of: id, transaction: transaction)
        if let applier, let target {
            applier.ownFileCame(target, insteadOf: shown)
        }
        return true
    }
}
