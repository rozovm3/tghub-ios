import CryptoKit
import Foundation
import Postbox

// TGHub Sync: files on the disk. What is being downloaded lies in the account's own folder until the engine has
// checked the whole of it; what is uploaded is read from the MediaBox, whose files may be encrypted.

enum TGHubSyncFiles {
    /// Made with the first download.
    static func directory(basePath: String) -> String {
        return basePath + "/tghub-sync"
    }

    static func partPath(directory: String, blob: Data) -> String {
        return directory + "/" + blob.map { String(format: "%02x", Int($0)) }.joined() + ".part"
    }

    /// The bytes are on the disk when this returns true.
    static func write(directory: String, blob: Data, offset: UInt64, data: Data) -> Bool {
        let _ = try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: nil)
        let path = TGHubSyncFiles.partPath(directory: directory, blob: blob)
        let file = open(path, offset == 0 ? O_WRONLY | O_CREAT | O_TRUNC : O_WRONLY | O_CREAT, S_IRUSR | S_IWUSR)
        if file < 0 {
            return false
        }
        defer {
            close(file)
        }
        let bytes = [UInt8](data)
        var written = 0
        while written < bytes.count {
            let count = bytes[written...].withUnsafeBytes { buffer -> Int in
                return pwrite(file, buffer.baseAddress, buffer.count, off_t(offset) + off_t(written))
            }
            if count <= 0 {
                return false
            }
            written += count
        }
        return fsync(file) == 0
    }

    static func readPart(directory: String, blob: Data, offset: UInt64, length: UInt32) -> Data? {
        guard let file = FileHandle(forReadingAtPath: TGHubSyncFiles.partPath(directory: directory, blob: blob)) else {
            return nil
        }
        defer {
            let _ = try? file.close()
        }
        guard (try? file.seek(toOffset: offset)) != nil, let data = try? file.read(upToCount: Int(length)), data.count == Int(length) else {
            return nil
        }
        return data
    }

    static func remove(directory: String, blob: Data) {
        let _ = try? FileManager.default.removeItem(atPath: TGHubSyncFiles.partPath(directory: directory, blob: blob))
    }

    static func removeAll(directory: String) {
        let _ = try? FileManager.default.removeItem(atPath: directory)
    }

    /// The size and the SHA-256 of a file of the MediaBox; nil if it cannot be read.
    static func hash(path: String) -> (size: UInt64, content: Data)? {
        guard let size = MediaBoxContent.contentSize(path: path), size > 0 else {
            return nil
        }
        let step: Int64 = 1024 * 1024
        var hash = SHA256()
        var offset: Int64 = 0
        while offset < size {
            let count = min(step, size - offset)
            guard let data = MediaBoxContent.read(path: path, offset: offset, count: count), Int64(data.count) == count else {
                return nil
            }
            hash.update(data: data)
            offset += count
        }
        return (UInt64(size), Data(hash.finalize()))
    }

    /// Stickers are in sets every device can load from Telegram. Of all others any size is passed on.
    static func isPassedOn(_ kind: TGHubSyncMediaKind) -> Bool {
        return kind != .sticker
    }

    /// Whether earlier versions did not pass a file on for its size.
    static func wasTooLarge(_ kind: TGHubSyncMediaKind, size: Int64) -> Bool {
        switch kind {
        case .video, .file:
            return size > 1024 * 1024 * 1024
        case .photo, .round, .voice, .music, .gif:
            return size > 100 * 1024 * 1024
        case .sticker:
            return false
        }
    }
}
