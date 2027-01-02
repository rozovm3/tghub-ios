import Foundation
import Postbox
import SwiftSignalKit

// TGHub: "Delete for everyone, keep for me" first downloads what is not on this device, with Telegram's own download
// (docs/spec/message-history.md in the TGHub repository). Only then are the copies made and the messages deleted
// (TGHubMessageHistoryContext.deleteKeepingCopies). Nothing of this is remembered: what the user, the background or the
// end of the app stops is not resumed, and nothing has been deleted by then.

/// Why the media of a message could not be saved.
public enum TGHubUnsavedReason {
    case noNetwork
    case noRoom
    /// The server does not give it, or it would have to be opened or paid for.
    case unavailable
    /// Nothing is missing of their media: a copy kept before stands in the way.
    case otherCopy
}

public enum TGHubKeepingDownload {
    /// In bytes.
    case progress(received: Int64, total: Int64)
    /// nil: everything there was to download is here.
    case ended(TGHubUnsavedReason?)
}

/// What became of the messages to be deleted for everyone and kept here. Those not named here are deleted.
public struct TGHubKeepingResult {
    /// Not deleted: their media, or the rest of a long rich message, could not be saved. Without a connection also those that
    /// could go: nothing is deleted before the user has answered.
    public internal(set) var unsavedMedia: [EngineMessage.Id] = []
    /// Why, if it is known here.
    public internal(set) var unsavedReason: TGHubUnsavedReason?
    /// The user may have some of them deleted without their media. Never one whose text is not whole.
    public internal(set) var canGoWithoutMedia: Bool = false
    /// Not deleted: no copy could be made.
    public internal(set) var leftCount: Int = 0
    /// For want of space.
    public internal(set) var lacksRoom: Bool = false
}

/// A file that is not here.
private struct TGHubFileToKeep {
    let message: Message
    let media: Media
    let resource: TelegramMediaResource
    /// What is here of it already takes up its room.
    let missing: Int64

    var size: Int64 {
        return TGHubFileToKeep.size(of: self.resource, in: self.media)
    }

    static func size(of resource: TelegramMediaResource, in media: Media) -> Int64 {
        return max(0, resource.size ?? (media as? TelegramMediaFile)?.size ?? 0)
    }
}

/// What is still to come of a file of which `stored` bytes are here; the system may have given them some more room.
func tghubMissingSize(_ size: Int64, stored: Int64) -> Int64 {
    return max(0, size - max(0, stored))
}

/// The room a file downloaded in part takes up, whose length may already be that of the whole.
func tghubStoredSize(path: String) -> Int64 {
    var value = stat()
    // Blocks of 512 bytes, whatever the file system's own are.
    return lstat(path, &value) == 0 ? Int64(value.st_blocks) * 512 : 0
}

/// What to download so that the copy is complete; nil for what a copy does not take the file of.
private func tghubResourceToKeep(_ media: Media) -> TelegramMediaResource? {
    if let resource = tghubMainResource(media) {
        return resource
    }
    // A sticker sent as a file of a secret chat is in no set.
    return (media as? TelegramMediaFile)?.resource as? SecretFileMediaResource
}

/// Which files there is room for, taken in order, when `freeSpace` is what the device has; `sizes`: what is still to come of
/// each. The copies need no room: on the file system of iOS a copy shares the bytes of its file.
func tghubFittingDownloads(_ sizes: [Int64], freeSpace: Int64?) -> [Bool] {
    var total: Int64 = 0
    return sizes.map { size -> Bool in
        if !tghubHasRoomForKeeping(freeSpace: freeSpace.map { $0 - total - size }) {
            return false
        }
        total += size
        return true
    }
}

extension TGHubMessageHistoryContext {
    /// What is free on the device.
    var freeSpaceForKeeping: Int64? {
        let attributes = try? FileManager.default.attributesOfFileSystem(forPath: self.postbox.mediaBox.basePath)
        return (attributes?[FileAttributeKey.systemFreeSize] as? NSNumber)?.int64Value
    }

