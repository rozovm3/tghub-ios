#if DEBUG

import Foundation

// TGHub Sync: the check of "Last synced", the last error and the copy of the diagnostics in a debug build
// (TGHubSyncProgress.swift, TGHubSyncDiagnostics.swift).

/// What does not agree, by name. Empty: all is well.
func tghubSyncProgressSelfTest() -> [String] {
    var test = TGHubSyncProgressSelfTest()
    test.checkSynced()
    test.checkInterruptions()
    test.checkKept()
    test.checkFaults()
    test.checkVersions()
    test.checkCopy()
    test.checkUploadRow()
    return test.failures
}

private struct TGHubSyncProgressSelfTest {
    private(set) var failures: [String] = []

    /// What the engine gives its calls.
    private let plain: UInt32 = 60
    private let listens: UInt32 = 110
    private let large: UInt32 = 300

    private mutating func check(_ name: String, _ value: Bool) {
        if !value {
            self.failures.append("progress: \(name)")
        }
    }

    private func answer(_ progress: inout TGHubSyncProgress, _ timeout: UInt32, synced: Bool = false, isAll: Bool = true, queued: UInt32 = 0, hasMore: Bool = false, _ now: Int32) {
        progress.answered(timeout: timeout, isAll: isAll, now: now)
        if synced {
            progress.synced()
        }
        progress.saved(queued: queued, hasMore: hasMore, now: now)
    }

    // MARK: - Last synced

    mutating func checkSynced() {
        var progress = TGHubSyncProgress()
        self.answer(&progress, self.plain, 100)
        self.check("a greeting says nothing", progress.syncedAt == 0)
        self.answer(&progress, self.plain, synced: true, hasMore: true, 101)
        self.check("something the engine does not know", progress.syncedAt == 0)
        self.answer(&progress, self.plain, synced: true, 102)
        self.check("all is read", progress.syncedAt == 102)
        progress.saved(queued: 0, hasMore: false, now: 150)
        self.check("only a change here", progress.syncedAt == 102)
        self.answer(&progress, self.listens, 160)
        self.check("nothing new", progress.syncedAt == 160)

        self.answer(&progress, self.plain, queued: 3, 170)
        self.answer(&progress, self.large, queued: 1, 180)
        self.check("records wait", progress.syncedAt == 160)
        self.answer(&progress, self.large, 190)
        self.check("the last record is taken", progress.syncedAt == 190)
        self.answer(&progress, self.large, 200)
        self.check("a part of a file", progress.syncedAt == 190)

        progress.asksAnew()
        self.answer(&progress, self.plain, 210)
        self.check("not all has come yet", progress.syncedAt == 190)
        self.answer(&progress, self.plain, synced: true, 211)
        self.check("all has come", progress.syncedAt == 211)
        self.answer(&progress, self.plain, 50)
        self.check("the clock was ahead", progress.syncedAt == 50)

        self.answer(&progress, self.listens, isAll: false, 60)
        self.answer(&progress, self.plain, 61)
        self.check("the first part of much, or no real answer", progress.syncedAt == 50)
        self.answer(&progress, self.listens, 70)
        self.check("nothing new any more", progress.syncedAt == 70)

        // While a device is being connected, the host counts the calls that wait for it as plain.
        var pairing = TGHubSyncProgress()
        self.answer(&pairing, TGHubSyncProgress.plainTimeout, 100)
        self.check("waits for a device", pairing.syncedAt == 0)
    }

    // MARK: - The last error

