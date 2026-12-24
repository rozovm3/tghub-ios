import Foundation

// TGHub Sync: the encoding between the application and the core, a small strict subset of deterministic CBOR (the core's
// docs/engine.md): a structure is an array of its fields, a variant an array of its number and value, nothing is null.
// There is one encoding of every value: the reader takes the shortest heads only and nothing after the end.

enum TGHubSyncCodingError: Error {
    case malformed
}

protocol TGHubSyncCodable {
    init(from reader: TGHubSyncReader) throws
    func write(to writer: TGHubSyncWriter)
}

final class TGHubSyncWriter {
    private(set) var data = Data()

    private func head(_ major: UInt8, _ value: UInt64) {
        let type = major << 5
        if value < 24 {
            self.data.append(type | UInt8(value))
        } else if value <= 0xff {
            self.data.append(type | 24)
            self.data.append(UInt8(value))
        } else {
            let size: Int
            if value <= 0xffff {
                self.data.append(type | 25)
                size = 2
            } else if value <= 0xffff_ffff {
                self.data.append(type | 26)
                size = 4
            } else {
                self.data.append(type | 27)
                size = 8
            }
            for index in 0 ..< size {
                let shift = UInt64((size - 1 - index) * 8)
                self.data.append(UInt8((value >> shift) & 0xff))
            }
        }
    }

    func uint(_ value: UInt64) {
        self.head(0, value)
    }

    func uint(_ value: UInt32) {
        self.head(0, UInt64(value))
    }

    func bool(_ value: Bool) {
        self.head(0, value ? 1 : 0)
    }

    func bytes(_ value: Data) {
        self.head(2, UInt64(value.count))
        self.data.append(value)
    }

    func text(_ value: String) {
        let utf8 = Data(value.utf8)
        self.head(3, UInt64(utf8.count))
        self.data.append(utf8)
    }

    func array(_ count: Int) {
        self.head(4, UInt64(count))
    }

    func null() {
        self.data.append(0xf6)
    }

    /// `()`.
    func nothing() {
        self.array(0)
    }

    /// The beginning of a variant: its value follows.
    func variant(_ number: UInt64) {
        self.array(2)
        self.uint(number)
    }

    func value<T: TGHubSyncCodable>(_ value: T) {
        value.write(to: self)
    }

    func list<T: TGHubSyncCodable>(_ values: [T]) {
        self.array(values.count)
        for value in values {
            value.write(to: self)
        }
    }

    func optional<T: TGHubSyncCodable>(_ value: T?) {
        if let value {
            value.write(to: self)
        } else {
            self.null()
        }
    }

    func optionalUInt(_ value: UInt64?) {
        if let value {
            self.uint(value)
        } else {
            self.null()
        }
    }

    func optionalUInt(_ value: UInt32?) {
        if let value {
            self.uint(value)
        } else {
            self.null()
        }
    }

    func optionalText(_ value: String?) {
        if let value {
            self.text(value)
        } else {
            self.null()
        }
    }

    func optionalBytes(_ value: Data?) {
        if let value {
            self.bytes(value)
        } else {
            self.null()
        }
    }
}

final class TGHubSyncReader {
    /// How deep `skip` goes: no value of the core is nested nearly as much.
    private static let maxDepth = 64

    private let bytes: [UInt8]
    private var offset = 0

    init(_ data: Data) {
        self.bytes = [UInt8](data)
    }

    private func next() throws -> UInt8 {
        if self.offset >= self.bytes.count {
            throw TGHubSyncCodingError.malformed
        }
        let byte = self.bytes[self.offset]
        self.offset += 1
        return byte
    }

    /// The major type and the argument of the next value.
    private func head() throws -> (major: UInt8, value: UInt64) {
        let first = try self.next()
        let major = first >> 5
        let info = first & 0x1f
        if info < 24 {
            return (major, UInt64(info))
        }
        let size: Int
        let minimum: UInt64
        switch info {
        case 24:
            size = 1
            minimum = 24
        case 25:
            size = 2
            minimum = 0x100
        case 26:
            size = 4
            minimum = 0x1_0000
        case 27:
            size = 8
            minimum = 0x1_0000_0000
        default:
            throw TGHubSyncCodingError.malformed
        }
        var value: UInt64 = 0
        for _ in 0 ..< size {
            let byte = try self.next()
            value = (value << 8) | UInt64(byte)
        }
        if value < minimum {
            throw TGHubSyncCodingError.malformed
        }
        return (major, value)
    }

    private func head(_ expected: UInt8) throws -> UInt64 {
        let head = try self.head()
        if head.major != expected {
            throw TGHubSyncCodingError.malformed
        }
        return head.value
    }

