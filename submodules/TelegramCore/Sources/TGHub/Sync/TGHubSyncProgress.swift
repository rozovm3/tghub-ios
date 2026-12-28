import Foundation

// TGHub Sync: what a person may ask of it: when everything was the same here and on the server, and what has gone wrong
// last. It only looks at what the host does anyway (TGHubSyncHost.swift), and holds nothing but numbers: never where or
// with whom. docs/spec/sync-clients.md in the TGHub repository.

public struct TGHubSyncFault: Equatable {
    /// In words for the user. The numbers are kept on the device.
    public enum Kind: Int32, CaseIterable {
        case noNetwork = 1
        case noAnswer = 2
        case refused = 3
        case notSecure = 4
        case noRoom = 5
        case file = 6
        case other = 7
    }

    /// More exactly, only for the copy. From 100 to 599 it is the status of an answer, from `engine` on what the engine has
    /// said.
    enum Detail {
        static let none: Int32 = 0
        static let name: Int32 = 1
        static let timeout: Int32 = 2
        static let closedPort: Int32 = 3
        static let noWay: Int32 = 4
        static let brokenOff: Int32 = 5
        static let proxy: Int32 = 6
        static let handshake: Int32 = 7
        static let certificate: Int32 = 8
        static let notUnderstood: Int32 = 9
        static let fileRead: Int32 = 10
        static let fileWrite: Int32 = 11
        static let fileWrong: Int32 = 13
        static let otherServer: Int32 = 14
        static let invitation: Int32 = 15
        static let engine: Int32 = 1000
    }

    public let kind: Kind
    let detail: Int32

    init(_ kind: Kind, _ detail: Int32 = Detail.none) {
        self.kind = kind
        self.detail = detail
    }

    /// Nil: the server has answered as it should.
    init?(status: Int) {
        switch status {
        case 200 ..< 300:
            return nil
        case 502 ... 504:
            self.init(.noAnswer, Int32(clamping: status))
        case 400...:
            self.init(.refused, Int32(clamping: status))
        default:
            self.init(.other, Int32(clamping: status))
        }
    }

    /// Of a call that got no answer. `isRefused`: there is somebody, but not at this port.
    init(code: URLError.Code, isRefused: Bool, throughProxy: Bool) {
        switch code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .callIsActive:
            self.init(.noNetwork, Detail.noWay)
        case .cannotFindHost, .dnsLookupFailed:
            self.init(.noAnswer, throughProxy ? Detail.proxy : Detail.name)
        case .cannotConnectToHost:
            if throughProxy {
                self.init(.noAnswer, Detail.proxy)
            } else if isRefused {
                self.init(.refused, Detail.closedPort)
            } else {
                self.init(.noAnswer, Detail.noWay)
            }
        case .timedOut:
            self.init(.noAnswer, Detail.timeout)
        case .networkConnectionLost, .cancelled:
            self.init(.noAnswer, Detail.brokenOff)
        case .secureConnectionFailed, .appTransportSecurityRequiresSecureConnection:
            self.init(.notSecure, Detail.handshake)
        case .serverCertificateHasBadDate, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected, .clientCertificateRequired:
            self.init(.notSecure, Detail.certificate)
        case .badServerResponse, .cannotParseResponse, .cannotDecodeRawData, .cannotDecodeContentData, .zeroByteResource:
            self.init(.noAnswer, Detail.notUnderstood)
        default:
            self.init(.other)
        }
    }
}

public struct TGHubSyncFailure: Equatable {
    public let fault: TGHubSyncFault
    public let date: Int32
}

/// All times are the server's, in seconds.
struct TGHubSyncProgress: Equatable {
    /// An interruption that is over sooner is no error.
    private static let short: Int32 = 60
    /// What the engine gives a plain call, and one with records or a part of a file. The one that waits for news is in
    /// between.
    static let plainTimeout: UInt32 = 60
    static let largeTimeout: UInt32 = 300

    /// 0: never.
    private(set) var syncedAt: Int32 = 0
    private var last: TGHubSyncFailure?
    /// The connection that is interrupted now: since when, and the latest attempt.
    private var since: Int32 = 0
    private var interrupted: TGHubSyncFailure?
    /// Since when calls with records or a part of a file fail. The others may be answered all the while.
    private var largeSince: Int32?

    /// Everything new has been read, and nothing has failed since.
    private var isCurrent = false
    /// An answer is being applied, and whether it is to a call with records or a part of a file: that says nothing of what
    /// is new.
    private var isAnswered = false
    private var isLarge = false
    private var queued: UInt32 = 0