    /// The files of these messages that are not here. Nothing is opened or paid for: self-destructing media is left out, and so is
    /// paid media that is not paid for.
    fileprivate func filesToKeep(_ ids: [MessageId], transaction: Transaction) -> [TGHubFileToKeep] {
        var result: [TGHubFileToKeep] = []
        var resourceIds = Set<MediaResourceId>()
        for id in tghubLiveMessageIds(ids) {
            guard let message = transaction.getMessage(id), tghubCanKeepCopy(of: message), !message.containsSecretMedia else {
                continue
            }
            for media in message.tghubFiles {
                // Of a live photo also what moves in it.
                for resource in [tghubResourceToKeep(media), (media as? TelegramMediaImage)?.video?.resource] {
                    guard let resource, tghubIsFromServer(resource), self.postbox.mediaBox.completedResourceStoragePath(id: resource.id) == nil, resourceIds.insert(resource.id).inserted else {
                        continue
                    }
                    let size = TGHubFileToKeep.size(of: resource, in: media)
                    result.append(TGHubFileToKeep(message: message, media: media, resource: resource, missing: tghubMissingSize(size, stored: tghubStoredSize(path: self.postbox.mediaBox.storePathsForId(resource.id).partial))))
                }
            }
        }
        return result
    }
}

/// Has the system write out what it still holds back of this file. `toDisk`: the disk too.
func tghubFlush(path: String, toDisk: Bool) -> Bool {
    let file = open(path, O_RDONLY)
    if file < 0 {
        return false
    }
    defer {
        close(file)
    }
    if toDisk && fcntl(file, F_FULLFSYNC) == 0 {
        return true
    }
    return fsync(file) == 0
}

/// Telegram's own download of one file: the bytes that are here, and whether it has ended well once it has ended.
private func tghubDownload(_ file: TGHubFileToKeep, mediaBox: MediaBox) -> Signal<(received: Int64, isHere: Bool?), NoError> {
    var contentType: MediaResourceUserContentType = .image
    var statsCategory: MediaResourceStatsCategory = .image
    if let file = file.media as? TelegramMediaFile {
        contentType = MediaResourceUserContentType(file: file)
        statsCategory = statsCategoryForFileWithAttributes(file.attributes)
    }
    let reference = AnyMediaReference.message(message: MessageReference(file.message), media: file.media)
    let size = file.size
    let received = mediaBox.resourceStatus(file.resource)
    |> map { status -> Int64 in
        switch status {
        case .Local:
            return size
        case let .Remote(progress), let .Fetching(_, progress), let .Paused(progress):
            return Int64(Double(size) * Double(max(0.0, min(1.0, progress))))
        }
    }
    let fetched: Signal<Bool, NoError> = fetchedMediaResource(mediaBox: mediaBox, userLocation: .peer(file.message.id.peerId), userContentType: contentType, reference: reference.resourceReference(file.resource), statsCategory: statsCategory)
    |> ignoreValues
    |> map { _ -> Bool in }
    |> then(.single(true))
    |> `catch` { _ -> Signal<Bool, NoError> in
        return .single(false)
    }
    let ended = Signal<Bool?, NoError>.single(nil)
    |> then(fetched
    |> deliverOn(Queue.concurrentDefaultQueue())
    |> map { isHere -> Bool? in
        if isHere, let path = mediaBox.completedResourceStoragePath(id: file.resource.id) {
            // Here, so that little is left to write out while the database waits for the copies.
            let _ = tghubFlush(path: path, toDisk: false)
        }
        return isHere
    })
    return combineLatest(received, ended)
    |> map { received, isHere -> (received: Int64, isHere: Bool?) in
        return (received, isHere)
    }
}

/// Becomes true when there has been no connection for a while.
private func tghubIsNetworkLost(_ account: Account) -> Signal<Bool, NoError> {
    return account.networkState
    |> map { state -> Double? in
        switch state {
        case .waitingForNetwork:
            return 5.0
        case .connecting:
            return 30.0
        case .updating, .online:
            return nil
        }
    }
    |> distinctUntilChanged
    |> mapToSignal { timeout -> Signal<Bool, NoError> in
        guard let timeout else {
            return .single(false)
        }
        return .single(false)
        |> then(.single(true) |> delay(timeout, queue: Queue.concurrentDefaultQueue()))
    }
    |> distinctUntilChanged
}