    private func slice(_ count: UInt64) throws -> ArraySlice<UInt8> {
        if count > UInt64(self.bytes.count - self.offset) {
            throw TGHubSyncCodingError.malformed
        }
        let end = self.offset + Int(count)
        let result = self.bytes[self.offset ..< end]
        self.offset = end
        return result
    }

    func uint() throws -> UInt64 {
        return try self.head(0)
    }

    func uint32() throws -> UInt32 {
        guard let value = UInt32(exactly: try self.head(0)) else {
            throw TGHubSyncCodingError.malformed
        }
        return value
    }

    func bool() throws -> Bool {
        switch try self.head(0) {
        case 0:
            return false
        case 1:
            return true
        default:
            throw TGHubSyncCodingError.malformed
        }
    }

    func byteString() throws -> Data {
        return Data(try self.slice(try self.head(2)))
    }

    func byteString(count: Int) throws -> Data {
        let result = try self.byteString()
        if result.count != count {
            throw TGHubSyncCodingError.malformed
        }
        return result
    }

    func text() throws -> String {
        let slice = try self.slice(try self.head(3))
        // Decoding repairs what is not UTF-8: then the bytes differ.
        let result = String(decoding: slice, as: UTF8.self)
        if !result.utf8.elementsEqual(slice) {
            throw TGHubSyncCodingError.malformed
        }
        return result
    }

    /// The number of elements that follow.
    func array() throws -> Int {
        let count = try self.head(4)
        // Every element takes a byte at least.
        if count > UInt64(self.bytes.count - self.offset) {
            throw TGHubSyncCodingError.malformed
        }
        return Int(count)
    }

    /// The beginning of a structure of so many fields.
    func structure(_ count: Int) throws {
        if try self.array() != count {
            throw TGHubSyncCodingError.malformed
        }
    }

    /// The number of a variant: its value follows.
    func variant() throws -> UInt64 {
        try self.structure(2)
        return try self.uint()
    }

    func nothing() throws {
        try self.structure(0)
    }

    /// Whether the next value is null, which is then passed.
    func null() throws -> Bool {
        if self.offset >= self.bytes.count {
            throw TGHubSyncCodingError.malformed
        }
        if self.bytes[self.offset] == 0xf6 {
            self.offset += 1
            return true
        }
        return false
    }

    func value<T: TGHubSyncCodable>(_ type: T.Type) throws -> T {
        return try T(from: self)
    }

    func list<T: TGHubSyncCodable>(_ type: T.Type) throws -> [T] {
        let count = try self.array()
        var result: [T] = []
        for _ in 0 ..< count {
            result.append(try T(from: self))
        }
        return result
    }

    func optional<T: TGHubSyncCodable>(_ type: T.Type) throws -> T? {
        if try self.null() {
            return nil
        }
        return try T(from: self)
    }

    func optionalUInt() throws -> UInt64? {
        if try self.null() {
            return nil
        }
        return try self.uint()
    }

    func optionalUInt32() throws -> UInt32? {
        if try self.null() {
            return nil
        }
        return try self.uint32()
    }

    func optionalText() throws -> String? {
        if try self.null() {
            return nil
        }
        return try self.text()
    }

    func optionalBytes() throws -> Data? {
        if try self.null() {
            return nil
        }
        return try self.byteString()
    }

    /// Passes over a value nobody here needs.
    func skip(depth: Int = 0) throws {
        if depth > TGHubSyncReader.maxDepth {
            throw TGHubSyncCodingError.malformed
        }
        if try self.null() {
            return
        }
        let head = try self.head()
        switch head.major {
        case 0:
            break
        case 2, 3:
            let _ = try self.slice(head.value)
        case 4:
            if head.value > UInt64(self.bytes.count - self.offset) {
                throw TGHubSyncCodingError.malformed
            }
            for _ in 0 ..< Int(head.value) {
                try self.skip(depth: depth + 1)
            }
        default:
            throw TGHubSyncCodingError.malformed
        }
    }

    /// Nothing may follow the last value.
    func finish() throws {
        if self.offset != self.bytes.count {
            throw TGHubSyncCodingError.malformed
        }
    }
}

extension TGHubSyncCodable {
    func tghubSyncEncoded() -> Data {
        let writer = TGHubSyncWriter()
        self.write(to: writer)
        return writer.data
    }

    static func tghubSyncDecoded(_ data: Data) throws -> Self {
        let reader = TGHubSyncReader(data)
        let result = try Self(from: reader)
        try reader.finish()
        return result
    }
}

/// Byte by byte, as the core orders names: Swift's own order of strings is another one.
func tghubSyncPrecedes(_ lhs: String, _ rhs: String) -> Bool {
    return lhs.utf8.lexicographicallyPrecedes(rhs.utf8)
}
