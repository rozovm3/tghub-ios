import Foundation
import Postbox
import SwiftSignalKit

// TGHub Sync: the owner of one account's engine, on a queue of its own. Every command goes through `calls`, one at a
// time, and each output is dealt with in the order the engine needs: what it tells and what it wants saved go into one
// transaction, and only then do its tasks start. Nothing here runs, and nothing is saved, until the user has opened an
// invitation.

final class TGHubSyncHost {
    private enum Phase {
        /// What is saved has not been read yet, or the Keychain cannot be read now.
        case loading
        case off
        case joining
        case open
    }

    private struct Call {
        var commands: [Data]
        /// Rows of the outbox these commands were made of.
        var outboxKeys: [Data] = []
        /// If it is an answer: what became of the call to the server.
        var heard: Heard?
        /// The engine is to look for everything new.
        var asksAnew = false
        /// A device begins to be connected, or that ends.
        var pairs: Bool?
        var completion: ((TGHubSyncEngineError?) -> Void)?
    }

    private enum Heard {
        /// `timeout`: see `TGHubSyncProgress.answered`.
        case answered(timeout: UInt32)
        case failed(TGHubSyncFault, timeout: UInt32)
        /// Ended here.
        case nothing
    }

    private struct Joining {
        let invitation: TGHubSyncInvitation
        let session: TGHubSyncSession
        /// By a code from another device; otherwise this is the first one.
        let byCode: Bool
        /// The person's secret was tried in place of the invitation's token.
        var usesMember: Bool
    }

    /// What a transaction leaves to be done after it.
    private struct Applied {
        var meta: TGHubSyncMeta?
        var downloads: [LocalFileMediaResource] = []
        var rescues: [LocalFileMediaResource] = []
        /// Finished downloads nobody waits for, with where they belong.
        var finished: [(blob: Data, resource: LocalFileMediaResource)] = []
        /// Finished downloads that belong nowhere any more.
        var unwanted: [Data] = []
        /// Downloads that were for something else than what is shown now, with what is to be loaded instead.
        var ended: [(target: TGHubSyncTarget, fileId: Int64, next: LocalFileMediaResource?)] = []
        var hasConnected = false
        /// Nil: not counted, since nothing has changed it.
        var gone: TGHubSyncGoneSummary?
        var ghostOffWaits = false
        /// Nothing is left of the connection.
        var isOver = false
        /// The person's secret, if the Keychain has not taken it.
        var member: (name: String, secret: Data)?
        /// The files of which a part could not be written, with all that the server has them for.
        var lost: [(blob: Data, targets: [TGHubSyncTarget])] = []
    }

    private final class Download {
        let id: Int64
        let fileId: Int64
        /// Nobody has asked for it: it is found again after a start if it does not come.
        let isAutomatic: Bool
        let subscriber: Subscriber<MediaResourceDataFetchResult, MediaResourceDataFetchError>
        var file: TGHubSyncFile?
        /// The engine knows of it: a failure told before that is about another file of the same target.
        var isAsked = false

        init(id: Int64, fileId: Int64, isAutomatic: Bool, subscriber: Subscriber<MediaResourceDataFetchResult, MediaResourceDataFetchError>) {
            self.id = id
            self.fileId = fileId
            self.isAutomatic = isAutomatic
            self.subscriber = subscriber
        }
    }

    /// A file asked for while the engine is being opened.
    private struct EarlyDownload {
        let resource: LocalFileMediaResource
        let subscriber: Subscriber<MediaResourceDataFetchResult, MediaResourceDataFetchError>
        let lookup: MetaDisposable
    }

    private static let maxQueued: UInt32 = 2000
    /// How the keys of the engine's rows begin that say how far the records of a device have been read ("l").
    private static let logRow: UInt8 = 0x6c
    private static let maxAutomaticDownloads = 3
    private static let maxNotices = 20
    /// How long the system is asked to let the application go on in the background.
    private static let backgroundTime = 25.0

    private let queue: Queue
    private let accountId: AccountRecordId
    private let accountPeerId: PeerId
    private let postbox: Postbox
    private let telegramNetwork: Network
    private let history: TGHubMessageHistoryContext
    private let directory: String
    private let currentSession: () -> Signal<RecentAccountSession?, NoError>
    private let updated: (TGHubSyncState) -> Void

    private let network: TGHubSyncNetwork
    private var phase: Phase = .loading
    private var state = TGHubSyncState()
    /// What the rest of the application has seen of it.
    private var published = TGHubSyncState()
    private var meta: TGHubSyncMeta?
    private var wrapping: TGHubSyncWrapping?
    private var engine: TGHubSyncEngine?
    private var joining: Joining?
    private let joinDisposable = MetaDisposable()
    /// How often in a row the engine or a transaction has failed.
    private var failures = 0
    /// The row of the outbox at which the engine broke last.
    private var brokenBy: (key: Data, count: Int)?

    private var calls: [Call] = []
    /// An output is being saved.
    private var isBusy = false
    private var isReadingOutbox = false
    private var outboxIsEmpty = false
    private var queued: UInt32 = 0
    private var tasks: [UInt64: Disposable] = [:]
    private var wakeTimer: SwiftSignalKit.Timer?
    /// When the engine wants to be called again, by the server's clock.
    private var wakeAt: Double?
    private var reopenTimer: SwiftSignalKit.Timer?
    private var marksTimer: SwiftSignalKit.Timer?
    /// When the read marks first moved since they were last passed on, by the time since the start of the system.
    private var marksMovedAt: Double?
    private var marksDisposable: Disposable?
    private var outboxDisposable: Disposable?

    private var isInForeground = false
    private var isOnWifi = false
    private var isOnline = true
    private var allowsUploads = false
    private var isSynced = false
    private var isUnreachable = false
    /// When the server was last tried because Telegram was reached, by the time since the start of the system.
    private var reachedAt: Double?
    private var isLeaving = false
    private var progress = TGHubSyncProgress()
    /// What was saved of it has been read, or is not wanted.
    private var progressIsRead = false
    private var keptProgress: Data?
    /// By the time since the start of the system.
    private var progressKeptAt: Double?
    /// A device is being connected, this one or with its help: there are calls that wait for the other one and look like
    /// the one that waits for news.
    private var isPairing = false
    private var usage: TGHubSyncUsage?
    /// The open screens that show how it goes (`watchFacts`).
    private let watchers = Bag<(TGHubSyncFacts) -> Void>()
    private var factsTimer: SwiftSignalKit.Timer?
    /// No sooner are they told again, by the time since the start of the system.
    private var factsPauseEnd = 0.0
    /// What is hidden that the user can bring back.
    private var gone = TGHubSyncGoneSummary()
    private var ghostOffWaits = false
    private var termsAreHeld = false
    /// What is saved of the connection cannot be read now.
    private var cannotOpen = false
    /// The Keychain has answered that it has no key: the engine, which gets the rest, will say what that means.
    private var keyIsMissing = false
    /// Secrets of the person that the Keychain has not taken yet, by their names there.
    private var unsavedMembers: [String: Data] = [:]
    private var backgroundEnd: DispatchSemaphore?
    private var backgroundUntil = 0.0

    private var nextDownloadId: Int64 = 1
    private var downloads: [TGHubSyncTarget: Download] = [:]
    private var earlyDownloads: [Int64: EarlyDownload] = [:]
    /// Downloads whose file is being looked for in the database.
    private var lookups = Set<Int64>()
    /// Downloads that were stopped while the engine was closed, which has remembered them.
    private var stopped = Set<TGHubSyncTarget>()
    /// Calls are being given up with their engine: what they were for is asked for again of the next one.
    private var dropsCalls = false
    /// Finished downloads nobody has waited for, by the files' numbers. Under names of their own: the next message with the
    /// same file may be loading it already.
    private var ready: [Int64: TempBoxFile] = [:]
    /// What the files of the downloads hold.
    private var parts = TGHubSyncParts()
    /// The files on the screen of the open chat.
    private var shown = Set<Int64>()
    private var automaticDownloads: [LocalFileMediaResource] = []
    /// Files of hidden messages: first, and also if others are not loaded without being asked.
    private var rescues: [LocalFileMediaResource] = []
    private var activeAutomaticDownloads: [Int64: Disposable] = [:]

    init(queue: Queue, accountId: AccountRecordId, accountPeerId: PeerId, basePath: String, postbox: Postbox, network: Network, history: TGHubMessageHistoryContext, currentSession: @escaping () -> Signal<RecentAccountSession?, NoError>, updated: @escaping (TGHubSyncState) -> Void) {
        self.queue = queue
        self.accountId = accountId
        self.accountPeerId = accountPeerId
        self.postbox = postbox
        self.telegramNetwork = network
        self.history = history
        self.directory = TGHubSyncFiles.directory(basePath: basePath)
        self.currentSession = currentSession
        self.updated = updated
        self.network = TGHubSyncNetwork(queue: queue)
        self.outboxDisposable = (tghubSyncOutboxPipe.signal()
        |> deliverOn(queue)).start(next: { [weak self] _ in
            guard let self else {
                return
            }
            self.outboxIsEmpty = false
            self.pump()
            self.factsChanged()
        })
        self.open()
        self.checkRows()
    }

    deinit {
        self.outboxDisposable?.dispose()
        self.joinDisposable.dispose()
        self.wakeTimer?.invalidate()
        self.reopenTimer?.invalidate()
        self.marksTimer?.invalidate()
        self.factsTimer?.invalidate()
        self.marksDisposable?.dispose()
        self.backgroundEnd?.signal()
        for task in self.tasks.values {
            task.dispose()
        }
        for download in self.activeAutomaticDownloads.values {
            download.dispose()
        }
        self.network.close()
    }

    // MARK: - State

    private func publish() {
        var state = self.state
        switch self.phase {
        case .loading:
            state.connection = .loading
        case .off:
            state.connection = .off
        case .joining:
            state.connection = .joining
        case .open:
            state.connection = .connected
        }
        state.host = self.meta?.host
        state.stop = self.meta?.stop
        state.stopWasShown = self.meta?.stopWasShown ?? true
        state.stopDevice = self.meta?.stopDevice
        state.hiddenCount = self.gone.count
        state.hiddenDevices = self.gone.devices
        state.ghostOffWaits = self.ghostOffWaits
        state.termsAreHeld = self.termsAreHeld
        state.cannotOpen = self.cannotOpen
        if let meta = self.meta, meta.stop?.isFinal ?? false {
            state.previousServer = TGHubSyncInvitation(host: meta.host, serverKey: meta.serverKey)
        } else {
            state.previousServer = nil
        }
        if let meta = self.meta, meta.needsInvitation {
            state.refusedServer = TGHubSyncInvitation(host: meta.host, serverKey: meta.serverKey)
        } else {
            state.refusedServer = nil
        }
        state.devices = self.meta?.devices ?? []
        state.uploadsMedia = self.meta?.uploadsMedia ?? true
        state.wifiOnly = self.meta?.wifiOnly ?? true
        state.downloadsMedia = self.meta?.downloadsMedia ?? true
        state.notices = self.meta?.notices ?? []
        state.ghostChanged = self.meta?.ghostChanged ?? false
        state.isLeaving = self.isLeaving
        if case let .blocked(problem) = self.network.route {
            state.proxyProblem = problem
        } else {
            state.proxyProblem = nil
        }
        if self.meta?.stop != nil {
            state.status = .stopped
        } else if self.isUnreachable || !self.isOnline || state.proxyProblem != nil {
            state.status = .unreachable
        } else if !self.isSynced || self.queued != 0 || !self.outboxIsEmpty {
            state.status = .syncing
        } else {
            state.status = .upToDate
        }
        self.state = state
        if state != self.published {
            self.published = state
            self.updated(state)
        }
        self.factsChanged()
    }

    /// `f` runs in a transaction on what is saved. Without a connection it does nothing.
    private func updateMeta(_ f: @escaping (inout TGHubSyncMeta) -> Void, completion: (() -> Void)? = nil) {
        let _ = (self.postbox.transaction { transaction -> TGHubSyncMeta? in
            guard let rows = transaction.tghubSyncRows, var meta = TGHubSyncMeta.read(rows) else {
                return nil
            }
            f(&meta)
            meta.write(rows)
            return meta
        }
        |> deliverOn(self.queue)).start(next: { [weak self] meta in
            guard let self else {
                return
            }
            if let meta, self.meta != nil {
                self.meta = meta
            }
            self.applyUploads()
            self.publish()
            completion?()
        })
    }

