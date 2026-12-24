import Foundation

// TGHub Sync: the link a server's owner gives out: tghub-sync://join?h=…&id=…&t=… for a first device, and
// tghub-sync://server?h=…&id=… without a token. Reading one does nothing by itself.

public struct TGHubSyncInvitation: Equatable {
    /// The server's name, with a port if it has one.
    public let host: String
    /// The server's key: whoever answers at this address without it is refused.
    public let serverKey: Data
    /// Good for one new space.
    public let token: Data?

    public static func isInvitation(_ value: String) -> Bool {
        return value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("tghub-sync://")
    }

    /// Whether a first device can be connected with it: it has a token, or this person already has an account of theirs
    /// on this server.
    public var canCreate: Bool {
        if self.token != nil {
            return true
        }
        if case .found = TGHubSyncKeychain.read(TGHubSyncKeychain.memberName(serverKey: self.serverKey)) {
            return true
        }
        return false
    }

    init(host: String, serverKey: Data) {
        self.host = host
        self.serverKey = serverKey
        self.token = nil
    }

    public init?(_ value: String) {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let scheme = "tghub-sync://"
        guard value.count <= 1024, value.lowercased().hasPrefix(scheme) else {
            return nil
        }
        let rest = value.dropFirst(scheme.count)
        guard let mark = rest.firstIndex(of: "?") else {
            return nil
        }
        var action = String(rest[..<mark]).lowercased()
        if action.hasSuffix("/") {
            action.removeLast()
        }
        guard action == "join" || action == "server" else {
            return nil
        }
        var fields: [String: String] = [:]
        for part in rest[rest.index(after: mark)...].split(separator: "&") {
            let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else {
                continue
            }
            let name = String(pair[0])
            guard name == "h" || name == "id" || name == "t" else {
                continue
            }
            if fields[name] != nil {
                return nil
            }
            fields[name] = String(pair[1]).removingPercentEncoding ?? ""
        }
        guard let host = fields["h"]?.lowercased(), tghubSyncServerUrl(host: host) != nil, let serverKey = fields["id"].flatMap({ TGHubSyncInvitation.bytes($0, count: 32) }) else {
            return nil
        }
        if action == "join" {
            guard let token = fields["t"].flatMap({ TGHubSyncInvitation.bytes($0, count: 16) }) else {
                return nil
            }
            self.token = token
        } else {
            self.token = nil
        }
        self.host = host
        self.serverKey = serverKey
    }

    /// Base64url without padding, of exactly this many bytes.
    private static func bytes(_ value: String, count: Int) -> Data? {
        if value.utf8.count != (count * 8 + 5) / 6 {
            return nil
        }
        for byte in value.utf8 {
            switch byte {
            case 0x30 ... 0x39, 0x41 ... 0x5a, 0x61 ... 0x7a, 0x2d, 0x5f:
                break
            default:
                return nil
            }
        }
        var base64 = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.utf8.count % 4 != 0 {
            base64 += "="
        }
        guard let data = Data(base64Encoded: base64), data.count == count else {
            return nil
        }
        return data
    }
}

/// Where the engine's requests go. Nil unless `host` is a plain name or address with perhaps a port: nothing in it can
/// change the rest of the address. Without encryption only to this very device.
func tghubSyncServerUrl(host: String) -> URL? {
    if host.isEmpty || host.utf8.count > 255 {
        return nil
    }
    for byte in host.utf8 {
        switch byte {
        case 0x30 ... 0x39, 0x61 ... 0x7a, 0x2d, 0x2e, 0x3a, 0x5b, 0x5d:
            break
        default:
            return nil
        }
    }
    let name = host.hasPrefix("[") ? host : String(host.prefix(while: { $0 != ":" }))
    let scheme = name == "127.0.0.1" || name == "localhost" ? "http" : "https"
    guard let components = URLComponents(string: "\(scheme)://\(host)/v1"), let parsed = components.host, !parsed.isEmpty, components.user == nil, components.password == nil, components.path == "/v1" else {
        return nil
    }
    return components.url
}

/// Whether a server is on this device or in a network of the user's own, as far as its address tells.
func tghubSyncIsLocal(host: String) -> Bool {
    var name = host.lowercased()
    if name.hasPrefix("[") {
        name = String(name.dropFirst().prefix(while: { $0 != "]" }))
    } else if let colon = name.firstIndex(of: ":") {
        name = String(name[..<colon])
    }
    while name.hasSuffix(".") {
        name.removeLast()
    }
    var bytes = [UInt8](repeating: 0, count: 16)
    if inet_pton(AF_INET6, name, &bytes) == 1 {
        if bytes[0 ..< 10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xff && bytes[11] == 0xff {
            // An address of the older kind in the form of the newer one.
            return tghubSyncIsLocal(bytes[12], bytes[13])
        }
        if bytes[0 ..< 15].allSatisfy({ $0 == 0 }) {
            return bytes[15] <= 1
        }
        return bytes[0] & 0xfe == 0xfc || (bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80)
    }
    // Also reads the short and the numeric forms, as the system does when it connects.
    var address = in_addr()
    if inet_aton(name, &address) != 0 {
        let value = UInt32(bigEndian: address.s_addr)
        return tghubSyncIsLocal(UInt8(truncatingIfNeeded: value >> 24), UInt8(truncatingIfNeeded: value >> 16))
    }
    if !name.contains(".") {
        return true
    }
    return [".localhost", ".local", ".lan", ".internal", ".home.arpa"].contains(where: { name.hasSuffix($0) })
}

/// The first two numbers of an address.
private func tghubSyncIsLocal(_ first: UInt8, _ second: UInt8) -> Bool {
    switch first {
    case 0, 10, 127:
        return true
    case 100:
        return second & 0xc0 == 64
    case 169:
        return second == 254
    case 172:
        return second & 0xf0 == 16
    case 192:
        return second == 168
    default:
        return false
    }
}

/// The address to use from now on when the server says that it has moved; nil if it is not to be followed: only with
/// encryption, and neither from outside into the user's own network nor the other way.
func tghubSyncMovedHost(from host: String, to other: String) -> String? {
    let other = other.lowercased()
    guard let url = tghubSyncServerUrl(host: other), url.scheme == "https", tghubSyncIsLocal(host: host) == tghubSyncIsLocal(host: other) else {
        return nil
    }
    return other
}

/// Telegram's servers mark no such link in a message, so it is found here for a press on it to work.
public func tghubSyncLinkEntities(_ text: String, entities: [MessageTextEntity]?) -> [MessageTextEntity]? {
    let scheme = "tghub-sync://"
    guard text.contains(scheme) else {
        return entities
    }
    let string = text as NSString
    var result = entities ?? []
    var position = 0
    while position < string.length {
        let start = string.range(of: scheme, options: [], range: NSRange(location: position, length: string.length - position))
        if start.location == NSNotFound {
            break
        }
        var end = start.location + start.length
        while end < string.length {
            let unit = string.character(at: end)
            // A space, a line break or anything that is no part of an address ends it.
            guard unit > 0x20, unit < 0x7f, unit != 0x22, unit != 0x3c, unit != 0x3e, unit != 0x60 else {
                break
            }
            end += 1
        }
        // The end of a sentence is not a part of the link.
        while end > start.location + start.length, [0x21, 0x29, 0x2c, 0x2e, 0x3a, 0x3b, 0x3f].contains(string.character(at: end - 1)) {
            end -= 1
        }
        let range = start.location ..< end
        if !result.contains(where: { $0.range.overlaps(range) }) {
            result.append(MessageTextEntity(range: range, type: .Url))
        }
        position = end
    }
    return result
}
