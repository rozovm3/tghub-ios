import Foundation

// TGHub Sync: what the Sync screen and "Diagnostics" show, and the copy of it (docs/spec/sync-clients.md in the TGHub
// repository). The copy is put together from the facts below, and they have room only for numbers, switches and names of
// this code: an address, a key, a name, an ID or a text has no field here. Nothing is taken from a log, and nothing is
// sent anywhere.

/// A new field must not be able to hold anything of a person or a server.
public struct TGHubSyncFacts: Equatable {
    /// Now, by the clock the other times are by.
    public internal(set) var now: Int32 = 0
    public internal(set) var status: TGHubSyncState.Status = .syncing
    public internal(set) var stop: TGHubSyncStopReason?
    /// What is saved of the connection cannot be read now.
    public internal(set) var cannotOpen: Bool = false
    /// When everything was the same here and on the server; 0: never.
    public internal(set) var syncedAt: Int32 = 0
    /// Records that wait to be sent.
    public internal(set) var records: Int = 0
    /// Files that wait.
    public internal(set) var uploads: Int = 0
    public internal(set) var downloads: Int = 0
    /// In bytes, on the server. Nil until it has answered.
    public internal(set) var media: Int64?
    public internal(set) var texts: Int64?
    /// Of everything this person has there if there is a limit, else of this account.
    public internal(set) var used: Int64?
    public internal(set) var limit: Int64?
    public internal(set) var devices: Int = 0
    /// The next three are the user's, not only what they are at first.
    public internal(set) var hasSettings: Bool = true
    public internal(set) var uploadsMedia: Bool = true
    public internal(set) var wifiOnly: Bool = true
    public internal(set) var downloadsMedia: Bool = true
    public internal(set) var failure: TGHubSyncFailure?
    /// The kinds of the notices that are shown.
    public internal(set) var notices: [TGHubSyncNotice.Kind] = []

    init() {
    }
}

/// Of the core TGHub was built with.
public var tghubSyncCoreVersion: String {
    return TGHubSyncEngine.coreVersion
}

/// Nil if it is none: at most three short numbers, so neither an address nor an ID.
func tghubSyncOnlyVersion(_ value: String) -> String? {
    guard let range = value.range(of: "\\A(iOS )?[0-9]{1,4}(\\.[0-9]{1,4}){0,2}(-[a-z0-9]{1,12})?\\z", options: .regularExpression), range == value.startIndex ..< value.endIndex else {
        return nil
    }
    return value
}

/// The user's time zone would say where they are.
private func tghubSyncUtc(_ date: Int32) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyy-MM-dd HH:mm"
    return formatter.string(from: Date(timeIntervalSince1970: Double(date))) + " UTC"
}

/// Always in English: for whoever reads the copy.
private func tghubSyncDetail(_ detail: Int32) -> String? {
    if detail >= TGHubSyncFault.Detail.engine {
        return "code \(detail - TGHubSyncFault.Detail.engine)"
    }
    if detail >= 100 {
        return "HTTP \(detail)"
    }
    switch detail {
    case TGHubSyncFault.Detail.none:
        return nil
    case TGHubSyncFault.Detail.name:
        return "name"
    case TGHubSyncFault.Detail.timeout:
        return "timeout"
    case TGHubSyncFault.Detail.closedPort:
        return "refused"
    case TGHubSyncFault.Detail.noWay:
        return "unreachable"
    case TGHubSyncFault.Detail.brokenOff:
        return "interrupted"
    case TGHubSyncFault.Detail.proxy:
        return "proxy"
    case TGHubSyncFault.Detail.handshake:
        return "handshake"
    case TGHubSyncFault.Detail.certificate:
        return "certificate"
    case TGHubSyncFault.Detail.notUnderstood:
        return "malformed answer"
    case TGHubSyncFault.Detail.fileRead:
        return "file not read"
    case TGHubSyncFault.Detail.fileWrite:
        return "file not written"
    case TGHubSyncFault.Detail.fileWrong:
        return "file is another one"
    case TGHubSyncFault.Detail.otherServer:
        return "another server or version"
    case TGHubSyncFault.Detail.invitation:
        return "invitation"
    default:
        return "\(detail)"
    }
}

/// `app`, `core` and `system` are versions; what does not look like one is left out. `size`: a number of bytes in words.
public func tghubSyncDiagnosticsText(_ facts: TGHubSyncFacts, app: String, core: String, system: String, strings: TGHubStrings, size: (Int64) -> String) -> String {
    var lines = ["TGHub Sync"]
    func add(_ name: String, _ value: String?) {
        if let value {
            lines.append("\(name): \(value)")
        }
    }
    add(strings.syncAppVersion, tghubSyncOnlyVersion(app))
    add(strings.syncCoreVersion, tghubSyncOnlyVersion(core))
    add(strings.syncSystem, tghubSyncOnlyVersion(system))
    add(strings.syncNow, tghubSyncUtc(facts.now))
    var status = strings.syncStatusTitle(facts.status)
    if let stop = facts.stop {
        status += " (\(stop.rawValue))"
    } else if facts.cannotOpen {
        status += " (not opened)"
    }
    add(strings.syncStatus, status)
    add(strings.syncLast, facts.syncedAt == 0 ? strings.syncNever : tghubSyncUtc(facts.syncedAt))
    add(strings.syncWaitUpload, strings.syncRecordsAndFiles(facts.records, facts.uploads))
    add(strings.syncWaitDownload, strings.syncFiles(facts.downloads))
    add(strings.syncServerMedia, facts.media.map(size))
    add(strings.syncServerTexts, facts.texts.map(size))
    add(strings.syncUsed, facts.used.map { strings.syncUsedOf(size($0), facts.limit.map(size)) })
    add(strings.syncDevices, "\(facts.devices)")
    if facts.hasSettings {
        add(strings.syncUploadMedia, strings.syncOnOff(facts.uploadsMedia))
        add(strings.syncWifiOnly, strings.syncOnOff(facts.wifiOnly))
        add(strings.syncDownloadMedia, strings.syncOnOff(facts.downloadsMedia))
    }
    if let failure = facts.failure {
        let detail = tghubSyncDetail(failure.fault.detail).map { " (\($0))" } ?? ""
        add(strings.syncLastError, strings.syncFault(failure.fault.kind) + detail + ", " + tghubSyncUtc(failure.date))
    } else {
        add(strings.syncLastError, strings.syncNoError)
    }
    if !facts.notices.isEmpty {
        var names: [String] = []
        for notice in facts.notices where !names.contains(notice.rawValue) {
            names.append(notice.rawValue)
        }
        add(strings.syncWarnings, names.sorted().joined(separator: ", "))
    }
    return lines.joined(separator: "\n")
}