    func updateSettings(uploadsMedia: Bool?, wifiOnly: Bool?, downloadsMedia: Bool?) {
        self.updateMeta({ meta in
            meta.uploadsMedia = uploadsMedia ?? meta.uploadsMedia
            meta.wifiOnly = wifiOnly ?? meta.wifiOnly
            meta.downloadsMedia = downloadsMedia ?? meta.downloadsMedia
        }, completion: { [weak self] in
            self?.findDownloads()
        })
    }

    func dismissNotice(_ notice: TGHubSyncNotice) {
        self.updateMeta({ meta in
            meta.notices.removeAll(where: { $0.kind == notice.kind && $0.device == notice.device })
        })
    }

    /// The windows for what is important were shown.
    func importantWasShown() {
        self.updateMeta({ meta in
            meta.stopWasShown = true
            for index in meta.notices.indices {
                meta.notices[index].wasShown = true
            }
        })
    }

    func ghostChangeWasShown() {
        self.updateMeta({ meta in
            meta.ghostChanged = false
        })
    }

    /// The user has read why this device is not connected any more.
    func forgetStop() {
        guard case .off = self.phase, self.meta?.stop != nil else {
            return
        }
        self.meta = nil
        TGHubSyncKeychain.remove(TGHubSyncKeychain.accountName(self.accountId))
        let _ = self.postbox.transaction({ transaction -> Void in
            if let rows = transaction.tghubSyncRows {
                TGHubSyncRow.removeConnection(rows)
            }
        }).start()
        self.publish()
    }

    // MARK: - Beginning and end

    private enum Saved {
        case nothing
        /// Something is there that cannot be read.
        case unreadable(progress: Data?)
        /// `member`: the person's secret, wrapped, if the Keychain had not taken it.
        case found(TGHubSyncMeta, rows: [(key: Data, value: Data)], member: Data?, progress: Data?)
    }

    /// Goes on from what is saved.
    private func open() {
        self.closeEngine()
        self.phase = .loading
        let history = self.history
        let _ = (self.postbox.transaction { transaction -> Saved in
            guard let rows = transaction.tghubSyncRows, TGHubSyncMeta.exists(rows) else {
                return .nothing
            }
            guard var meta = TGHubSyncMeta.read(rows) else {
                return .unreadable(progress: rows.get(TGHubSyncRow.progress))
            }
            if meta.stop?.isFinal ?? false {
                return .found(meta, rows: [], member: nil, progress: nil)
            }
            if !meta.isConnected {
                // The application ended while the device was being connected: nobody has anything of it.
                guard let before = TGHubSyncHost.endAttempt(rows) else {
                    return .nothing
                }
                return .found(before, rows: [], member: nil, progress: nil)
            }
            if meta.since == nil {
                meta.since = history.serverTime
                meta.write(rows)
            }
            return .found(meta, rows: rows.rows(prefix: TGHubSyncRow.engine), member: rows.get(TGHubSyncRow.member), progress: rows.get(TGHubSyncRow.progress))
        }
        |> deliverOn(self.queue)).start(next: { [weak self] saved in
            self?.open(saved)
        })
    }

    private func open(_ saved: Saved) {
        guard case .loading = self.phase else {
            return
        }
        let meta: TGHubSyncMeta
        let rows: [(key: Data, value: Data)]
        let member: Data?
        switch saved {
        case .nothing:
            self.meta = nil
            self.cannotOpen = false
            self.phase = .off
            self.publish()
            return
        case let .unreadable(savedProgress):
            self.readProgress(savedProgress)
            self.openLater(after: 600.0)
            return
        case let .found(savedMeta, savedRows, savedMember, savedProgress):
            meta = savedMeta
            rows = savedRows
            member = savedMember
            self.readProgress(savedProgress)
        }
        self.meta = meta
        if meta.stop?.isFinal ?? false {
            self.cannotOpen = false
            self.phase = .off
            self.publish()
            return
        }
        let wrapping: TGHubSyncWrapping
        switch TGHubSyncKeychain.read(TGHubSyncKeychain.accountName(self.accountId)) {
        case let .found(key):
            wrapping = TGHubSyncWrapping(key: key)
        case .missing:
            // Nothing is ever saved with this one (`apply`).
            guard let key = tghubSyncRandomBytes(count: 32) else {
                self.openLater(after: 30.0)
                return
            }
            wrapping = TGHubSyncWrapping(key: key)
            self.keyIsMissing = true
        case .unavailable:
            self.openLater(after: 30.0)
            return
        }
        do {
            let engine = try self.makeEngine(serverKey: meta.serverKey)
            for row in rows {
                let key = Data(row.key.dropFirst(TGHubSyncRow.engine.count))
                guard let kind = row.value.first else {
                    throw TGHubSyncEngineError.output
                }
                var value = Data(row.value.dropFirst())
                if UInt64(kind) == TGHubSyncChange.Kind.lazy.rawValue {
                    continue
                }
                if UInt64(kind) == TGHubSyncChange.Kind.secret.rawValue {
                    if self.keyIsMissing {
                        continue
                    }
                    guard let secret = wrapping.unwrap(value, row: key) else {
                        throw TGHubSyncEngineError.output
                    }
                    value = secret
                }
                try engine.load(key: key, value: value)
            }
            self.engine = engine
        } catch let error as TGHubSyncEngineError {
            if error == TGHubSyncEngineError.version {
                // Another core than this code was written for: nothing is sent, and nothing is deleted.
                self.cannotOpen = true
                self.publish()
            } else if tghubSyncEndsConnection(error) {
                self.lose()
            } else {
                self.failures += 1
                self.openLater(after: self.retryDelay)
            }
            return
        } catch {
            self.failures += 1
            self.openLater(after: self.retryDelay)
            return
        }
        if let member, !self.keyIsMissing, let secret = wrapping.unwrap(member, row: TGHubSyncRow.member) {
            self.unsavedMembers[TGHubSyncKeychain.memberName(serverKey: meta.serverKey)] = secret
        }
        self.cannotOpen = false
        self.wrapping = wrapping
        self.phase = .open
        if self.keyIsMissing {
            self.call(.tick)
        }
        self.begin()
    }

    /// What is saved cannot be read now, which does not mean that there is nothing: it stays as it is.
    private func openLater(after delay: Double) {
        self.closeEngine()
        self.cannotOpen = true
        self.publish()
        self.reopen(after: delay)
    }

    private var retryDelay: Double {
        return min(600.0, 2.0 * pow(2.0, Double(min(self.failures, 10))))
    }

    /// Tries again what the Keychain has refused.
    private func saveMembers() {
        for (name, secret) in self.unsavedMembers where TGHubSyncKeychain.write(name, secret) {
            self.unsavedMembers.removeValue(forKey: name)
            if let meta = self.meta, name == TGHubSyncKeychain.memberName(serverKey: meta.serverKey) {
                let _ = self.postbox.transaction({ transaction -> Void in
                    transaction.tghubSyncRows?.remove(TGHubSyncRow.member)
                }).start()
            }
        }
    }

    private func makeEngine(serverKey: Data) throws -> TGHubSyncEngine {
        return try TGHubSyncEngine(userId: UInt64(bitPattern: self.accountPeerId.id._internalGetInt64Value()), serverKey: serverKey)
    }

    /// After every opening of the engine.
    private func begin() {
        self.allowsUploads = false
        self.isSynced = false
        self.outboxIsEmpty = false
        self.saveMembers()
        self.listen()
        self.applyUploads()
        self.applyWaiting()
        let stopped = self.stopped
        self.stopped = []
        for target in stopped {
            self.cancelDownload(target)
        }
        // Of several messages with the same file, the engine has remembered only the one it was coming for. The last one asked
        // for goes first.
        let waiting = self.downloads.values.sorted(by: { $0.id < $1.id })
        for download in waiting where self.isUnhurried(download.fileId) {
            self.ask(download)
        }
        for download in waiting where !self.isUnhurried(download.fileId) {
            self.ask(download)
        }
        let early = self.earlyDownloads.sorted(by: { $0.key < $1.key })
        self.earlyDownloads = [:]
        for (id, download) in early {
            self.lookUp(id: id, resource: download.resource, subscriber: download.subscriber, lookup: download.lookup)
        }
        self.findDownloads()
        self.watchMarks()
        self.passNews()
        self.publish()
        self.pump()
    }

    /// Also forgets the pauses after failures.
    private func listen() {
        if case .unknown = self.network.route {
            return
        }
        guard self.engine != nil else {
            return
        }
        self.isUnreachable = false
        self.call(.listen(self.isInForeground))
    }

    private func closeEngine() {
        self.engine = nil
        self.wrapping = nil
        self.keyIsMissing = false
        self.isBusy = false
        self.wakeTimer?.invalidate()
        self.wakeTimer = nil
        self.wakeAt = nil
        self.marksTimer?.invalidate()
        self.marksTimer = nil
        self.marksMovedAt = nil
        self.marksDisposable?.dispose()
        self.marksDisposable = nil
        let tasks = self.tasks
        self.tasks = [:]
        for task in tasks.values {
            task.dispose()
        }
        let calls = self.calls
        self.calls = []
        for call in calls {
            self.drop(call)
        }
        self.queued = 0
        self.isSynced = false
        self.isPairing = false
        self.progress.asksAnew()
        // Told again, the engine ignores what it knows.
        self.uploads = [:]
        for download in self.downloads.values {
            download.isAsked = false
        }
        self.generation += 1
    }

    private func drop(_ call: Call) {
        self.dropsCalls = true
        call.completion?(TGHubSyncEngineError.broken)
        self.dropsCalls = false
    }

    /// Tells answers for a closed engine from those for the present one.
    private var generation = 0

    private func reopen(after delay: Double) {
        self.reopenTimer?.invalidate()
        let timer = SwiftSignalKit.Timer(timeout: delay, repeat: false, completion: { [weak self] in
            self?.open()
        }, queue: self.queue)
        self.reopenTimer = timer
        timer.start()
    }

    /// Something went wrong inside: whatever the engine has not had saved is as if it had not been.
    private func startAnew() {
        if self.joining != nil {
            self.failJoining(.failed)
            return
        }
        self.failures += 1
        self.closeEngine()
        self.phase = .loading
        self.publish()
        self.reopen(after: self.retryDelay)
    }

    /// The engine says that what was saved of it is damaged: this device has to be connected anew. What is saved of messages
    /// stays.
    private func lose() {
        if self.joining != nil {
            self.failJoining(.failed)
            return
        }
        self.end(stop: .damaged)
    }

    /// Deletes the connection. With a reason, the Sync screen tells it until the user has read it; without one the user has
    /// ended it. `deletesErased`: as the user has just decided; nil: as decided before.
    private func end(stop: TGHubSyncStopReason?, deletesErased: Bool? = nil) {
        self.closeEngine()
        self.phase = .loading
        let history = self.history
        let _ = (self.postbox.transaction { transaction -> TGHubSyncMeta? in
            guard let rows = transaction.tghubSyncRows else {
                return nil
            }
            return TGHubSyncHost.end(stop: stop, deletesErased: deletesErased, history: history, transaction: transaction, rows: rows)
        }
        |> deliverOn(self.queue)).start(next: { [weak self] meta in
            self?.ended(meta)
        })
    }

    private static func end(stop: TGHubSyncStopReason?, deletesErased: Bool? = nil, history: TGHubMessageHistoryContext, transaction: Transaction, rows: TGHubSyncRows) -> TGHubSyncMeta? {
        let previous = TGHubSyncMeta.read(rows)
        var applier = TGHubSyncApplier(history: history, transaction: transaction, rows: rows, downloadsMedia: false, isRepeating: false)
        applier.disconnect(byUser: stop == nil, deletingErased: stop == nil && (deletesErased ?? previous?.deletesErased ?? false), keepingEngine: stop == .removed)
        if let stop, stop.holdsTerms, applier.settings.retention.values.contains(where: { $0 > 0 }) {
            rows.set(TGHubSyncRow.termsHeld, Data([1]))
        }
        guard let stop, let previous else {
            return nil
        }
        var meta = TGHubSyncMeta(host: previous.host, serverKey: previous.serverKey)
        meta.stop = stop
        meta.write(rows)
        return meta
    }

    /// Deletes what an attempt to connect has left, and nothing that was there before it. Gives what is to be told again.
    private static func endAttempt(_ rows: TGHubSyncRows) -> TGHubSyncMeta? {
        let meta = TGHubSyncMeta.read(rows)
        if let meta, meta.stop?.isFinal ?? false {
            // It has not begun yet.
            return meta
        }
        TGHubSyncRow.removeConnection(rows)
        let result = meta?.afterAttempt
        result?.write(rows)
        return result
    }

