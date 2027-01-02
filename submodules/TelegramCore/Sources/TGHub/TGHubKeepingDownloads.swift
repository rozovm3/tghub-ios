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
}

public enum TGHubKeepingDownload {
    /// In bytes. `isOverSyncLimit`: TGHub Sync will not pass on one of the files, it is too large.
    case progress(received: Int64, total: Int64, isOverSyncLimit: Bool)
    /// nil: everything there was to download is here.
    case ended(TGHubUnsavedReason?)
}

/// What became of the messages to be deleted for everyone and kept here. Those not named here are deleted.
public struct TGHubKeepingResult {
    /// Not deleted: their media could not be saved. The user may have them deleted without.
    public internal(set) var unsavedMedia: [EngineMessage.Id] = []
    /// Not deleted: no copy could be made.
    public internal(set) var leftCount: Int = 0
    /// For want of space.
    public internal(set) var lacksRoom: Bool = false
    /// A kept file is too large for TGHub Sync and stays on this device.
    public internal(set) var isOverSyncLimit: Bool = false
}

/// A file that is not here.
private struct TGHubFileToKeep {
    let message: Message
    let media: Media
    let resource: TelegramMediaResource

    var size: Int64 {
        return max(0, self.resource.size ?? (self.media as? TelegramMediaFile)?.size ?? 0)
    }
}

/// What to download so that the copy is complete; nil for what a copy does not take the file of.
private func tghubResourceToKeep(_ media: Media) -> TelegramMediaResource? {
    if let resource = tghubMainResource(media) {
        return resource
    }
    // A sticker sent as a file of a secret chat is in no set.
    return (media as? TelegramMediaFile)?.resource as? SecretFileMediaResource
}

/// Which files there is room for, taken in order, when `freeSpace` is what the device has. A copy made by the system takes
/// no room of its own.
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

/// Whether this medium's file is too large for TGHub Sync.
func tghubIsOverSyncLimit(_ media: Media, size: Int64) -> Bool {
    guard let kind = tghubSyncMedia([media], spoiler: false)?.kind else {
        return false
    }
    let limit = TGHubSyncFiles.uploadLimit(kind)
    return limit > 0 && size > limit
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
                guard let resource = tghubResourceToKeep(media), self.postbox.mediaBox.completedResourceStoragePath(id: resource.id) == nil, resourceIds.insert(resource.id).inserted else {
                    continue
                }
                result.append(TGHubFileToKeep(message: message, media: media, resource: resource))
            }
        }
        return result
    }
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
    |> then(fetched |> map(Optional.init))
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
        // Of a long rich message Telegram sends the beginning. The rest is asked for as "Show more" does.
        let pages = account.postbox.transaction { transaction -> [MessageId] in
            return tghubLiveMessageIds(messageIds).filter { id in
                return transaction.getMessage(id)?.richText.map { !$0.tghubPage.isComplete } ?? false
            }
        }
        |> mapToSignal { ids -> Signal<Void, NoError> in
            if ids.isEmpty {
                return .single(Void())
            }
            return combineLatest(ids.map { self.requestFullRichText(id: $0) |> take(1) })
            |> map { _ -> Void in }
        }
        let files = pages
        |> mapToSignal { _ -> Signal<(files: [TGHubFileToKeep], isSyncOn: Bool), NoError> in
            return account.postbox.transaction { transaction -> (files: [TGHubFileToKeep], isSyncOn: Bool) in
                return (history.filesToKeep(messageIds, transaction: transaction), history.syncApplier(transaction: transaction) != nil)
            }
        }
        |> mapToSignal { wanted, isSyncOn -> Signal<TGHubKeepingDownload, NoError> in
            let fits = tghubFittingDownloads(wanted.map(\.size), freeSpace: history.freeSpaceForKeeping)
            let files = zip(wanted, fits).filter { $0.1 }.map { $0.0 }
            let lacksRoom = files.count < wanted.count
            if files.isEmpty {
                return .single(.ended(lacksRoom ? .noRoom : nil))
            }
            let total = files.reduce(Int64(0), { $0 + $1.size })
            let isOverSyncLimit = isSyncOn && files.contains(where: { tghubIsOverSyncLimit($0.media, size: $0.size) })
            return combineLatest(files.map { tghubDownload($0, mediaBox: account.postbox.mediaBox) })
            |> map { states -> TGHubKeepingDownload in
                if states.contains(where: { $0.isHere == nil }) {
                    return .progress(received: states.reduce(Int64(0), { $0 + $1.received }), total: total, isOverSyncLimit: isOverSyncLimit)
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
        return account.postbox.transaction { transaction -> TGHubKeepingResult in
            return account.tghubMessageHistory.deleteKeepingCopies(of: messageIds, withoutMedia: withoutMedia, stateManager: account.stateManager, transaction: transaction)
        }
    }
}