public extension TelegramEngine.Messages {
    /// TGHub: downloads what "Delete for everyone, keep for me" needs of these messages and is not on this device. Ends with
    /// `.ended`; disposing of the signal stops it. Deletes nothing.
    func tghubDownloadForKeeping(messageIds: [EngineMessage.Id]) -> Signal<TGHubKeepingDownload, NoError> {
        let account = self.account
        let history = account.tghubMessageHistory
        let downloads = account.postbox.transaction { transaction -> [TGHubFileToKeep] in
            return history.filesToKeep(messageIds, transaction: transaction)
        }
        |> mapToSignal { wanted -> Signal<TGHubKeepingDownload, NoError> in
            let fits = tghubFittingDownloads(wanted.map(\.missing), freeSpace: history.freeSpaceForKeeping)
            let files = zip(wanted, fits).filter { $0.1 }.map { $0.0 }
            let lacksRoom = files.count < wanted.count
            if files.isEmpty {
                return .single(.ended(lacksRoom ? .noRoom : nil))
            }
            let total = files.reduce(Int64(0), { $0 + $1.size })
            return combineLatest(files.map { tghubDownload($0, mediaBox: account.postbox.mediaBox) })
            |> map { states -> TGHubKeepingDownload in
                if states.contains(where: { $0.isHere == nil }) {
                    return .progress(received: states.reduce(Int64(0), { $0 + $1.received }), total: total)
                }
                if lacksRoom {
                    return .ended(.noRoom)
                }
                if states.allSatisfy({ $0.isHere == true }) {
                    return .ended(nil)
                }
                return .ended(tghubHasRoomForKeeping(freeSpace: history.freeSpaceForKeeping) ? .unavailable : .noRoom)
            }
        }
        // Of a long rich message Telegram sends the beginning. The rest is asked for as "Show more" does, also when it is here
        // and a file of it is not: what was loaded before has old references to its files.
        let pages = account.postbox.transaction { transaction -> [MessageId] in
            return tghubLiveMessageIds(messageIds).filter { id in
                guard let message = transaction.getMessage(id), let richText = message.richText else {
                    return false
                }
                return !richText.tghubPage.isComplete || (!richText.instantPage.isComplete && !history.filesToKeep([id], transaction: transaction).isEmpty)
            }
        }
        |> mapToSignal { ids -> Signal<Bool, NoError> in
            if ids.isEmpty {
                return .single(true)
            }
            // Nothing to count yet: the window shows that something is going on, and can be cancelled.
            return .single(false)
            |> then(combineLatest(ids.map { self.requestFullRichText(id: $0) |> take(1) })
            |> map { _ -> Bool in
                return true
            })
        }
        let files = pages
        |> mapToSignal { arePagesHere -> Signal<TGHubKeepingDownload, NoError> in
            return arePagesHere ? downloads : .single(.progress(received: 0, total: 0))
        }
        return combineLatest(
            Signal<TGHubKeepingDownload?, NoError>.single(nil) |> then(files |> map(Optional.init)),
            tghubIsNetworkLost(account)
        )
        |> mapToSignal { download, isNetworkLost -> Signal<TGHubKeepingDownload, NoError> in
            if let download, case .ended = download {
                return .single(download)
            }
            if isNetworkLost {
                return .single(.ended(.noNetwork))
            }
            if let download {
                return .single(download)
            }
            return .complete()
        }
        |> take(until: { download in
            if case .ended = download {
                return SignalTakeAction(passthrough: true, complete: true)
            }
            return SignalTakeAction(passthrough: true, complete: false)
        })
    }

    /// TGHub: "Delete for everyone, keep for me": the messages go for everyone, and copies of them stay here with the deleted mark.
    /// Copies among them stay as they are. What could not be saved is not deleted, and the result names it. `withoutMedia`: the
    /// user has chosen to delete those whose media is not here as well.
    func tghubDeleteMessagesKeepingCopies(messageIds: [EngineMessage.Id], withoutMedia: Bool) -> Signal<TGHubKeepingResult, NoError> {
        let account = self.account
        return account.networkState
        |> take(1)
        |> mapToSignal { state -> Signal<TGHubKeepingResult, NoError> in
            let isConnected: Bool
            switch state {
            case .waitingForNetwork, .connecting:
                isConnected = false
            case .updating, .online:
                isConnected = true
            }
            return account.postbox.transaction { transaction -> TGHubKeepingResult in
                return account.tghubMessageHistory.deleteKeepingCopies(of: messageIds, withoutMedia: withoutMedia, isConnected: isConnected, stateManager: account.stateManager, transaction: transaction)
            }
        }
    }
}