    private func ended(_ meta: TGHubSyncMeta?) {
        self.closeEngine()
        self.saveMembers()
        self.cannotOpen = false
        self.reopenTimer?.invalidate()
        self.reopenTimer = nil
        if meta?.stop != .removed {
            // Else the engine's rows are still there, until the user has decided what to do.
            TGHubSyncKeychain.remove(TGHubSyncKeychain.accountName(self.accountId))
        }
        self.network.close()
        for download in self.downloads.values {
            download.subscriber.putError(.generic)
        }
        self.downloads = [:]
        self.parts = TGHubSyncParts()
        for download in self.earlyDownloads.values {
            download.subscriber.putError(.generic)
        }
        self.earlyDownloads = [:]
        self.lookups = []
        self.stopped = []
        for file in self.ready.values {
            TempBox.shared.dispose(file)
        }
        self.ready = [:]
        self.automaticDownloads = []
        self.rescues = []
        let active = self.activeAutomaticDownloads
        self.activeAutomaticDownloads = [:]
        for download in active.values {
            download.dispose()
        }
        TGHubSyncFiles.removeAll(directory: self.directory)
        self.meta = meta
        self.isLeaving = false
        self.joining = nil
        self.state.pairing = .idle
        self.usage = nil
        self.forgetProgress()
        self.phase = .off
        self.publish()
        self.checkRows()
        self.checkRest()
    }

    // MARK: - Connecting this device

    /// Without `code` this is the account's first device on the server.
    func connect(_ invitation: TGHubSyncInvitation, code: String?) {
        guard case .off = self.phase else {
            return
        }
        self.saveMembers()
        self.state.joinProblem = nil
        switch self.network.route {
        case .unknown:
            self.state.joinProblem = .failed
            self.publish()
            return
        case .blocked:
            self.state.joinProblem = .proxy
            self.publish()
            return
        case .direct, .socks:
            break
        }
        self.meta = nil
        self.forgetProgress()
        self.phase = .joining
        self.publish()
        self.joinDisposable.set((self.currentSession()
        |> take(1)
        |> deliverOn(self.queue)).start(next: { [weak self] session in
            guard let self, case .joining = self.phase else {
                return
            }
            guard let session else {
                self.failJoining(.telegram)
                return
            }
            self.connect(invitation, code: code, session: TGHubSyncSession(hash: 0, created: UInt64(clamping: session.creationDate), apiId: UInt64(clamping: session.apiId), platform: session.platform, deviceModel: session.deviceModel))
        }))
    }

    private func connect(_ invitation: TGHubSyncInvitation, code: String?, session: TGHubSyncSession) {
        var member: Data?
        if code == nil {
            switch TGHubSyncKeychain.read(TGHubSyncKeychain.memberName(serverKey: invitation.serverKey)) {
            case let .found(value):
                member = value.count == 32 ? value : nil
            case .missing:
                break
            case .unavailable:
                self.failJoining(.failed)
                return
            }
            if member == nil && invitation.token == nil {
                self.failJoining(.invitation)
                return
            }
        }
        guard let key = tghubSyncRandomBytes(count: 32), TGHubSyncKeychain.write(TGHubSyncKeychain.accountName(self.accountId), key), let engine = try? self.makeEngine(serverKey: invitation.serverKey) else {
            self.failJoining(.failed)
            return
        }
        let first: TGHubSyncCommand
        if let code {
            first = .join(code: code, session: session)
        } else {
            first = .create(invite: member == nil ? invitation.token : nil, member: member, session: session)
        }
        let history = self.history
        let _ = (self.postbox.transaction { transaction -> TGHubSyncMeta? in
            guard let rows = transaction.tghubSyncRows else {
                return nil
            }
            var meta = TGHubSyncMeta(host: invitation.host, serverKey: invitation.serverKey)
            meta.since = history.serverTime
            meta.before = TGHubSyncMeta.read(rows)?.ended
            TGHubSyncRow.removeConnection(rows)
            meta.write(rows)
            return meta
        }
        |> deliverOn(self.queue)).start(next: { [weak self] meta in
            guard let self, case .joining = self.phase else {
                return
            }
            guard let meta else {
                self.failJoining(.failed)
                return
            }
            self.meta = meta
            self.wrapping = TGHubSyncWrapping(key: key)
            self.engine = engine
            self.allowsUploads = false
            self.joining = Joining(invitation: invitation, session: session, byCode: code != nil, usesMember: member != nil)
            self.call(first, completion: { [weak self] error in
                guard let self, let error, self.joining != nil else {
                    return
                }
                self.failJoining(error == TGHubSyncEngineError.tooManyAttempts ? .tooManyAttempts : (code != nil ? .code : .failed))
            })
            self.listen()
            self.publish()
        })
    }

    /// The user does not want to wait any longer.
    func cancelConnecting() {
        guard case .joining = self.phase else {
            return
        }
        guard let joining = self.joining, joining.byCode, self.engine != nil else {
            self.failJoining(nil)
            return
        }
        // The other device is told, if the server can be reached.
        self.call(.stopPairing)
        let generation = self.generation
        self.queue.after(2.0, { [weak self] in
            guard let self, self.generation == generation, self.joining != nil else {
                return
            }
            self.failJoining(nil)
        })
    }

    private func failJoining(_ problem: TGHubSyncJoinProblem?) {
        self.joinDisposable.set(nil)
        self.joining = nil
        self.state.joinProblem = problem
        self.closeEngine()
        self.phase = .loading
        let _ = (self.postbox.transaction { transaction -> TGHubSyncMeta? in
            return transaction.tghubSyncRows.flatMap(TGHubSyncHost.endAttempt)
        }
        |> deliverOn(self.queue)).start(next: { [weak self] meta in
            self?.ended(meta)
        })
    }

    func forgetJoinProblem() {
        self.state.joinProblem = nil
        self.publish()
    }

    // MARK: - The engine

    private func call(_ command: TGHubSyncCommand, heard: Heard? = nil, completion: ((TGHubSyncEngineError?) -> Void)? = nil) {
        guard self.engine != nil else {
            completion?(TGHubSyncEngineError.state)
            return
        }
        var call = Call(commands: [command.encoded()], heard: heard, completion: completion)
        switch command {
        case .listen:
            call.asksAnew = true
        case .invite, .join:
            call.pairs = true
        case .stopPairing:
            call.pairs = false
        default:
            break
        }
        self.calls.append(call)
        self.pump()
    }

    private func pump() {
        guard !self.isBusy, let engine = self.engine else {
            return
        }
        guard !self.calls.isEmpty else {
            self.readOutbox()
            self.checkRest()
            return
        }
        let call = self.calls.removeFirst()
        let now = self.telegramNetwork.globalTime
        let _ = tghubSyncClockOffset.swap(now - Date().timeIntervalSince1970)
        var outputs: [TGHubSyncOutput] = []
        var refusal: TGHubSyncEngineError?
        for command in call.commands {
            do {
                outputs.append(try engine.call(nowMs: UInt64(max(0.0, now) * 1000.0), command: command))
            } catch let error as TGHubSyncEngineError {
                if tghubSyncEndsConnection(error) {
                    self.lose()
                    call.completion?(error)
                    return
                }
                if error == TGHubSyncEngineError.broken || error == TGHubSyncEngineError.output || error == TGHubSyncEngineError.random {
                    if let key = call.outboxKeys.first {
                        self.brokenBy = (key: key, count: self.brokenBy?.key == key ? (self.brokenBy?.count ?? 0) + 1 : 1)
                        if (self.brokenBy?.count ?? 0) >= 3 {
                            // Always the same one: it stays on this device only.
                            self.dropOutbox(call.outboxKeys)
                        }
                    }
                    self.startAnew()
                    call.completion?(error)
                    return
                }
                // Too long, or not possible now: nothing of it was done.
                refusal = error
            } catch {
                refusal = TGHubSyncEngineError.output
            }
        }
        self.apply(outputs, of: call, refusal: refusal)
    }

    private func dropOutbox(_ keys: [Data]) {
        let _ = self.postbox.transaction({ transaction -> Void in
            for key in keys {
                transaction.tghubSyncRows?.remove(key)
            }
        }).start()
    }