    mutating func checkInterruptions() {
        let noNetwork = TGHubSyncFault(.noNetwork, TGHubSyncFault.Detail.name)
        let silent = TGHubSyncFault(.noAnswer, TGHubSyncFault.Detail.timeout)
        let refused = TGHubSyncFault(.refused, TGHubSyncFault.Detail.closedPort)
        var progress = TGHubSyncProgress()
        self.answer(&progress, self.plain, synced: true, 100)
        progress.failed(noNetwork, timeout: self.plain, now: 200)
        progress.saved(queued: 0, hasMore: false, now: 200)
        self.check("only an attempt", progress.syncedAt == 100 && progress.failure(now: 230) == nil)
        progress.failed(noNetwork, timeout: self.plain, now: 240)
        self.answer(&progress, self.plain, 259)
        self.check("a short one", progress.failure(now: 9999) == nil && progress.syncedAt == 100)
        self.answer(&progress, self.listens, 260)
        self.check("after it", progress.syncedAt == 260)

        progress.failed(noNetwork, timeout: self.plain, now: 300)
        self.check("it lasts", progress.failure(now: 360) == TGHubSyncFailure(fault: noNetwork, date: 300))
        progress.failed(silent, timeout: self.plain, now: 400)
        self.check("the latest attempt", progress.failure(now: 400) == TGHubSyncFailure(fault: silent, date: 400))
        self.answer(&progress, self.plain, synced: true, 500)
        self.check("a sync does not erase it", progress.failure(now: 600) == TGHubSyncFailure(fault: silent, date: 400) && progress.syncedAt == 500)
        progress.failed(refused, timeout: self.plain, now: 700)
        self.answer(&progress, self.plain, 800)
        self.check("over, but it had lasted", progress.failure(now: 800) == TGHubSyncFailure(fault: refused, date: 700))
        progress.failed(silent, timeout: self.plain, now: 900)
        progress.goesOn()
        progress.failed(silent, timeout: self.plain, now: 5000)
        self.check("not while nobody tries", progress.failure(now: 5001) == TGHubSyncFailure(fault: refused, date: 700))

        var files = TGHubSyncProgress()
        files.failed(refused, timeout: self.large, now: 100)
        self.answer(&files, self.listens, 130)
        self.check("one part of a file", files.failure(now: 9999) == nil)
        files.failed(silent, timeout: self.large, now: 160)
        self.answer(&files, self.listens, 170)
        self.check("only files fail", files.failure(now: 170) == TGHubSyncFailure(fault: silent, date: 160))
        self.answer(&files, self.large, 180)
        files.failed(refused, timeout: self.large, now: 200)
        self.answer(&files, self.listens, 210)
        self.check("they went on meanwhile", files.failure(now: 9999) == TGHubSyncFailure(fault: silent, date: 160))

        var full = TGHubSyncProgress()
        self.answer(&full, self.listens, synced: true, 100)
        let noRoom = TGHubSyncFault(.noRoom, TGHubSyncFault.Detail.engine + 1)
        full.answered(timeout: self.listens, isAll: true, now: 200)
        full.refused(noRoom, now: 200)
        full.saved(queued: 0, hasMore: false, now: 200)
        self.check("no room", full.syncedAt == 100 && full.failure(now: 200) == TGHubSyncFailure(fault: noRoom, date: 200))
        let file = TGHubSyncFault(.file, TGHubSyncFault.Detail.fileRead)
        full.error(file, now: 210)
        self.check("a file, at once", full.failure(now: 210) == TGHubSyncFailure(fault: file, date: 210))
    }

    mutating func checkKept() {
        var progress = TGHubSyncProgress()
        self.check("nothing to keep", progress.kept(now: 100) == nil)
        self.answer(&progress, self.plain, synced: true, 100)
        progress.error(TGHubSyncFault(.file, TGHubSyncFault.Detail.fileWrite), now: 90)
        self.check("kept", progress.kept(now: 200) == Data("100 6 11 90".utf8))
        var again = TGHubSyncProgress(kept: Data("100 6 11 90".utf8))
        self.check("read again", again.syncedAt == 100 && again.failure(now: 200) == progress.failure(now: 200))
        self.answer(&again, self.plain, 200)
        self.check("nothing is known yet", again.syncedAt == 100)
        for bad in ["", "1", "1 2 3", "1 2 3 4 5", "a 0 0 0", "-1 0 0 0", "1 8 0 0", "1 -1 0 0", "1 1 1000000 0", "99999999999 0 0 0", "1  0 0"] {
            self.check("not taken: \(bad)", TGHubSyncProgress(kept: Data(bad.utf8)) == TGHubSyncProgress())
        }
        self.check("without an error", TGHubSyncProgress(kept: Data("7 0 0 0".utf8)).syncedAt == 7)
    }

    mutating func checkFaults() {
        self.check("good", TGHubSyncFault(status: 200) == nil && TGHubSyncFault(status: 204) == nil)
        self.check("status", TGHubSyncFault(status: 503) == TGHubSyncFault(.noAnswer, 503) && TGHubSyncFault(status: 403) == TGHubSyncFault(.refused, 403) && TGHubSyncFault(status: 500) == TGHubSyncFault(.refused, 500) && TGHubSyncFault(status: 302) == TGHubSyncFault(.other, 302))
        let kind: (URLError.Code, Bool, Bool) -> TGHubSyncFault.Kind = { code, isRefused, throughProxy in
            return TGHubSyncFault(code: code, isRefused: isRefused, throughProxy: throughProxy).kind
        }
        self.check("no network", kind(.notConnectedToInternet, false, false) == .noNetwork)
        self.check("nobody there", kind(.cannotConnectToHost, false, false) == .noAnswer && kind(.timedOut, false, false) == .noAnswer)
        self.check("closed port", kind(.cannotConnectToHost, true, false) == .refused)
        self.check("the proxy's port", kind(.cannotConnectToHost, true, true) == .noAnswer)
        self.check("certificate", kind(.serverCertificateUntrusted, false, false) == .notSecure && kind(.secureConnectionFailed, false, false) == .notSecure)
        self.check("other", kind(.unsupportedURL, false, false) == .other)
        self.check("warnings", TGHubSyncFault(TGHubSyncWarning.noRoom(.user)) == TGHubSyncFault(.noRoom, 1001) && TGHubSyncFault(TGHubSyncWarning.server)?.kind == .notSecure && TGHubSyncFault(TGHubSyncWarning.clock) == nil)
    }

