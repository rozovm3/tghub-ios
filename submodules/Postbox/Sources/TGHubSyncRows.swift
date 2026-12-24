import Foundation

// TGHub Sync: rows of bytes in a table of their own in the account's encrypted database, so that a message and what
// Sync has to remember of it are written in one transaction. The table is made with the first row: without Sync there
// is none. What the rows mean is in TelegramCore/Sources/TGHub/Sync/TGHubSyncStore.swift.

public final class TGHubSyncRows {
    /// Far from upstream's tables (up to 100).
    private static let table = ValueBoxTable(id: 5447, keyType: .binary, compactValuesOnCreation: false)

    private let valueBox: SqliteValueBox

    init(valueBox: SqliteValueBox) {
        self.valueBox = valueBox
    }

    private static func key(_ data: Data) -> ValueBoxKey {
        let key = ValueBoxKey(length: data.count)
        key.setData(0, value: data)
        return key
    }

    /// The first key after all that begin with `prefix`, which is not empty and does not consist of 0xff.
    private static func end(_ prefix: Data) -> ValueBoxKey {
        var bytes = [UInt8](prefix)
        while let last = bytes.last, last == 0xff {
            bytes.removeLast()
        }
        if let last = bytes.last {
            bytes[bytes.count - 1] = last + 1
        }
        return TGHubSyncRows.key(Data(bytes))
    }

    /// `key` is not empty.
    public func get(_ key: Data) -> Data? {
        return self.valueBox.get(TGHubSyncRows.table, key: TGHubSyncRows.key(key))?.makeData()
    }

    /// Neither `key` nor `value` is empty.
    public func set(_ key: Data, _ value: Data) {
        self.valueBox.set(TGHubSyncRows.table, key: TGHubSyncRows.key(key), value: MemoryBuffer(data: value))
    }

    public func remove(_ key: Data) {
        self.valueBox.remove(TGHubSyncRows.table, key: TGHubSyncRows.key(key), secure: false)
    }

    /// The rows whose keys are longer than `prefix` and begin with it, in the order of the keys; at most `limit` of
    /// them if it is not 0.
    public func rows(prefix: Data, limit: Int = 0) -> [(key: Data, value: Data)] {
        var result: [(key: Data, value: Data)] = []
        self.valueBox.range(TGHubSyncRows.table, start: TGHubSyncRows.key(prefix), end: TGHubSyncRows.end(prefix), values: { key, value in
            result.append((key: key.getData(0, length: key.length), value: value.makeData()))
            return true
        }, limit: limit)
        return result
    }

    /// The last key that begins with `prefix`.
    public func lastKey(prefix: Data) -> Data? {
        var result: Data?
        self.valueBox.range(TGHubSyncRows.table, start: TGHubSyncRows.end(prefix), end: TGHubSyncRows.key(prefix), keys: { key in
            result = key.getData(0, length: key.length)
            return false
        }, limit: 1)
        return result
    }

    public func removeAll(prefix: Data) {
        for row in self.rows(prefix: prefix) {
            self.remove(row.key)
        }
    }
}