    private func apply(_ outputs: [TGHubSyncOutput], of call: Call, refusal: TGHubSyncEngineError?) {
        var wanted: [TGHubSyncTarget] = []
        for download in self.downloads.values {
            if !download.isAsked, let file = download.file, call.commands.contains(TGHubSyncCommand.download(file).encoded()) {
                download.isAsked = true
                if !download.isAutomatic && refusal == nil {
                    wanted.append(file.target)
                }
            }
        }
        // The pieces of a download are on the disk before the engine's rows say so.
        var lost = Set<Data>()
        var incomplete = Set<Data>()
        for output in outputs {
            for event in output.events {
                switch event {
                case let .part(blob, offset, data):
                    if self.parts.takes(blob, offset: offset) {
                        let isWritten = TGHubSyncFiles.write(directory: self.directory, blob: blob, offset: offset, data: data)
                        self.parts.note(blob, isWritten: isWritten)
                        if !isWritten {
                            lost.insert(blob)
                        }
                    }
                case let .downloaded(file):
                    if !self.parts.isWhole(file.blob) {
                        incomplete.insert(file.blob)
                    }
                default:
                    break
                }
            }
        }
        guard let wrapping = self.wrapping else {
            self.startAnew()
            call.completion?(TGHubSyncEngineError.broken)
            return
        }
        let connects = self.connects(outputs)
        let isSynced = outputs.contains(where: { output in
            return output.events.contains(where: { event in
                if case .synced = event {
                    return true
                }
                return false
            })
        })
        let isFirst = !(self.joining?.byCode ?? true)
        let waitingDownloads = self.downloads.compactMap { target, download -> (target: TGHubSyncTarget, fileId: Int64, blob: Data, isAsked: Bool)? in
            guard let file = download.file else {
                return nil
            }
            return (target: target, fileId: download.fileId, blob: file.blob, isAsked: download.isAsked)
        }
        let accountPeerId = self.accountPeerId
        let history = self.history
        let memberName = self.meta.map { TGHubSyncKeychain.memberName(serverKey: $0.serverKey) }
        let keyIsMissing = self.keyIsMissing
        self.isBusy = true
        let generation = self.generation
        let _ = (self.postbox.transaction { transaction -> Applied? in
            guard let rows = transaction.tghubSyncRows, var meta = TGHubSyncMeta.read(rows) else {
                return nil
            }
            // The engine has begun anew: this device has to be connected again.
            let isLost = meta.isConnected && outputs.contains(where: { output in
                return output.events.contains(where: { event in
                    if case .warning(.notConnected) = event {
                        return true
                    }
                    return false
                })
            })
            if keyIsMissing && !isLost {
                // What it wants saved could not be read again.
                return nil
            }
            var applied = Applied()
            var applier = TGHubSyncApplier(history: history, transaction: transaction, rows: rows, downloadsMedia: meta.downloadsMedia, isRepeating: false)
            applier.isCatchingUp = meta.syncedAt == 0
            for download in waitingDownloads where download.isAsked {
                applier.askedBlobs[download.target] = download.blob
            }
            for target in wanted {
                rows.set(TGHubSyncRow.key(TGHubSyncRow.wanted, target), Data([1]))
            }
            var stop: TGHubSyncStop?
            let hasSettings = outputs.contains(where: { output in
                return output.events.contains(where: { event in
                    if case .setting = event {
                        return true
                    }
                    return false
                })
            })
            if hasSettings {
                applier.waitingSettings = applier.settingsInOutbox(except: call.outboxKeys)
            }
            if connects {
                // Nothing the former connection has hidden is hidden in this one, unless its devices say so themselves.
                applier.showErased()
            }
            for output in outputs {
                // First of all, for the names of the others in what follows.
                for event in output.events {
                    if case .devices = event {
                        TGHubSyncHost.note(event, in: &meta, now: applier.now)
                    }
                }
                applier.devices = meta.devices
                applier.isRepeating = output.events.contains(where: { event in
                    if case .shown = event {
                        return true
                    }
                    return false
                })
                for event in output.events {
                    if case let .setting(setting) = event {
                        applier.isOwnSetting = call.commands.contains(TGHubSyncCommand.set(setting).encoded())
                    }
                    applier.apply(event)
                    switch event {
                    case let .stopped(value):
                        stop = value
                    case let .member(secret):
                        if let memberName, !TGHubSyncKeychain.write(memberName, secret) {
                            applied.member = (name: memberName, secret: secret)
                            if let wrapped = wrapping.wrap(secret, row: TGHubSyncRow.member) {
                                rows.set(TGHubSyncRow.member, wrapped)
                            }
                        }
                    case let .downloaded(file):
                        if incomplete.contains(file.blob) || waitingDownloads.contains(where: { $0.target == file.target && $0.blob == file.blob }) {
                            break
                        }
                        if applier.file(file.target)?.blob == file.blob, let resource = applier.awaitedResource(file.target) {
                            applied.finished.append((blob: file.blob, resource: resource))
                        } else {
                            applied.unwanted.append(file.blob)
                        }
                    default:
                        TGHubSyncHost.note(event, in: &meta, now: applier.now)
                    }
                }
                for change in output.changes {
                    let key = TGHubSyncRow.engine + change.key
                    guard let value = change.value else {
                        rows.remove(key)
                        continue
                    }
                    var saved = Data([UInt8(change.kind.rawValue)])
                    if case .secret = change.kind {
                        guard let wrapped = wrapping.wrap(value, row: change.key) else {
                            // Cannot happen with a key of 32 bytes.
                            continue
                        }
                        saved.append(wrapped)
                    } else {
                        saved.append(value)
                    }
                    rows.set(key, saved)
                }
            }
            applier.writeReadMarks()
            for key in call.outboxKeys {
                rows.remove(key)
            }
            for blob in lost {
                let targets = applier.targets(blob: blob)
                for target in targets + waitingDownloads.filter({ $0.blob == blob }).map({ $0.target }) {
                    // The user sees that it has failed.
                    rows.remove(TGHubSyncRow.key(TGHubSyncRow.wanted, target))
                }
                applied.lost.append((blob: blob, targets: targets))
            }
            for download in waitingDownloads where !applier.isAwaited(download.fileId) {
                applied.ended.append((target: download.target, fileId: download.fileId, next: applier.awaitedResource(download.target)))
            }
            if applier.ghostChanged {
                meta.ghostChanged = true
            }
            if connects {
                meta.isConnected = true
                // A new space gets it with all settings below, and one that was there before has its own.
                meta.toldSkippedMedia = true
                // `enqueueAll`.
                meta.passedLargeFiles = true
                applied.hasConnected = true
                rows.set(TGHubSyncRow.active, TGHubSyncRow.key(Data([0]), number: accountPeerId.toInt64()))
                if isFirst {
                    tghubSyncEnqueue(tghubSyncInitialSettings(transaction: transaction, accountPeerId: accountPeerId), transaction: transaction)
                }
                applier.enqueueAll()
            }
            if TGHubSyncHost.changesHidden(outputs) {
                applied.gone = applier.goneSummary
            }
            applied.ghostOffWaits = applier.ghostOffWaits
            if isLost {
                applied.isOver = true
                applied.meta = TGHubSyncHost.end(stop: .damaged, history: history, transaction: transaction, rows: rows)
                return applied
            }
            if let stop {
                let reason = TGHubSyncStopReason(stop)
                if reason?.isFinal ?? true {
                    applied.isOver = true
                    if !meta.isConnected {
                        // An attempt to connect has failed (`failJoining`): what was here before it is not touched.
                        return applied
                    }
                    applied.meta = TGHubSyncHost.end(stop: reason, history: history, transaction: transaction, rows: rows)
                    return applied
                }
                var device: String?
                if case let .logFork(id) = stop {
                    device = meta.devices.first(where: { $0.id == id })?.name
                }
                if meta.stop != reason || meta.stopDevice != device {
                    meta.stop = reason
                    meta.stopDevice = device
                    meta.stopWasShown = false
                }
            }
            if meta.isConnected && meta.toldSkippedMedia == nil && isSynced {
                meta.toldSkippedMedia = true
                let settings = transaction.getPreferencesEntry(key: TGHubMessageHistoryKeys.account)?.get(TGHubMessageHistorySettings.self) ?? .default
                tghubSyncEnqueue(tghubSyncSkippedMediaItems(settings), transaction: transaction)
            }
            if meta.isConnected && meta.passedLargeFiles == nil && isSynced {
                // Only now it is known what the server has.
                meta.passedLargeFiles = true
                applier.passLargeFiles()
            }
            meta.write(rows)
            applied.meta = meta
            applied.downloads = applier.downloads
            applied.rescues = applier.rescues
            return applied
        }
        |> deliverOn(self.queue)).start(next: { [weak self] applied in
            guard let self else {
                return
            }
            guard self.generation == generation else {
                // Closed meanwhile: whoever asked still gets an answer.
                self.drop(call)
                return
            }
            self.applied(applied, outputs: outputs, call: call, refusal: refusal)
        })
    }

    private static func changesHidden(_ outputs: [TGHubSyncOutput]) -> Bool {
        return outputs.contains(where: { output in
            return output.events.contains(where: { event in
                switch event {
                case .gone, .merged, .erased, .returned, .hidden:
                    return true
                default:
                    return false
                }
            })
        })
    }

    /// Whether this output says that the device belongs to the space now.
    private func connects(_ outputs: [TGHubSyncOutput]) -> Bool {
        guard let joining = self.joining, !(self.meta?.isConnected ?? false) else {
            return false
        }
        for output in outputs {
            for event in output.events {
                switch event {
                case .paired:
                    return true
                case .synced:
                    // The server has the new space.
                    if !joining.byCode {
                        return true
                    }
                default:
                    break
                }
            }
        }
        return false
    }

    private func applied(_ applied: Applied?, outputs: [TGHubSyncOutput], call: Call, refusal: TGHubSyncEngineError?) {
        // Still busy: what is called from here waits until the tasks have started.
        guard let applied else {
            self.startAnew()
            call.completion?(TGHubSyncEngineError.broken)
            return
        }
        self.failures = 0
        if let member = applied.member {
            self.unsavedMembers[member.name] = member.secret
        }
        self.gone = applied.gone ?? self.gone
        self.ghostOffWaits = applied.ghostOffWaits
        if applied.isOver {
            if self.joining != nil {
                self.failJoining(.failed)
            } else {
                self.ended(applied.meta)
            }
            call.completion?(refusal)
            return
        }
        self.meta = applied.meta
        self.follow(outputs, of: call, refusal: refusal, hasLostPieces: !applied.lost.isEmpty)
        if applied.hasConnected {
            self.joining = nil
            self.state.joinProblem = nil
            self.phase = .open
            self.begin()
        }
        self.endDownloads(applied)
        var nextShow: Data?
        var ends: TGHubSyncJoinProblem?
        for output in outputs {
            for event in output.events {
                if let problem = self.tell(event) {
                    ends = problem
                }
                if case let .shown(after) = event {
                    nextShow = after
                }
            }
        }
        if let ends, self.joining != nil {
            call.completion?(refusal)
            self.failJoining(ends)
            return
        }
        for finished in applied.finished where self.parts.isWhole(finished.blob) {
            guard let file = self.takeFile(finished.blob) else {
                continue
            }
            // Through a download of its own (`download`): so whoever shows the file learns that it is here.
            self.dropReady(finished.resource.fileId)
            self.ready[finished.resource.fileId] = file
            self.startAutomaticDownload(finished.resource)
        }
        for blob in applied.unwanted {
            self.removeParts(blob)
        }
        if let last = outputs.last {
            self.queued = last.queued
            self.setWake(last.wakeMs)
        }
        for output in outputs {
            for task in output.tasks {
                self.start(task)
            }
        }
        if let nextShow {
            self.call(.show(nextShow))
        }
        // The latest first.
        self.automaticDownloads.insert(contentsOf: applied.downloads.reversed(), at: 0)
        self.rescues.append(contentsOf: applied.rescues)
        self.startAutomaticDownloads()
        call.completion?(refusal)
        self.isBusy = false
        self.publish()
        self.pump()
    }

    /// Downloads whose file has a hole, or that are for something else than what is shown by now. Before the events are
    /// told: one of them may say that such a download is complete.
    private func endDownloads(_ applied: Applied) {
        for (blob, targets) in applied.lost {
            // All that wait for this file: there is no room for the next one either.
            let ended = self.downloads.filter { $0.value.file?.blob == blob }
            for target in ended.keys {
                self.downloads.removeValue(forKey: target)
            }
            self.removeParts(blob)
            // If another file is being loaded for one of them by now, that would end too.
            for target in Set(targets).union(ended.keys) where self.downloads[target] == nil {
                self.cancelDownload(target)
            }
            for download in ended.values {
                download.subscriber.putError(.generic)
            }
        }
        for (target, fileId, next) in applied.ended {
            self.automaticDownloads.removeAll(where: { $0.fileId == fileId })
            self.rescues.removeAll(where: { $0.fileId == fileId })
            // The MediaBox may have ended it already, when the former file was removed.
            if let download = self.downloads[target], download.fileId == fileId {
                self.downloads.removeValue(forKey: target)
                self.cancelDownload(target)
                if let file = download.file {
                    self.removeParts(file.blob)
                }
                download.subscriber.putError(.generic)
            }
            self.freeAutomaticDownload(fileId)
            if let next {
                // Somebody was waiting for it.
                self.startAutomaticDownload(next)
            }
        }
    }

    /// The engine ends all it does with a target: not while this device's own file is being uploaded for it. What is loaded
    /// then in vain is thrown away when it is here.
    private func cancelDownload(_ target: TGHubSyncTarget) {
        if self.uploads[target] == nil {
            self.call(.cancel(target), completion: { [weak self] error in
                if error != nil {
                    // There is no engine now, and the next one goes on from what was saved.
                    self?.stopped.insert(target)
                }
            })
        }
    }

    /// After the download of a message has ended. Several messages may have the same file, and what is there of it may be
    /// what comes for another one. What still comes for the one that has ended is not written after a hole.
    private func removeParts(_ blob: Data) {
        if self.downloads.values.contains(where: { $0.file?.blob == blob }) {
            return
        }
        TGHubSyncFiles.remove(directory: self.directory, blob: blob)
        self.parts.note(blob, isWritten: false)
    }

    private func dropReady(_ fileId: Int64) {
        if let file = self.ready.removeValue(forKey: fileId) {
            TempBox.shared.dispose(file)
        }
    }

    /// Once its file has been removed, the MediaBox tells nobody how a download has ended.
    private func freeAutomaticDownload(_ fileId: Int64) {
        self.dropReady(fileId)
        if let active = self.activeAutomaticDownloads.removeValue(forKey: fileId) {
            active.dispose()
            self.queue.justDispatch { [weak self] in
                self?.startAutomaticDownloads()
            }
        }
    }

    /// The engine has dropped the uploads of what was erased or hidden without a word. Of what it has not, it ignores being
    /// told once more.
    private func forgetUploads(where matches: (TGHubSyncTarget) -> Bool) {
        for target in self.uploads.keys.filter(matches) {
            self.uploads.removeValue(forKey: target)
        }
    }

    private func forgetUploads(erasedBy body: TGHubSyncBody) {
        switch body {
        case let .eraseMessages(erase):
            self.forgetUploads(where: { $0.message.peer == erase.peer && erase.ids.contains($0.message.within) })
        case let .eraseMedia(erase):
            self.forgetUploads(where: { $0.message.peer == erase.peer && erase.ids.contains($0.message.within) })
        case let .eraseVersions(erase):
            self.forgetUploads(where: { target in
                return erase.keys.contains(where: { target == .version($0) })
            })
        default:
            break
        }
    }

    private func setWake(_ wakeMs: UInt64?) {
        self.wakeTimer?.invalidate()
        self.wakeTimer = nil
        self.wakeAt = nil
        guard let wakeMs else {
            return
        }
        let wakeAt = Double(wakeMs) / 1000.0
        self.wakeAt = wakeAt
        let delay = wakeAt - self.telegramNetwork.globalTime
        let timer = SwiftSignalKit.Timer(timeout: max(0.05, min(delay, 24.0 * 60.0 * 60.0)), repeat: false, completion: { [weak self] in
            self?.call(.tick)
        }, queue: self.queue)
        self.wakeTimer = timer
        timer.start()
    }

    // MARK: - What the engine tells