    init() {
    }

    /// From what was kept (`kept`). What does not look like it is not taken.
    init(kept data: Data) {
        let parts = (String(data: data, encoding: .utf8) ?? "").components(separatedBy: " ")
        let numbers = parts.compactMap { Int32($0) }
        guard parts.count == 4, numbers.count == 4, !numbers.contains(where: { $0 < 0 }), numbers[2] < 1_000_000 else {
            return
        }
        if numbers[1] != 0 {
            guard let kind = TGHubSyncFault.Kind(rawValue: numbers[1]) else {
                return
            }
            self.last = TGHubSyncFailure(fault: TGHubSyncFault(kind, numbers[2]), date: numbers[3])
        }
        self.syncedAt = numbers[0]
    }

    /// What survives a restart. Nil: nothing has happened yet.
    func kept(now: Int32) -> Data? {
        let failure = self.failure(now: now)
        if self.syncedAt == 0 && failure == nil {
            return nil
        }
        return Data("\(self.syncedAt) \(failure?.fault.kind.rawValue ?? 0) \(failure?.fault.detail ?? 0) \(failure?.date ?? 0)".utf8)
    }

    private func lasts(_ now: Int32) -> Bool {
        return self.interrupted != nil && now - self.since >= TGHubSyncProgress.short
    }

    /// The last error. An interruption is one once it has lasted.
    func failure(now: Int32) -> TGHubSyncFailure? {
        return self.lasts(now) ? self.interrupted : self.last
    }

    /// Whether the engine has given this to the call that waits for news.
    static func isNews(_ timeout: UInt32) -> Bool {
        return timeout > TGHubSyncProgress.plainTimeout && timeout < TGHubSyncProgress.largeTimeout
    }

    /// The server has answered as it should. Before the answer is applied; `timeout`: what the engine has given the call.
    /// `isAll`: nothing new was in it, and the engine waits for news again. It does that only once it has read everything.
    /// An answer may also say that the server cannot answer now, or bring the first part of much.
    mutating func answered(timeout: UInt32, isAll: Bool, now: Int32) {
        if self.lasts(now) {
            self.last = self.interrupted
        }
        self.interrupted = nil
        self.isAnswered = true
        self.isLarge = timeout >= TGHubSyncProgress.largeTimeout
        if self.isLarge {
            self.largeSince = nil
        }
        if TGHubSyncProgress.isNews(timeout) {
            // After an interruption only this call tells whether there are any.
            self.isCurrent = isAll
        }
    }

    /// There was no answer, or a wrong one.
    mutating func failed(_ fault: TGHubSyncFault, timeout: UInt32, now: Int32) {
        self.isCurrent = false
        self.isAnswered = false
        if self.interrupted == nil {
            self.since = now
        }
        self.interrupted = TGHubSyncFailure(fault: fault, date: now)
        if timeout >= TGHubSyncProgress.largeTimeout && self.largeSince == nil {
            self.largeSince = now
        }
        // Such a call takes long: it is an error when the next attempt has failed as well.
        let largeLasts = timeout >= TGHubSyncProgress.largeTimeout && now - (self.largeSince ?? now) >= TGHubSyncProgress.short
        if self.lasts(now) || largeLasts {
            self.last = self.interrupted
        }
    }

    /// The server has answered that it does not do what it is asked.
    mutating func refused(_ fault: TGHubSyncFault, now: Int32) {
        self.isCurrent = false
        self.isAnswered = false
        self.error(fault, now: now)
    }

    /// An error at once, which says nothing of the server.
    mutating func error(_ fault: TGHubSyncFault, now: Int32) {
        self.last = TGHubSyncFailure(fault: fault, date: now)
    }

    /// The engine looks for everything new: until it says that this is all, or waits for news again, there may be more.
    mutating func asksAnew() {
        self.isCurrent = false
    }

    /// The application was in the background, where nobody has tried: that does not make an interruption last.
    mutating func goesOn() {
        self.interrupted = nil
        self.largeSince = nil
    }

    /// The engine has read everything.
    mutating func synced() {
        self.isCurrent = true
    }

    /// What came is applied, and so many records wait to be sent; `hasMore`: there are some the engine has not been told of.
    mutating func saved(queued: UInt32, hasMore: Bool, now: Int32) {
        let isSent = self.queued > 0 && queued == 0
        self.queued = queued
        if self.isAnswered && self.isCurrent && queued == 0 && !hasMore && (!self.isLarge || isSent) {
            // Also back, if the clock was ahead before.
            self.syncedAt = now
        }
        self.isAnswered = false
    }
}
