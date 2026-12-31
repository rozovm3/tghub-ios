import Foundation
import Security
import TGHubSyncCore

// TGHub Sync: the engine of the core behind its C interface (ffi/include/tghub_sync.h of tghub-sync-core). It neither
// waits nor sends anything itself: every call takes a command and gives what is to be saved, sent and shown.

enum TGHubSyncEngineError: Error, Equatable {
    /// The library is another version than this code was written for.
    case version
    /// The system gave no random bytes.
    case random
    /// The core's answer could not be read.
    case output
    /// `TGSYNC_…` of the header.
    case refused(Int32)

    static let tooLong = TGHubSyncEngineError.refused(Int32(TGSYNC_TOO_LONG))
    static let state = TGHubSyncEngineError.refused(Int32(TGSYNC_STATE))
    static let tooYoung = TGHubSyncEngineError.refused(Int32(TGSYNC_TOO_YOUNG))
    static let tooManyAttempts = TGHubSyncEngineError.refused(Int32(TGSYNC_TOO_MANY_ATTEMPTS))
    static let damaged = TGHubSyncEngineError.refused(Int32(TGSYNC_DAMAGED))
    static let broken = TGHubSyncEngineError.refused(Int32(TGSYNC_BROKEN))
    static let notKnown = TGHubSyncEngineError.refused(Int32(TGSYNC_NOT_KNOWN))
}

/// Whether the connection of this device is over after this error. Any other means that something could not be read or done
/// now: nothing is deleted, and it is tried again.
func tghubSyncEndsConnection(_ error: TGHubSyncEngineError) -> Bool {
    return error == TGHubSyncEngineError.damaged
}

/// Not for two threads at once: the host keeps it on its queue.
final class TGHubSyncEngine {
    private static let abiVersion: UInt32 = 3

    /// The version of the core, for the settings of a debug build.
    static var coreVersion: String {
        guard let version = tgsync_version() else {
            return "?"
        }
        return String(cString: version)
    }

    static var isSupported: Bool {
        return UInt32(tgsync_abi_version()) == TGHubSyncEngine.abiVersion
    }

    /// The core's own check of its cryptography and formats: 0 if all is well.
    static func selfTest() -> Int32 {
        return Int32(tgsync_selftest())
    }

    private let engine: OpaquePointer

    init(userId: UInt64, serverKey: Data) throws {
        if !TGHubSyncEngine.isSupported {
            throw TGHubSyncEngineError.version
        }
        if serverKey.count != 32 {
            throw TGHubSyncEngineError.refused(Int32(TGSYNC_INVALID))
        }
        let key = [UInt8](serverKey)
        guard let engine = tgsync_open(userId, key) else {
            throw TGHubSyncEngineError.version
        }
        self.engine = engine
    }

    deinit {
        tgsync_close(self.engine)
    }

    /// Gives back a row saved earlier. Only before the first `call`.
    func load(key: Data, value: Data) throws {
        let keyBytes = [UInt8](key)
        let valueBytes = [UInt8](value)
        let result = tgsync_load(self.engine, keyBytes, keyBytes.count, valueBytes, valueBytes.count)
        if result != TGSYNC_OK {
            throw TGHubSyncEngineError.refused(Int32(result))
        }
    }

    func call(nowMs: UInt64, command: Data) throws -> TGHubSyncOutput {
        guard let random = tghubSyncRandomBytes(count: Int(TGSYNC_RANDOM)) else {
            throw TGHubSyncEngineError.random
        }
        let randomBytes = [UInt8](random)
        let commandBytes = [UInt8](command)
        var buffer = tgsync_buffer()
        defer {
            tgsync_buffer_free(&buffer)
        }
        let result = tgsync_call(self.engine, nowMs, randomBytes, randomBytes.count, commandBytes, commandBytes.count, &buffer)
        if result != TGSYNC_OK {
            throw TGHubSyncEngineError.refused(Int32(result))
        }
        guard let bytes = buffer.data, buffer.size != 0 else {
            throw TGHubSyncEngineError.output
        }
        do {
            return try TGHubSyncOutput(data: Data(bytes: bytes, count: buffer.size))
        } catch {
            throw TGHubSyncEngineError.output
        }
    }
}

func tghubSyncRandomBytes(count: Int) -> Data? {
    var bytes = [UInt8](repeating: 0, count: count)
    if SecRandomCopyBytes(kSecRandomDefault, count, &bytes) != errSecSuccess {
        return nil
    }
    return Data(bytes)
}