    /// What is kept with the connection.
    private static func note(_ event: TGHubSyncEvent, in meta: inout TGHubSyncMeta, now: Int32) {
        let known = meta.devices
        func name(_ id: Data) -> String? {
            return known.first(where: { $0.id == id })?.name
        }
        func names(_ ids: [Data]) -> String? {
            let result = ids.compactMap(name).filter { !$0.isEmpty }
            return result.isEmpty ? nil : result.joined(separator: ", ")
        }
        switch event {
        case let .devices(devices):
            meta.devices = devices.map { device in
                return TGHubSyncDevice(id: device.id, name: device.session.deviceModel, platform: device.session.platform, created: Int32(clamping: device.session.created), apiId: device.session.apiId, joined: Int32(clamping: device.joinedMs / 1000), isThis: device.this, isConnected: device.connected, isPending: device.pending)
            }
        case .synced:
            meta.syncedAt = now
            if meta.needsInvitation {
                meta.needsInvitation = false
                meta.notices.removeAll(where: { $0.kind == .inviteGone })
            }
        case let .recovery(change, by):
            // Also told while this device is being connected, for what was before.
            let hadNotice = meta.notices.contains(where: { $0.kind == .recovery })
            meta.notices.removeAll(where: { $0.kind == .recovery || $0.kind == .recoveryEnded })
            switch change {
            case .set, .replaced:
                TGHubSyncHost.add(TGHubSyncNotice(kind: .recovery, device: names(by), date: now), to: &meta)
            case .dropped, .void:
                if hadNotice || meta.isConnected {
                    TGHubSyncHost.add(TGHubSyncNotice(kind: .recoveryEnded, device: nil, date: now), to: &meta)
                }
            }
        case let .removed(device, _):
            if let device = meta.devices.first(where: { $0.id == device }), !device.isThis {
                TGHubSyncHost.add(TGHubSyncNotice(kind: .removedDevice, device: device.name, date: now), to: &meta)
            }
        case let .warning(warning):
            let notice: TGHubSyncNotice?
            switch warning {
            case .server:
                notice = TGHubSyncNotice(kind: .server, device: nil, date: now)
            case let .restored(moment):
                notice = TGHubSyncNotice(kind: .restored, device: nil, date: moment.map { Int32(clamping: $0 / 1000) } ?? 0)
            case let .moved(host):
                if let moved = tghubSyncMovedHost(from: meta.host, to: host) {
                    meta.host = moved
                }
                notice = nil
            case .noRoom:
                notice = TGHubSyncNotice(kind: .noRoom, device: nil, date: now)
            case .denied:
                notice = TGHubSyncNotice(kind: .denied, device: nil, date: now)
            case let .withheld(device):
                notice = TGHubSyncNotice(kind: .withheld, device: name(device), date: now)
            case let .silent(device):
                notice = TGHubSyncNotice(kind: .silent, device: name(device), date: now)
            case let .notUnderstood(device):
                notice = TGHubSyncNotice(kind: .notUnderstood, device: name(device), date: now)
            case let .notRemoved(device):
                notice = TGHubSyncNotice(kind: .notRemoved, device: name(device), date: now)
            case .noSnapshot:
                notice = TGHubSyncNotice(kind: .noSnapshot, device: nil, date: now)
            case .clock:
                notice = TGHubSyncNotice(kind: .clock, device: nil, date: now)
            case let .unreadable(device):
                notice = TGHubSyncNotice(kind: .unreadable, device: name(device), date: now)
            case let .stillCounts(device):
                notice = TGHubSyncNotice(kind: .stillCounts, device: name(device), date: now)
            case let .contradicts(_, by):
                notice = TGHubSyncNotice(kind: .contradicts, device: name(by), date: now)
            case let .leftOut(devices):
                notice = TGHubSyncNotice(kind: .leftOut, device: names(devices), date: now)
            case let .alsoRemoved(devices):
                notice = TGHubSyncNotice(kind: .alsoRemoved, device: names(devices), date: now)
            case let .nothingSince(device):
                notice = TGHubSyncNotice(kind: .nothingSince, device: name(device), date: now)
            case .unsent:
                notice = TGHubSyncNotice(kind: .unsent, device: nil, date: now)
            case .inviteGone:
                // The server was restored from a backup that does not know this account.
                if meta.isConnected {
                    meta.needsInvitation = true
                    meta.notices.removeAll(where: { $0.kind == .denied })
                }
                notice = TGHubSyncNotice(kind: .inviteGone, device: nil, date: now)
            case .notConnected:
                notice = nil
            }
            // While a device is being connected, its problems are told at once.
            if let notice, meta.isConnected {
                TGHubSyncHost.add(notice, to: &meta)
            }
        default:
            break
        }
    }

    private static func add(_ notice: TGHubSyncNotice, to meta: inout TGHubSyncMeta) {
        if meta.notices.contains(where: { $0.kind == notice.kind && $0.device == notice.device }) {
            return
        }
        meta.notices.append(notice)
        if meta.notices.count > TGHubSyncHost.maxNotices {
            meta.notices.removeFirst(meta.notices.count - TGHubSyncHost.maxNotices)
        }
    }

    /// What is only shown, or answered at once. The result ends the connecting.
    private func tell(_ event: TGHubSyncEvent) -> TGHubSyncJoinProblem? {
        switch event {
        case .synced:
            self.isSynced = true
        case let .code(code, untilMs):
            self.state.pairing = .code(code, until: Int32(clamping: untilMs / 1000))
        case let .asks(session):
            self.state.pairing = .asks(name: session.deviceModel, platform: session.platform, created: Int32(clamping: session.created))
        case .paired:
            if self.joining == nil {
                self.state.pairing = self.state.pairing == .idle ? .idle : .done
            }
        case let .pairingFailed(failure):
            if self.joining != nil {
                return .pairing(failure)
            }
            if self.state.pairing != .idle {
                self.state.pairing = .failed(failure)
            }
        case let .usage(usage):
            self.usage = usage
        case let .uploaded(file):
            self.uploads.removeValue(forKey: file.target)
        case let .part(blob, offset, data):
            for download in self.downloads.values {
                if let file = download.file, file.blob == blob, file.size > 0 {
                    download.subscriber.putNext(.progressUpdated(Float(Double(offset + UInt64(data.count)) / Double(file.size))))
                }
            }
        case let .merged(merged):
            self.forgetUploads(erasedBy: merged.body)
        case let .erased(merged):
            self.forgetUploads(erasedBy: merged.body)
        case let .hidden(key):
            self.forgetUploads(where: { $0.message == key })
        case let .gone(lost, _):
            switch lost {
            case let .message(target), let .file(target):
                self.uploads.removeValue(forKey: target)
            case .seen, .setting:
                break
            }
        case let .downloaded(file):
            if let download = self.downloads[file.target], download.file?.blob == file.blob {
                if self.parts.isWhole(file.blob) {
                    self.downloads.removeValue(forKey: file.target)
                    // Before the next message with the same file gets its first piece: no task has been started yet.
                    self.deliver(self.takeFile(file.blob), to: download.subscriber)
                } else if download.isAsked {
                    // Its beginning went with a download that had ended before: once more, from the beginning.
                    self.ask(download)
                }
            }
        case let .fileFailed(target, failure):
            // It does not say of which file: of the one that was uploaded, or of the one that was coming.
            if failure.mayBeOfUpload {
                self.uploads.removeValue(forKey: target)
            }
            if failure.mayBeOfDownload, let download = self.downloads[target], download.isAsked {
                self.downloads.removeValue(forKey: target)
                if let file = download.file {
                    self.removeParts(file.blob)
                }
                download.subscriber.putError(.generic)
            }
        case let .warning(warning):
            guard let joining = self.joining else {
                break
            }
            switch warning {
            case .server:
                return .server
            case .denied:
                return .denied
            case .inviteGone:
                if joining.usesMember, let token = joining.invitation.token {
                    self.joining?.usesMember = false
                    self.call(.create(invite: token, member: nil, session: joining.session))
                    break
                }
                return .invitation
            default:
                break
            }
        case .stopped:
            if self.isLeaving {
                self.isLeaving = false
            }
        default:
            break
        }
        return nil
    }

    // MARK: - Tasks

    private func start(_ task: TGHubSyncTask) {
        if let replaced = task.replaces {
            self.tasks.removeValue(forKey: replaced)?.dispose()
        }
        let id = task.id
        switch task.action {
        case let .send(body, timeout):
            guard let host = self.meta?.host, let url = tghubSyncServerUrl(host: host) else {
                self.tasks[id] = EmptyDisposable
                self.queue.justDispatch { [weak self] in
                    self?.answer(id, nil)
                }
                return
            }
            let network = self.network
            self.tasks[id] = ActionDisposable {
                network.cancel(id: id)
            }
            let countedTimeout = self.isPairing && timeout < TGHubSyncProgress.largeTimeout ? TGHubSyncProgress.plainTimeout : timeout
            network.send(id: id, url: url, body: body, timeout: timeout, completion: { [weak self] data, fault in
                guard let self, self.tasks[id] != nil else {
                    return
                }
                let heard: Heard
                if let fault {
                    // Without an answer, and without a network.
                    let isNetworkOff = !self.isOnline && data == nil && fault.kind == .noAnswer
                    heard = .failed(isNetworkOff ? TGHubSyncFault(.noNetwork, fault.detail) : fault, timeout: countedTimeout)
                } else {
                    heard = data == nil ? .nothing : .answered(timeout: countedTimeout)
                }
                let isUnreachable = data == nil
                if self.isUnreachable != isUnreachable {
                    self.isUnreachable = isUnreachable
                    self.publish()
                }
                self.answer(id, data, heard: heard)
            })
        case let .load(keys):
            guard let wrapping = self.wrapping else {
                return
            }
            self.tasks[id] = (self.postbox.transaction { transaction -> Data? in
                guard let rows = transaction.tghubSyncRows else {
                    return nil
                }
                return TGHubSyncTask.loaded(keys.map { key -> Data? in
                    guard let row = rows.get(TGHubSyncRow.engine + key), let kind = row.first else {
                        return nil
                    }
                    let value = Data(row.dropFirst())
                    return UInt64(kind) == TGHubSyncChange.Kind.secret.rawValue ? wrapping.unwrap(value, row: key) : value
                })
            }
            |> deliverOn(self.queue)).start(next: { [weak self] data in
                self?.answer(id, data)
            })
        case let .read(upload, blob, offset, length):
            guard let upload else {
                let directory = self.directory
                self.tasks[id] = (Signal<Data?, NoError> { subscriber in
                    subscriber.putNext(TGHubSyncFiles.readPart(directory: directory, blob: blob, offset: offset, length: length))
                    subscriber.putCompletion()
                    return EmptyDisposable
                }
                |> runOn(Queue.concurrentDefaultQueue())
                |> deliverOn(self.queue)).start(next: { [weak self] data in
                    self?.answer(id, data)
                })
                return
            }
            let history = self.history
            self.tasks[id] = (self.postbox.transaction { transaction -> String? in
                return history.syncApplier(transaction: transaction)?.uploadSource(upload)?.path
            }
            |> deliverOn(Queue.concurrentDefaultQueue())
            |> map { path -> Data? in
                guard let path, let data = MediaBoxContent.read(path: path, offset: Int64(clamping: offset), count: Int64(length)), !data.isEmpty else {
                    return nil
                }
                return data
            }
            |> deliverOn(self.queue)).start(next: { [weak self] data in
                self?.answer(id, data)
            })
        }
    }

    private func answer(_ id: UInt64, _ data: Data?, heard: Heard? = nil) {
        guard self.tasks.removeValue(forKey: id) != nil else {
            return
        }
        self.call(.answer(task: id, result: data), heard: heard)
    }

    // MARK: - How it goes

    private var now: Int32 {
        return Int32(clamping: Int64(self.telegramNetwork.globalTime))
    }

    /// The engine waits for news again, and has read nothing new just now. If it has, there may be more: it does not say.
    private static func waitsForNews(_ outputs: [TGHubSyncOutput]) -> Bool {
        let hasRead = outputs.contains(where: { $0.changes.contains(where: { $0.key.first == TGHubSyncHost.logRow }) })
        return !hasRead && outputs.contains(where: { output in
            return output.tasks.contains(where: { task in
                if case let .send(_, timeout) = task.action {
                    return TGHubSyncProgress.isNews(timeout)
                }
                return false
            })
        })
    }

