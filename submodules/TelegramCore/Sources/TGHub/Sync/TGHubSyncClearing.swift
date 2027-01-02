import Foundation
import Postbox
import SwiftSignalKit

// TGHub Sync: "Clear on This Device" of the "Storage usage" screen. The files the server has leave this device, and what
// was kept shows that they are on the server; a tap loads them again. Nothing of it is told to the server or the other
// devices. What the server has not taken, with the record that names it, stays until the user says otherwise.

/// Whether a file that is here may leave this device.
enum TGHubSyncFileState: Equatable {
    /// The server has the file and the record about it.
    case onServer
    /// It may still get there, or the server has a smaller one.
    case notYet
    /// Sync does not carry it: of a chat or a kind that is not shared, or too large.
    case never
}

/// `server`: the size of the file the server has. `isRecorded`: the server has also taken the record about it.
func tghubSyncFileState(own: Int64, server: UInt64?, isRecorded: Bool, limit: Int64) -> TGHubSyncFileState {
    if let server, server > 0, UInt64(clamping: own) <= server {
        return isRecorded ? .onServer : .notYet
    }
    return own > limit ? .never : .notYet
}

/// The names of files in the records the engine still has to send. Every sequence that could be such a name is taken, 16
/// bytes after their length: one too many only keeps a file here a little longer.
func tghubSyncQueuedBlobs(_ rows: [Data]) -> Set<Data> {
    var result = Set<Data>()
    for row in rows {
        let bytes = [UInt8](row)
        if bytes.count < 17 {
            continue
        }
        for index in 0 ... (bytes.count - 17) where bytes[index] == 0x50 {
            result.insert(Data(bytes[(index + 1) ..< (index + 17)]))
        }
    }
    return result
}

/// Where a file is kept.
enum TGHubKeptFilePlace: Hashable {
    case copy(MessageId)
    case version(MessageId, date: Int32, text: String)

    var peerId: PeerId {
        switch self {
        case let .copy(id):
            return id.peerId
        case let .version(id, _, _):
            return id.peerId
        }
    }
}

/// What "Clear on This Device" has found, or what it has done.
public struct TGHubClearedHere: Equatable {
    public internal(set) var count: Int = 0
    public internal(set) var bytes: Int64 = 0
    /// These stay: the server does not have them yet.
    public internal(set) var notYet: Int = 0
    /// These stay: Sync does not carry them.
    public internal(set) var never: Int = 0
    var left = Set<TGHubKeptFilePlace>()

    public var leftCount: Int {
        return self.notYet + self.never
    }

    mutating func add(_ state: TGHubSyncFileState, size: Int64, at place: TGHubKeptFilePlace) {
        switch state {
        case .onServer:
            self.count += 1
            self.bytes += size
            return
        case .notYet:
            self.notYet += 1
        case .never:
            self.never += 1
        }
        self.left.insert(place)
    }
}

extension TGHubMessageHistoryContext {
    /// The media of these kinds, in these chats (all when nil), whose files the server has. Only counted unless
    /// `isCounting` is false: then the files are deleted here, and only here. Nil: Sync is not connected.
    public func clearOnThisDevice(peerIds: [EnginePeer.Id]?, kinds: Set<TGHubSavedKind>, isCounting: Bool) -> Signal<TGHubClearedHere?, NoError> {
        return self.postbox.transaction { transaction -> (result: TGHubClearedHere, resourceIds: [MediaResourceId])? in
            guard let applier = self.syncApplier(transaction: transaction) else {
                return nil
            }
            return applier.clearHere(peerIds: peerIds ?? self.keptPeerIds(transaction), kinds: kinds, isCounting: isCounting)
        }
        |> map { cleared -> TGHubClearedHere? in
            guard let cleared else {
                return nil
            }
            // Once it is saved that they are on the server.
            self.removeResources(cleared.resourceIds)
            return cleared.result
        }
    }

    /// Deletes what `clearOnThisDevice` has left, for good: the user was told that it may be the last copy. Not what the
    /// server has by now.
    public func deleteLeftOnThisDevice(_ cleared: TGHubClearedHere, kinds: Set<TGHubSavedKind>) -> Signal<Never, NoError> {
        return self.postbox.transaction { transaction -> Void in
            self.syncApplier(transaction: transaction)?.deleteLeft(cleared.left, kinds: kinds)
        }
        |> ignoreValues
    }
}