    // MARK: - The copy

    mutating func checkVersions() {
        for good in ["13.5", "0.1.0", "iOS 27.3", "iOS 15.0.1", "1.2.3-beta1"] {
            self.check("version: \(good)", tghubSyncOnlyVersion(good) == good)
        }
        for bad in ["", "sync.example.org", "example.org:8443", "203.0.113.7:8443", "203.0.113.7", "[2001:db8::1]", "https://example.org/x", "Maria Petrova", "@maria", "Maria", "13.5 Maria", "13.5\nexample.org", "13.5\n", "iOS Maria", "00112233445566778899aabbccddeeff", "5000000042"] {
            self.check("no version: \(bad)", tghubSyncOnlyVersion(bad) == nil)
        }
    }

    mutating func checkCopy() {
        let strings = TGHubStrings(languageCode: "en")
        let copy: (TGHubSyncFacts, String) -> [String] = { facts, app in
            return tghubSyncDiagnosticsText(facts, app: app, core: "0.1.0", system: "iOS 27.3", strings: strings, size: { "\($0)b" }).components(separatedBy: "\n")
        }
        var facts = TGHubSyncFacts()
        facts.now = 1_000_000_000
        facts.uploadsMedia = false
        self.check("empty copy", copy(facts, "13.5") == [
            "TGHub Sync",
            "TGHub version: 13.5",
            "Sync core version: 0.1.0",
            "System: iOS 27.3",
            "Time: 2001-09-09 01:46 UTC",
            "Status: Syncing…",
            "Last synced: never",
            "Waiting to upload: 0 records, 0 files",
            "Waiting to download: 0 files",
            "Devices: 0",
            "Upload Media: off",
            "Wi-Fi Only: on",
            "Download Photos and Voice Messages Automatically: on",
            "Last error: none"
        ])

        facts.hasSettings = false
        self.check("no settings that nobody has read", !copy(facts, "13.5").contains(where: { $0.hasPrefix("Wi-Fi Only") }))
        facts.hasSettings = true

        facts.status = .stopped
        facts.stop = .fork
        facts.syncedAt = 999_999_000
        facts.records = 1
        facts.uploads = 1
        facts.downloads = 12
        facts.media = 5
        facts.texts = 6
        facts.used = 11
        facts.limit = 100
        facts.devices = 2
        facts.uploadsMedia = true
        facts.failure = TGHubSyncFailure(fault: TGHubSyncFault(.noAnswer, 503), date: 999_999_940)
        facts.notices = [.silent, .noRoom, .silent]
        self.check("whole copy", copy(facts, "sync.example.org") == [
            "TGHub Sync",
            "Sync core version: 0.1.0",
            "System: iOS 27.3",
            "Time: 2001-09-09 01:46 UTC",
            "Status: Stopped (fork)",
            "Last synced: 2001-09-09 01:30 UTC",
            "Waiting to upload: 1 record, 1 file",
            "Waiting to download: 12 files",
            "Media on the server: 5b",
            "Texts on the server: 6b",
            "Used on the Server: 11b of 100b",
            "Devices: 2",
            "Upload Media: on",
            "Wi-Fi Only: on",
            "Download Photos and Voice Messages Automatically: on",
            "Last error: the server does not respond (HTTP 503), 2001-09-09 01:45 UTC",
            "Warnings: noRoom, silent"
        ])
    }

    /// A row of the core, as it saves the files that wait: the scope, the target, the size and the SHA-256.
    mutating func checkUploadRow() {
        let target = TGHubSyncTarget.copy(TGHubSyncMessageKey(peer: TGHubSyncPeer(kind: .channel, id: 1_234_567_890), date: 1_700_000_000, id: 70001))
        let writer = TGHubSyncWriter()
        writer.array(4)
        writer.uint(UInt64(0))
        writer.value(target)
        writer.uint(UInt64(1024))
        writer.bytes(Data(repeating: 9, count: 32))
        self.check("a file that waits", tghubSyncUploadTarget(Data([0]) + writer.data) == target)
        self.check("another row", tghubSyncUploadTarget(Data([0, 0x80])) == nil && tghubSyncUploadTarget(Data()) == nil)
    }
}

#endif