    /// After what the engine has told is saved, and before its next tasks start.
    private func follow(_ outputs: [TGHubSyncOutput], of call: Call, refusal: TGHubSyncEngineError?, hasLostPieces: Bool) {
        let now = self.now
        if call.asksAnew {
            self.progress.asksAnew()
        }
        if refusal == nil, let pairs = call.pairs {
            self.isPairing = pairs
        }
        switch call.heard {
        case let .answered(timeout):
            self.progress.answered(timeout: timeout, isAll: TGHubSyncHost.waitsForNews(outputs), now: now)
        case let .failed(fault, timeout):
            self.progress.failed(fault, timeout: timeout, now: now)
        case .nothing:
            self.progress.asksAnew()
        case nil:
            break
        }
        for output in outputs {
            for event in output.events {
                switch event {
                case .synced:
                    self.progress.synced()
                case .paired, .pairingFailed, .stopped:
                    self.isPairing = false
                case let .fileFailed(_, failure):
                    switch failure {
                    case .gone:
                        // The server's own.
                        break
                    case .wrong:
                        self.progress.error(TGHubSyncFault(.other, TGHubSyncFault.Detail.fileWrong), now: now)
                    case .unreadable:
                        self.progress.error(TGHubSyncFault(.file, TGHubSyncFault.Detail.fileRead), now: now)
                    }
                case let .warning(warning):
                    // While this device is being connected, it is told at once why it cannot be.
                    if self.meta?.isConnected ?? false, let fault = TGHubSyncFault(warning) {
                        self.progress.refused(fault, now: now)
                    }
                default:
                    break
                }
            }
        }
        if hasLostPieces {
            self.progress.error(TGHubSyncFault(.file, TGHubSyncFault.Detail.fileWrite), now: now)
        }
        if let last = outputs.last {
            self.progress.saved(queued: last.queued, hasMore: !self.outboxIsEmpty || self.isReadingOutbox, now: now)
        }
        self.keepProgress()
    }

    /// Not more often than once a minute.
    private func keepProgress() {
        let uptime = ProcessInfo.processInfo.systemUptime
        if let keptAt = self.progressKeptAt, uptime - keptAt < 60.0 {
            return
        }
        guard self.meta?.isConnected ?? false, let data = self.progress.kept(now: self.now), data != self.keptProgress else {
            return
        }
        self.keptProgress = data
        self.progressKeptAt = uptime
        let _ = self.postbox.transaction({ transaction -> Void in
            // The connection may have ended meanwhile.
            if let rows = transaction.tghubSyncRows, tghubSyncActiveAccount(transaction) != nil {
                rows.set(TGHubSyncRow.progress, data)
            }
        }).start()
    }

    private func readProgress(_ saved: Data?) {
        if self.progressIsRead {
            return
        }
        self.progressIsRead = true
        self.keptProgress = saved
        self.progress = saved.map { TGHubSyncProgress(kept: $0) } ?? TGHubSyncProgress()
    }

    /// It belongs to a connection that is no more.
    private func forgetProgress() {
        self.progress = TGHubSyncProgress()
        self.progressIsRead = true
        self.keptProgress = nil
        self.progressKeptAt = nil
    }

    /// Tells them at once, and then when something has changed, at most once a second. Nobody is asked for anything.
    func watchFacts(_ f: @escaping (TGHubSyncFacts) -> Void) -> Disposable {
        let queue = self.queue
        let index = self.watchers.add(f)
        self.tellFacts()
        return ActionDisposable { [weak self] in
            queue.async {
                self?.watchers.remove(index)
            }
        }
    }

    private func factsChanged() {
        guard !self.watchers.isEmpty, self.factsTimer == nil else {
            return
        }
        let pause = self.factsPauseEnd - ProcessInfo.processInfo.systemUptime
        let timer = SwiftSignalKit.Timer(timeout: max(0.05, pause), repeat: false, completion: { [weak self] in
            guard let self else {
                return
            }
            self.factsTimer = nil
            self.tellFacts()
        }, queue: self.queue)
        self.factsTimer = timer
        timer.start()
    }

    private func tellFacts() {
        self.factsPauseEnd = ProcessInfo.processInfo.systemUptime + 1.0
        // What is saved of the connection may be unreadable: the records and files wait all the same.
        guard self.meta?.isConnected ?? self.cannotOpen else {
            self.tellFacts(records: 0, uploads: 0, downloads: 0)
            return
        }
        // Counted in the database, which has it also while the engine is closed.
        let countsQueue = self.engine == nil
        let downloadsMedia = self.meta?.downloadsMedia ?? true
        let history = self.history
        let _ = (self.postbox.transaction { transaction -> (waiting: (records: Int, uploads: Int), downloads: Int, duration: Double) in
            let start = ProcessInfo.processInfo.systemUptime
            guard let applier = history.syncApplier(transaction: transaction) else {
                return (waiting: (records: 0, uploads: 0), downloads: 0, duration: 0.0)
            }
            let waiting = applier.waitingToUpload(countsQueue: countsQueue)
            let downloads = applier.waitingToDownload(byThemselves: downloadsMedia)
            return (waiting: waiting, downloads: downloads.count, duration: ProcessInfo.processInfo.systemUptime - start)
        }
        |> deliverOn(self.queue)).start(next: { [weak self] counted in
            guard let self else {
                return
            }
            // With a great deal waiting, the database has other things to do than count.
            self.factsPauseEnd = max(self.factsPauseEnd, ProcessInfo.processInfo.systemUptime + counted.duration * 20.0)
            self.tellFacts(records: counted.waiting.records + Int(self.queued), uploads: counted.waiting.uploads, downloads: counted.downloads)
        })
    }

    private func tellFacts(records: Int, uploads: Int, downloads: Int) {
        var facts = TGHubSyncFacts()
        facts.now = self.now
        facts.status = self.state.status
        facts.stop = self.state.stop
        facts.cannotOpen = self.state.cannotOpen
        facts.syncedAt = self.progress.syncedAt
        facts.failure = self.progress.failure(now: facts.now)
        // Both change while the other is being counted.
        facts.records = facts.status == .upToDate ? 0 : records
        facts.uploads = self.state.uploadsMedia ? uploads : 0
        facts.downloads = downloads
        if let usage = self.usage {
            facts.media = Int64(clamping: usage.blobs)
            facts.texts = Int64(clamping: usage.text)
            facts.used = Int64(clamping: usage.userLimit == nil ? usage.blobs &+ usage.text : usage.user)
            facts.limit = usage.userLimit.map { Int64(clamping: $0) }
        }
        facts.devices = self.state.devices.filter { $0.isConnected }.count
        facts.hasSettings = self.meta != nil
        facts.uploadsMedia = self.state.uploadsMedia
        facts.wifiOnly = self.state.wifiOnly
        facts.downloadsMedia = self.state.downloadsMedia
        facts.notices = self.state.notices.map(\.kind)
        for watcher in self.watchers.copyItems() {
            watcher(facts)
        }
    }

    // MARK: - The outbox

    private struct Waiting {
        var commands: [Data] = []
        var keys: [Data] = []
        var upload: (key: Data, target: TGHubSyncTarget, path: String, again: Bool)?
    }

    private func readOutbox() {
        guard case .open = self.phase, !self.isReadingOutbox, !self.outboxIsEmpty, self.queued <= TGHubSyncHost.maxQueued else {
            return
        }
        self.isReadingOutbox = true
        // Before reading: whatever comes later is read again.
        self.outboxIsEmpty = true
        let history = self.history
        let generation = self.generation
        let _ = (self.postbox.transaction { transaction -> Waiting in
            var result = Waiting()
            guard let applier = history.syncApplier(transaction: transaction) else {
                return result
            }
            for row in applier.rows.rows(prefix: TGHubSyncRow.outbox, limit: 32) {
                if let item = try? JSONDecoder().decode(TGHubSyncOutboxItem.self, from: row.value) {
                    if case .upload = item.kind {
                        if !result.keys.isEmpty {
                            break
                        }
                        if let data = item.data, let target = try? TGHubSyncTarget.tghubSyncDecoded(data), let path = applier.uploadSource(target) {
                            result.upload = (key: row.key, target: target, path: path, again: item.again)
                            break
                        }
                    }
                    result.commands.append(contentsOf: applier.commands(for: item))
                }
                result.keys.append(row.key)
                if result.commands.count >= 64 {
                    break
                }
            }
            return result
        }
        |> deliverOn(self.queue)).start(next: { [weak self] waiting in
            guard let self else {
                return
            }
            guard self.generation == generation else {
                self.isReadingOutbox = false
                self.outboxIsEmpty = false
                self.pump()
                return
            }
            if let upload = waiting.upload {
                self.outboxIsEmpty = false
                self.prepareUpload(key: upload.key, target: upload.target, path: upload.path, again: upload.again)
                return
            }
            self.isReadingOutbox = false
            if waiting.keys.isEmpty {
                self.publish()
                if self.outboxIsEmpty {
                    self.checkRest()
                } else {
                    // Something came while it was being read.
                    self.pump()
                }
                return
            }
            self.outboxIsEmpty = false
            self.calls.append(Call(commands: waiting.commands, outboxKeys: waiting.keys, completion: nil))
            self.pump()
        })
    }

    /// Uploads the engine was told of since the start and has not ended, and whether they take the place of another file.
    private var uploads: [TGHubSyncTarget: (content: Data, again: Bool)] = [:]

    private func prepareUpload(key: Data, target: TGHubSyncTarget, path: String, again: Bool) {
        let generation = self.generation
        let history = self.history
        let postbox = self.postbox
        let _ = (Signal<(size: UInt64, content: Data)?, NoError> { subscriber in
            subscriber.putNext(TGHubSyncFiles.hash(path: path))
            subscriber.putCompletion()
            return EmptyDisposable
        }
        |> runOn(Queue.concurrentBackgroundQueue())
        |> mapToSignal { file -> Signal<(file: (size: UInt64, content: Data)?, replaces: Bool), NoError> in
            guard let file else {
                return .single((file: nil, replaces: false))
            }
            // Another device may have passed on a smaller one while this was being read. If it does so after this, the row
            // of the server's file puts ours into the outbox once more (`compareOwnFile`).
            return postbox.transaction { transaction -> (file: (size: UInt64, content: Data)?, replaces: Bool) in
                return (file: file, replaces: history.syncApplier(transaction: transaction)?.replacesFile(target, size: file.size) ?? false)
            }
        }
        |> deliverOn(self.queue)).start(next: { [weak self] file, replaces in
            guard let self else {
                return
            }
            self.isReadingOutbox = false
            guard self.generation == generation else {
                self.pump()
                return
            }
            var commands: [Data] = []
            // The engine leaves the smaller file on the server until this one has been uploaded, so waiting costs nothing. The
            // file is still marked as new, and `applyUploads` comes back to it.
            let waits = replaces && !again && !self.allowsUploads
            if let file, !waits {
                let running = self.uploads[target]
                if again || running?.content != file.content || (replaces && !(running?.again ?? false)) {
                    self.uploads[target] = (content: file.content, again: again || replaces)
                    commands.append(TGHubSyncCommand.upload(target: target, size: file.size, content: file.content, again: again || replaces).encoded())
                }
            }
            self.calls.append(Call(commands: commands, outboxKeys: [key], completion: nil))
            self.pump()
        })
    }

    private func applyUploads() {
        guard case .open = self.phase, let meta = self.meta else {
            return
        }
        let allowed = meta.uploadsMedia && (self.isOnWifi || !meta.wifiOnly)
        if self.allowsUploads != allowed {
            self.allowsUploads = allowed
            self.call(.uploads(allowed))
            if allowed {
                let history = self.history
                let _ = (self.postbox.transaction { transaction -> Void in
                    history.syncApplier(transaction: transaction)?.passOwnFiles()
                }).start()
            }
        }
    }

    // MARK: - Now and then

    /// The read marks set on this device are passed on once they have stayed where they are for a moment.
    private func watchMarks() {
        self.marksDisposable?.dispose()
        self.marksDisposable = (self.postbox.preferencesView(keys: [TGHubReadMarksKeys.account])
        |> map { view -> TGHubReadMarks in
            return view.values[TGHubReadMarksKeys.account]?.get(TGHubReadMarks.self) ?? TGHubReadMarks()
        }
        |> distinctUntilChanged
        |> deliverOn(self.queue)).start(next: { [weak self] _ in
            self?.marksHaveMoved()
        })
    }

    private func marksHaveMoved() {
        let now = ProcessInfo.processInfo.systemUptime
        let movedAt = self.marksMovedAt ?? now
        self.marksMovedAt = movedAt
        self.marksTimer?.invalidate()
        let timer = SwiftSignalKit.Timer(timeout: tghubSyncMarksDelay(sinceFirstMove: now - movedAt), repeat: false, completion: { [weak self] in
            self?.passNews()
        }, queue: self.queue)
        self.marksTimer = timer
        timer.start()
    }

    /// After the read marks have moved, and when the application comes to the foreground or leaves it. With the marks goes,
    /// once a day, what there is here.
    private func passNews() {
        self.marksTimer?.invalidate()
        self.marksTimer = nil
        self.marksMovedAt = nil
        self.saveMembers()
        guard case .open = self.phase else {
            return
        }
        let history = self.history
        let now = Int32(clamping: Int64(self.telegramNetwork.globalTime))
        let wantsHeld = (self.meta?.heldAt ?? 0) <= now - 24 * 60 * 60
        let _ = (self.postbox.transaction { transaction -> TGHubSyncMeta? in
            guard let applier = history.syncApplier(transaction: transaction) else {
                return nil
            }
            tghubSyncEnqueue(applier.newSeenMarks(), transaction: transaction)
            guard wantsHeld, var meta = TGHubSyncMeta.read(applier.rows) else {
                return nil
            }
            tghubSyncEnqueue([.command(.held(applier.held()))], transaction: transaction)
            meta.heldAt = now
            meta.write(applier.rows)
            return meta
        }
        |> deliverOn(self.queue)).start(next: { [weak self] meta in
            guard let self, let meta, self.meta != nil else {
                return
            }
            self.meta?.heldAt = meta.heldAt
        })
    }

    private enum HiddenAction {
        case none
        /// The `id` of the chosen ones; nil: all.
        case bringBack(Set<Data>?)
        case delete(Set<Data>?)
        case keepTerms
    }

    /// What waits for the user: records hidden with a disconnected device, Ghost Mode turned off elsewhere, and the terms.
    /// Also without a connection: what was hidden before it ended is still here.
    private func checkRows(_ action: HiddenAction = .none) {
        let history = self.history
        let _ = (self.postbox.transaction { transaction -> (gone: TGHubSyncGoneSummary, ghostOffWaits: Bool, termsAreHeld: Bool) in
            guard let rows = transaction.tghubSyncRows else {
                return (gone: TGHubSyncGoneSummary(), ghostOffWaits: false, termsAreHeld: false)
            }
            var applier = TGHubSyncApplier(history: history, transaction: transaction, rows: rows, downloadsMedia: false, isRepeating: false)
            switch action {
            case .none:
                break
            case let .bringBack(keys):
                applier.bringBack(keys)
            case let .delete(keys):
                applier.deleteGone(keys)
            case .keepTerms:
                rows.remove(TGHubSyncRow.termsHeld)
            }
            if tghubSyncActiveAccount(transaction) == nil {
                // Records of the former connection whose chat has become known since.
                applier.applyWaiting()
            }
            return (gone: applier.goneSummary, ghostOffWaits: applier.ghostOffWaits, termsAreHeld: rows.get(TGHubSyncRow.termsHeld) != nil)
        }
        |> deliverOn(self.queue)).start(next: { [weak self] value in
            guard let self else {
                return
            }
            self.gone = value.gone
            self.ghostOffWaits = value.ghostOffWaits
            self.termsAreHeld = value.termsAreHeld
            self.publish()
            if case .bringBack = action {
                self.findDownloads()
            }
        })
    }

    func bringBack(_ keys: Set<Data>?) {
        self.checkRows(.bringBack(keys))
    }

    func deleteHidden(_ keys: Set<Data>?) {
        self.checkRows(.delete(keys))
    }

    /// The user has looked at how long messages are kept: things are deleted by age again.
    func keepTerms() {
        self.checkRows(.keepTerms)
    }

    /// How much is hidden that other devices have erased and "Disconnect" would delete.
    func erasedCount(completion: @escaping (Int) -> Void) {
        let history = self.history
        let _ = (self.postbox.transaction { transaction -> Int in
            guard let rows = transaction.tghubSyncRows else {
                return 0
            }
            return TGHubSyncApplier(history: history, transaction: transaction, rows: rows, downloadsMedia: false, isRepeating: false).erasedCount
        }
        |> deliverOn(self.queue)).start(next: { count in
            completion(count)
        })
    }

    func hiddenItems(completion: @escaping ([TGHubSyncHiddenItem]) -> Void) {
        let history = self.history
        let _ = (self.postbox.transaction { transaction -> [TGHubSyncHiddenItem] in
            guard let rows = transaction.tghubSyncRows else {
                return []
            }
            return TGHubSyncApplier(history: history, transaction: transaction, rows: rows, downloadsMedia: false, isRepeating: false).goneItems()
        }
        |> deliverOn(self.queue)).start(next: { items in
            completion(items)
        })
    }

    /// Ghost Mode was turned off here as well.
    func ghostOffWasApplied() {
        self.checkRows()
    }

    /// Records whose chat was not known here when they came.
    private func applyWaiting() {
        let history = self.history
        let _ = (self.postbox.transaction { transaction -> [LocalFileMediaResource] in
            guard var applier = history.syncApplier(transaction: transaction) else {
                return []
            }
            applier.applyWaiting()
            return applier.downloads
        }
        |> deliverOn(self.queue)).start(next: { [weak self] downloads in
            guard let self else {
                return
            }
            self.automaticDownloads.insert(contentsOf: downloads.reversed(), at: 0)
            self.startAutomaticDownloads()
        })
    }

    // MARK: - From the application

    func setForeground(_ value: Bool) {
        if self.isInForeground == value {
            return
        }
        self.isInForeground = value
        if value {
            self.progress.goesOn()
            self.backgroundEnd?.signal()
            self.backgroundEnd = nil
            if case .loading = self.phase, self.meta != nil, self.engine == nil, self.reopenTimer != nil {
                self.reopen(after: 0.1)
            }
        }
        guard case .open = self.phase else {
            if case .joining = self.phase {
                self.listen()
            }
            return
        }
        if value {
            self.isSynced = false
            self.applyWaiting()
            self.passNews()
        } else {
            self.passNews()
            self.finishInBackground()
        }
        self.listen()
        self.publish()
    }

    /// Asks the system for the moment that reading and sending what waits needs.
    private func finishInBackground() {
        #if os(iOS)
        let end = DispatchSemaphore(value: 0)
        self.backgroundEnd?.signal()
        self.backgroundEnd = end
        let time = TGHubSyncHost.backgroundTime
        self.backgroundUntil = self.telegramNetwork.globalTime + time
        ProcessInfo.processInfo.performExpiringActivity(withReason: "TGHub Sync", using: { isExpiring in
            if isExpiring {
                end.signal()
            } else {
                let _ = end.wait(timeout: .now() + time)
            }
        })
        #endif
    }

    private func checkRest() {
        guard let end = self.backgroundEnd, !self.isBusy, self.calls.isEmpty, self.tasks.isEmpty, !self.isReadingOutbox else {
            return
        }
        if self.queued != 0, !self.isUnreachable, let wakeAt = self.wakeAt, wakeAt < self.backgroundUntil {
            // Something still goes in this time: read marks have to wait a little after the last ones.
            return
        }
        self.backgroundEnd = nil
        end.signal()
    }

    func setNetworkType(isOnline: Bool, isOnWifi: Bool) {
        let cameBack = isOnline && (!self.isOnline || self.isOnWifi != isOnWifi)
        self.isOnline = isOnline
        self.isOnWifi = isOnWifi
        self.applyUploads()
        if cameBack {
            self.listen()
        }
        self.startAutomaticDownloads()
        self.publish()
    }

    /// A server that was out of reach may be there again as well. Otherwise the engine goes on as it does, and so it does
    /// when Telegram comes and goes: each such attempt makes its pauses begin anew.
    func telegramIsReached() {
        let now = ProcessInfo.processInfo.systemUptime
        guard self.isUnreachable, self.engine != nil, now - (self.reachedAt ?? -60.0) >= 60.0 else {
            return
        }
        self.reachedAt = now
        self.tryNow()
    }

    func setRoute(_ route: TGHubSyncRoute) {
        if self.network.route == route {
            return
        }
        self.network.setRoute(route)
        self.listen()
        self.publish()
    }

    // MARK: - From the Sync screen

    /// Shows a code for another device. `insists`: the user was warned after three failures.
    func invite(insists: Bool) {
        self.state.pairing = .starting
        self.publish()
        self.call(.invite(insists), completion: { [weak self] error in
            guard let self, let error else {
                return
            }
            if error == TGHubSyncEngineError.tooManyAttempts {
                self.state.pairing = .tooManyAttempts
            } else if error == TGHubSyncEngineError.tooYoung {
                self.state.pairing = .tooYoung
            } else {
                self.state.pairing = .unavailable
            }
            self.publish()
        })
    }

    func approve(_ value: Bool) {
        self.call(.approve(value))
    }

    func stopPairing() {
        let wasActive: Bool
        switch self.state.pairing {
        case .starting, .code, .asks:
            wasActive = true
        case .idle, .done, .failed, .tooManyAttempts, .tooYoung, .unavailable:
            wasActive = false
        }
        self.state.pairing = .idle
        self.publish()
        if wasActive {
            self.call(.stopPairing)
        }
    }

    /// `since`: what it wrote after this moment is taken back on all devices.
    func revoke(_ device: Data, sessionHasEnded: Bool, since: Int32?, completion: @escaping (TGHubSyncRevokeProblem?) -> Void) {
        self.call(.revoke(device: device, ended: sessionHasEnded, sinceMs: since.map { UInt64(clamping: $0) * 1000 }), completion: { [weak self] error in
            guard let self else {
                return
            }
            guard let error else {
                // The engine does the rest by itself, also after the next start.
                self.updateMeta({ meta in
                    if meta.stop == .fork {
                        // The engine goes on by itself, and stops again if the reason is still there.
                        meta.stop = nil
                        meta.stopDevice = nil
                    }
                })
                completion(nil)
                return
            }
            if error == TGHubSyncEngineError.tooYoung {
                completion(.tooYoung)
            } else if error == TGHubSyncEngineError.notKnown {
                completion(.notKnown)
            } else {
                completion(.failed)
            }
        })
    }

    /// Nothing is deleted before the server knows. `withoutWaiting`: the user does not want to wait for it any longer.
    /// `deletesErased`: what others have erased goes too, which the user was told; nil: as decided before.
    func leave(withoutWaiting: Bool, deletesErased: Bool?) {
        if withoutWaiting || self.engine == nil {
            switch self.phase {
            case .open, .loading:
                self.end(stop: nil, deletesErased: deletesErased)
            case .off, .joining:
                break
            }
            return
        }
        self.isLeaving = true
        self.publish()
        // Saved first: the server may only take it after the next start.
        self.updateMeta({ meta in
            meta.deletesErased = deletesErased ?? meta.deletesErased
        }, completion: { [weak self] in
            guard let self else {
                return
            }
            self.call(.leave, completion: { [weak self] error in
                guard let self, error != nil, self.isLeaving else {
                    return
                }
                self.isLeaving = false
                self.updateMeta({ meta in
                    meta.deletesErased = nil
                })
            })
            self.listen()
        })
    }

    /// Tries again after the server has shown devices different things.
    func resume() {
        guard case .open = self.phase, self.meta?.stop == .fork else {
            return
        }
        self.updateMeta({ meta in
            meta.stop = nil
            meta.stopDevice = nil
        }, completion: { [weak self] in
            guard let self else {
                return
            }
            self.isSynced = false
            self.call(.resume)
            self.listen()
        })
    }

    /// The server does not know this account any more and wants another invitation; nothing saved is lost.
    func renew(_ invitation: TGHubSyncInvitation) {
        guard case .open = self.phase, let meta = self.meta, meta.needsInvitation, meta.serverKey == invitation.serverKey, let token = invitation.token else {
            return
        }
        // The engine only takes the token over: this device has its name there already.
        let this = meta.devices.first(where: { $0.isThis })
        let session = TGHubSyncSession(hash: 0, created: UInt64(clamping: this?.created ?? 0), apiId: this?.apiId ?? 0, platform: this?.platform ?? "", deviceModel: this?.name ?? "")
        self.updateMeta({ meta in
            meta.needsInvitation = false
            meta.host = invitation.host
            meta.notices.removeAll(where: { $0.kind == .inviteGone })
        }, completion: { [weak self] in
            // If it is refused as well, the engine says so again.
            self?.call(.create(invite: token, member: nil, session: session))
            self?.listen()
        })
    }

    /// The screen has been opened: the server is asked at once, however long the pause after the failures before is by now.
    func tryNow() {
        switch self.phase {
        case .loading:
            if self.meta != nil, self.engine == nil, self.reopenTimer != nil {
                self.reopen(after: 0.1)
            }
        case .joining, .open:
            self.listen()
            self.publish()
        case .off:
            break
        }
    }

    func requestUsage() {
        guard case .open = self.phase else {
            return
        }
        self.call(.usage)
    }

    // MARK: - Downloads

    private func findDownloads() {
        guard case .open = self.phase, let meta = self.meta else {
            return
        }
        let downloadsMedia = meta.downloadsMedia
        let history = self.history
        let _ = (self.postbox.transaction { transaction -> (downloads: [LocalFileMediaResource], rescues: [LocalFileMediaResource], wanted: [LocalFileMediaResource]) in
            guard let applier = history.syncApplier(transaction: transaction) else {
                return (downloads: [], rescues: [], wanted: [])
            }
            applier.settleReplacements()
            return (downloads: downloadsMedia ? applier.missingDownloads() : [], rescues: applier.missingRescues(), wanted: applier.wantedFiles())
        }
        |> deliverOn(self.queue)).start(next: { [weak self] found in
            guard let self else {
                return
            }
            self.automaticDownloads = found.downloads
            self.rescues = found.rescues
            self.factsChanged()
            if case .open = self.phase, let meta = self.meta, meta.stop == nil {
                // On any network, as the user wanted. One that somebody waits for is left alone: a second one would go on after
                // the user has stopped it.
                for resource in found.wanted where !self.downloads.values.contains(where: { $0.fileId == resource.fileId }) {
                    self.startAutomaticDownload(resource)
                }
            }
            self.startAutomaticDownloads()
        })
    }

    /// The files of these media are on the screen now: they are loaded before all others.
    func show(_ fileIds: Set<Int64>) {
        let added = fileIds.subtracting(self.shown)
        self.shown = fileIds
        guard case .open = self.phase, !added.isEmpty else {
            return
        }
        for download in self.downloads.values where added.contains(download.fileId) {
            if let file = download.file {
                self.call(.download(file))
            }
        }
        self.startAutomaticDownloads()
    }

    private func startAutomaticDownloads() {
        guard case .open = self.phase, let meta = self.meta, meta.stop == nil, self.isOnWifi || !meta.wifiOnly else {
            return
        }
        if meta.downloadsMedia {
            let (first, others) = tghubSyncShownFirst(self.automaticDownloads, fileId: { $0.fileId }, shown: self.shown)
            self.automaticDownloads = others
            // However many are being loaded already.
            for resource in first {
                self.startAutomaticDownload(resource)
            }
        }
        while self.activeAutomaticDownloads.count < TGHubSyncHost.maxAutomaticDownloads {
            if !self.rescues.isEmpty {
                self.startAutomaticDownload(self.rescues.removeFirst())
            } else if meta.downloadsMedia && !self.automaticDownloads.isEmpty {
                self.startAutomaticDownload(self.automaticDownloads.removeFirst())
            } else {
                break
            }
        }
    }

    private func startAutomaticDownload(_ resource: LocalFileMediaResource) {
        let id = resource.fileId
        if self.activeAutomaticDownloads[id] != nil {
            return
        }
        let disposable = MetaDisposable()
        self.activeAutomaticDownloads[id] = disposable
        disposable.set((self.postbox.mediaBox.fetchedResource(resource, parameters: nil)
        |> deliverOn(self.queue)).start(error: { [weak self] _ in
            self?.automaticDownloadEnded(id)
        }, completed: { [weak self] in
            self?.settleReplacements()
            self?.automaticDownloadEnded(id)
        }))
    }

    /// Something has been loaded: perhaps the larger file of something that is here already.
    private func settleReplacements() {
        let history = self.history
        let _ = (self.postbox.transaction { transaction -> Void in
            history.syncApplier(transaction: transaction)?.settleReplacements()
        }).start()
    }

    private func automaticDownloadEnded(_ id: Int64) {
        self.activeAutomaticDownloads.removeValue(forKey: id)
        self.factsChanged()
        // Still there if the file was here already.
        self.dropReady(id)
        // Not at once: an error would otherwise go through all of them in this very call.
        self.queue.justDispatch { [weak self] in
            self?.startAutomaticDownloads()
        }
    }

    /// Whether nobody waits for the file: it is neither on the screen nor asked for by the user.
    private func isUnhurried(_ fileId: Int64) -> Bool {
        return self.activeAutomaticDownloads[fileId] != nil && !self.shown.contains(fileId)
    }

    /// The MediaBox wants a local file that is not here (Account.swift, `setupAccount`): perhaps it is on the server.
    /// The result ends the download.
    func download(_ resource: LocalFileMediaResource, subscriber: Subscriber<MediaResourceDataFetchResult, MediaResourceDataFetchError>) -> Disposable {
        let queue = self.queue
        let id = self.nextDownloadId
        self.nextDownloadId += 1
        let lookup = MetaDisposable()
        self.lookUp(id: id, resource: resource, subscriber: subscriber, lookup: lookup)
        return ActionDisposable { [weak self] in
            queue.async {
                lookup.dispose()
                guard let self else {
                    return
                }
                let wasEarly = self.earlyDownloads.removeValue(forKey: id) != nil
                let wasLookedUp = self.lookups.remove(id) != nil
                let item = self.downloads.first(where: { $0.value.id == id })
                guard wasEarly || wasLookedUp || item != nil else {
                    // It has ended by itself. The MediaBox takes a file that has come over on a queue of its own; until it has,
                    // or could not, the file is still wanted.
                    self.postbox.mediaBox.dataQueue.async {
                        queue.async {
                            self.forgetWanted(resource, isAsked: true)
                        }
                    }
                    return
                }
                if let item {
                    self.downloads.removeValue(forKey: item.key)
                    self.cancelDownload(item.key)
                    if let file = item.value.file {
                        self.removeParts(file.blob)
                    }
                }
                self.forgetWanted(resource, isAsked: item != nil)
                self.freeAutomaticDownload(resource.fileId)
            }
        }
    }

    /// After a download has ended or was stopped: by the user, or by the MediaBox because another file has taken the place of
    /// this one. Then the resource belongs to nothing any more, and the file is still wanted. `isAsked`: the engine was told of
    /// it, and of its end.
    private func forgetWanted(_ resource: LocalFileMediaResource, isAsked: Bool) {
        let _ = (self.postbox.transaction { transaction -> (target: TGHubSyncTarget, blob: Data?)? in
            guard let rows = transaction.tghubSyncRows, let target = TGHubSyncApplier.target(of: resource, rows: rows) else {
                return nil
            }
            rows.remove(TGHubSyncRow.key(TGHubSyncRow.wanted, target))
            let file = rows.get(TGHubSyncRow.key(TGHubSyncRow.file, target)).flatMap { try? TGHubSyncFile.tghubSyncDecoded($0) }
            return (target: target, blob: file?.blob)
        }
        |> deliverOn(self.queue)).start(next: { [weak self] found in
            guard let self, let found, !isAsked, self.downloads[found.target] == nil else {
                return
            }
            // The engine may be loading it since before its start.
            self.cancelDownload(found.target)
            if let blob = found.blob {
                self.removeParts(blob)
            }
        })
    }

    private func lookUp(id: Int64, resource: LocalFileMediaResource, subscriber: Subscriber<MediaResourceDataFetchResult, MediaResourceDataFetchError>, lookup: MetaDisposable) {
        if let ready = self.ready.removeValue(forKey: resource.fileId) {
            self.deliver(ready, to: subscriber)
            return
        }
        if case .loading = self.phase {
            // A photo on the screen right after the start: it is asked for as soon as the engine is open (`begin`).
            self.earlyDownloads[id] = EarlyDownload(resource: resource, subscriber: subscriber, lookup: lookup)
            return
        }
        let history = self.history
        self.lookups.insert(id)
        lookup.set((self.postbox.transaction { transaction -> TGHubSyncFile? in
            guard let applier = history.syncApplier(transaction: transaction), let target = TGHubSyncApplier.target(of: resource, rows: applier.rows) else {
                return nil
            }
            return applier.file(target)
        }
        |> deliverOn(self.queue)).start(next: { [weak self] file in
            guard let self else {
                return
            }
            self.lookups.remove(id)
            guard let file else {
                // It belongs to nothing any more: the next one takes its turn.
                self.freeAutomaticDownload(resource.fileId)
                return
            }
            if let ready = self.ready.removeValue(forKey: resource.fileId) {
                self.deliver(ready, to: subscriber)
                return
            }
            if case .loading = self.phase {
                self.earlyDownloads[id] = EarlyDownload(resource: resource, subscriber: subscriber, lookup: lookup)
                return
            }
            guard case .open = self.phase else {
                return
            }
            let download = Download(id: id, fileId: resource.fileId, isAutomatic: self.activeAutomaticDownloads[resource.fileId] != nil, subscriber: subscriber)
            download.file = file
            self.downloads[file.target] = download
            self.ask(download)
            if self.isUnhurried(resource.fileId) {
                // The engine loads first what was asked for last.
                for other in self.downloads.values where !self.isUnhurried(other.fileId) {
                    if let file = other.file {
                        self.call(.download(file))
                    }
                }
            }
        }))
    }

    /// For one that is coming already this changes nothing. Without an engine it waits for the next one (`begin`).
    private func ask(_ download: Download) {
        guard let file = download.file, self.engine != nil else {
            return
        }
        let id = download.id
        self.call(.download(file), completion: { [weak self] error in
            guard let self, error != nil, !self.dropsCalls, let download = self.downloads[file.target], download.id == id else {
                return
            }
            self.downloads.removeValue(forKey: file.target)
            download.subscriber.putError(.generic)
        })
    }

    /// Moves a file that is here in full away from where the next message with the same one will be loaded to.
    private func takeFile(_ blob: Data) -> TempBoxFile? {
        let path = TGHubSyncFiles.partPath(directory: self.directory, blob: blob)
        let temporary = TempBox.shared.tempFile(fileName: "file")
        let _ = try? FileManager.default.removeItem(atPath: temporary.path)
        if (try? FileManager.default.moveItem(atPath: path, toPath: temporary.path)) != nil {
            return temporary
        }
        TempBox.shared.dispose(temporary)
        return nil
    }

    /// Hands a file that is here in full over to the MediaBox.
    private func deliver(_ file: TempBoxFile?, to subscriber: Subscriber<MediaResourceDataFetchResult, MediaResourceDataFetchError>) {
        if let file {
            subscriber.putNext(.moveTempFile(file: file))
            subscriber.putCompletion()
        } else {
            subscriber.putError(.generic)
        }
    }
}

/// Which of the files that are being loaded lack something: a piece could not be written, or what had come was removed. What
/// follows would only make them look whole, until they come from the beginning again.
struct TGHubSyncParts {
    private var broken = Set<Data>()

    /// Whether a piece is to be written.
    func takes(_ blob: Data, offset: UInt64) -> Bool {
        return offset == 0 || !self.broken.contains(blob)
    }

    /// After a piece that was to be written, and after the file was removed.
    mutating func note(_ blob: Data, isWritten: Bool) {
        if isWritten {
            self.broken.remove(blob)
        } else {
            self.broken.insert(blob)
        }
    }

    func isWhole(_ blob: Data) -> Bool {
        return !self.broken.contains(blob)
    }
}

extension TGHubSyncFault {
    /// What the server refuses; nil: the warning is about something else.
    init?(_ warning: TGHubSyncWarning) {
        switch warning {
        case .server:
            self.init(.notSecure, Detail.otherServer)
        case let .noRoom(limit):
            self.init(.noRoom, Detail.engine + Int32(limit.rawValue))
        case let .denied(denial):
            self.init(.refused, Detail.engine + Int32(denial.rawValue))
        case .inviteGone:
            self.init(.refused, Detail.invitation)
        default:
            return nil
        }
    }
}

extension TGHubSyncFileFailure {
    /// Only what is uploaded is read from here.
    var mayBeOfDownload: Bool {
        return self != .unreadable
    }

    /// Only what is loaded can be gone from the server.
    var mayBeOfUpload: Bool {
        return self != .gone
    }
}

/// How long to wait after a read mark has moved before it is passed on: until it stays where it is, but not for long while
/// the user goes on scrolling. The engine limits how often it is sent.
func tghubSyncMarksDelay(sinceFirstMove: Double) -> Double {
    return max(0.0, min(0.5, 2.0 - sinceFirstMove))
}

/// What is on the screen and the rest, each in its order.
func tghubSyncShownFirst<T>(_ items: [T], fileId: (T) -> Int64, shown: Set<Int64>) -> (first: [T], others: [T]) {
    var first: [T] = []
    var others: [T] = []
    for item in items {
        if shown.contains(fileId(item)) {
            first.append(item)
        } else {
            others.append(item)
        }
    }
    return (first: first, others: others)
}
