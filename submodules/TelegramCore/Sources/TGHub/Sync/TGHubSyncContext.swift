import Foundation
import Postbox
import SwiftSignalKit

// TGHub Sync: carries what TGHub saves between the devices of one account through a server of the user's own choice,
// encrypted end to end. This is what the rest of the application sees of it; the work is done in TGHubSyncHost.swift.

/// Why this device could not be connected.
public enum TGHubSyncJoinProblem: Equatable {
    /// The invitation was used already or is not valid (any more); or there is none in the link.
    case invitation
    /// The code cannot be one.
    case code
    case pairing(TGHubSyncPairingFailure)
    case tooManyAttempts
    /// Whoever answers is not the server of the link, or speaks another version.
    case server
    case denied
    case proxy
    /// Telegram did not say how it lists this session.
    case telegram
    case failed
}

public enum TGHubSyncRevokeProblem {
    /// This device itself was connected less than a day ago.
    case tooYoung
    /// What the device had written by the time to undo from is not known. It can still be disconnected.
    case notKnown
    case failed
}

public struct TGHubSyncState: Equatable {
    public enum Connection: Equatable {
        case loading
        case off
        case joining
        case connected
    }

    public enum Status: Equatable {
        case upToDate
        case syncing
        case unreachable
        case stopped
    }

    /// Another device being connected with the help of this one.
    public enum Pairing: Equatable {
        case idle
        case starting
        case code(String, until: Int32)
        case asks(name: String, platform: String, created: Int32)
        case done
        case failed(TGHubSyncPairingFailure)
        /// Three failures in an hour. The user may insist.
        case tooManyAttempts
        /// This device itself was connected less than a day ago.
        case tooYoung
        case unavailable
    }

    public internal(set) var connection: Connection = .loading
    public internal(set) var status: Status = .syncing
    public internal(set) var host: String?
    public internal(set) var stop: TGHubSyncStopReason?
    public internal(set) var stopWasShown: Bool = true
    /// The device `stop` is about, if it is about one.
    public internal(set) var stopDevice: String?
    /// How many records are hidden after a device was disconnected.
    public internal(set) var hiddenCount: Int = 0
    /// Those devices, as they call themselves.
    public internal(set) var hiddenDevices: [String] = []
    /// The server this device was connected to, while `stop` is told and there is nothing else left of the connection.
    public internal(set) var previousServer: TGHubSyncInvitation?
    /// The server this device is connected to, while that wants another invitation (`renew`).
    public internal(set) var refusedServer: TGHubSyncInvitation?
    public internal(set) var proxyProblem: TGHubSyncProxyProblem?
    public internal(set) var joinProblem: TGHubSyncJoinProblem?
    public internal(set) var devices: [TGHubSyncDevice] = []
    public internal(set) var pairing: Pairing = .idle
    public internal(set) var uploadsMedia: Bool = true
    public internal(set) var wifiOnly: Bool = true
    public internal(set) var downloadsMedia: Bool = true
    public internal(set) var notices: [TGHubSyncNotice] = []
    public internal(set) var ghostChanged: Bool = false
    /// Another device has turned Ghost Mode off, or a part of it (`TGHubGhostModeContext.applyTurnedOffElsewhere`).
    public internal(set) var ghostOffWaits: Bool = false
    /// Nothing is deleted by age until the user has confirmed the terms (`keepTerms`): the connection has ended without them.
    public internal(set) var termsAreHeld: Bool = false
    /// While `connection` is `loading`: what is saved of it cannot be read now. It is tried again.
    public internal(set) var cannotOpen: Bool = false
    /// The server has not taken yet that this device leaves.
    public internal(set) var isLeaving: Bool = false

    init() {
    }
}

/// One for each account in the application itself; the extensions have none.
public final class TGHubSyncContext {
    private let queue: Queue
    private let host: QueueLocalObject<TGHubSyncHost>
    private let statePromise = ValuePromise<TGHubSyncState>(TGHubSyncState(), ignoreRepeated: true)
    private let stateValue = Atomic<TGHubSyncState>(value: TGHubSyncState())
    private let disposables = DisposableSet()
    /// The files of `show`.
    private let shown = Atomic<Set<Int64>>(value: [])

    public var state: Signal<TGHubSyncState, NoError> {
        return self.statePromise.get()
    }

    public var currentState: TGHubSyncState {
        return self.stateValue.with { $0 }
    }

    init(account: Account, accountManager: AccountManager<TelegramAccountManagerTypes>) {
        let queue = Queue(name: "TGHubSync", qos: .default)
        self.queue = queue
        let accountId = account.id
        let accountPeerId = account.peerId
        let basePath = account.basePath
        TGHubSyncKeychain.setRootPath((basePath as NSString).deletingLastPathComponent)
        let postbox = account.postbox
        let network = account.network
        let history: TGHubMessageHistoryContext = account.tghubMessageHistory
        let statePromise = self.statePromise
        let stateValue = self.stateValue
        let currentSession: () -> Signal<RecentAccountSession?, NoError> = { [weak account] in
            guard let account else {
                return .single(nil)
            }
            return requestRecentAccountSessions(account: account)
            |> map { sessions, _ -> RecentAccountSession? in
                return sessions.first(where: { $0.isCurrent })
            }
        }
        self.host = QueueLocalObject(queue: queue, generate: {
            return TGHubSyncHost(queue: queue, accountId: accountId, accountPeerId: accountPeerId, basePath: basePath, postbox: postbox, network: network, history: history, currentSession: currentSession, updated: { state in
                let _ = stateValue.swap(state)
                statePromise.set(state)
            })
        })
        let host = self.host
        self.disposables.add((accountManager.sharedData(keys: [SharedDataKeys.proxySettings])
        |> map { sharedData -> TGHubSyncRoute in
            return TGHubSyncRoute(proxy: sharedData.entries[SharedDataKeys.proxySettings]?.get(ProxySettings.self)?.effectiveActiveServer)
        }
        |> distinctUntilChanged).start(next: { route in
            host.with { host in
                host.setRoute(route)
            }
        }))
        self.disposables.add((account.networkType
        |> distinctUntilChanged).start(next: { type in
            host.with { host in
                host.setNetworkType(isOnline: type != .none, isOnWifi: type == .wifi)
            }
        }))
        // Whether Telegram is reached: told only when that changes, not with every attempt.
        self.disposables.add((network.connectionStatus
        |> map { status -> Bool in
            switch status {
            case .waitingForNetwork, .connecting:
                return false
            case .updating, .online:
                return true
            }
        }
        |> distinctUntilChanged).start(next: { isReached in
            if isReached {
                host.with { host in
                    host.telegramIsReached()
                }
            }
        }))
        self.disposables.add((account.applicationInForeground.get()
        |> distinctUntilChanged).start(next: { value in
            host.with { host in
                host.setForeground(value)
            }
        }))
    }

    deinit {
        self.disposables.dispose()
    }

    // MARK: - This device

    /// Nothing is sent before this. With `code`, from the screen of a connected device, the invitation is not used up.
    public func connect(_ invitation: TGHubSyncInvitation, code: String?) {
        self.host.with { host in
            host.connect(invitation, code: code)
        }
    }

    public func cancelConnecting() {
        self.host.with { host in
            host.cancelConnecting()
        }
    }

    public func forgetJoinProblem() {
        self.host.with { host in
            host.forgetJoinProblem()
        }
    }

    /// `deletesErased`: what other devices have erased (`erasedCount`) is deleted, which the user was told; otherwise it is
    /// shown again. Nil: as decided before.
    public func leave(withoutWaiting: Bool, deletesErased: Bool?) {
        self.host.with { host in
            host.leave(withoutWaiting: withoutWaiting, deletesErased: deletesErased)
        }
    }

    /// How many records other devices have erased within the last days, which are hidden here and not deleted yet.
    public func erasedCount() -> Signal<Int, NoError> {
        return self.host.signalWith { host, subscriber in
            host.erasedCount(completion: { count in
                subscriber.putNext(count)
                subscriber.putCompletion()
            })
            return EmptyDisposable
        }
    }

    /// The user has confirmed how long messages are kept (`TGHubSyncState.termsAreHeld`).
    public func keepTerms() {
        self.host.with { host in
            host.keepTerms()
        }
    }

    public func resume() {
        self.host.with { host in
            host.resume()
        }
    }

    /// Passes another invitation of the same server on (`TGHubSyncState.refusedServer`).
    public func renew(_ invitation: TGHubSyncInvitation) {
        self.host.with { host in
            host.renew(invitation)
        }
    }

    public func forgetStop() {
        self.host.with { host in
            host.forgetStop()
        }
    }

    // MARK: - Other devices

    public func invite(insists: Bool) {
        self.host.with { host in
            host.invite(insists: insists)
        }
    }

    public func approve(_ value: Bool) {
        self.host.with { host in
            host.approve(value)
        }
    }

    public func stopPairing() {
        self.host.with { host in
            host.stopPairing()
        }
    }

    /// Nil: done. `since`: see `TGHubSyncHost.revoke`.
    public func revoke(_ device: TGHubSyncDevice, sessionHasEnded: Bool, since: Int32?) -> Signal<TGHubSyncRevokeProblem?, NoError> {
        return self.host.signalWith { host, subscriber in
            host.revoke(device.id, sessionHasEnded: sessionHasEnded, since: since, completion: { problem in
                subscriber.putNext(problem)
                subscriber.putCompletion()
            })
            return EmptyDisposable
        }
    }

    // MARK: - Settings and notices

    public func updateSettings(uploadsMedia: Bool? = nil, wifiOnly: Bool? = nil, downloadsMedia: Bool? = nil) {
        self.host.with { host in
            host.updateSettings(uploadsMedia: uploadsMedia, wifiOnly: wifiOnly, downloadsMedia: downloadsMedia)
        }
    }

    /// For the Sync screen when it opens: does not wait for the pause after failures to end.
    public func tryNow() {
        self.host.with { host in
            host.tryNow()
        }
    }

    public func requestUsage() {
        self.host.with { host in
            host.requestUsage()
        }
    }

    /// How it goes, while somebody looks: at once, and then when it changes, at most once a second. The server is not asked.
    public func facts() -> Signal<TGHubSyncFacts, NoError> {
        return self.host.signalWith { host, subscriber in
            return host.watchFacts({ facts in
                subscriber.putNext(facts)
            })
        }
    }

    /// What is hidden (`TGHubSyncState.hiddenCount`), the newest first.
    public func hiddenItems() -> Signal<[TGHubSyncHiddenItem], NoError> {
        return self.host.signalWith { host, subscriber in
            host.hiddenItems(completion: { items in
                subscriber.putNext(items)
                subscriber.putCompletion()
            })
            return EmptyDisposable
        }
    }

    /// Shows it again, and passes it to the other devices. `ids`: of the chosen ones; nil: all.
    public func bringBack(_ ids: Set<Data>? = nil) {
        self.host.with { host in
            host.bringBack(ids)
        }
    }

    /// Deletes it from this device. `ids`: of the chosen ones; nil: all.
    public func deleteHidden(_ ids: Set<Data>? = nil) {
        self.host.with { host in
            host.deleteHidden(ids)
        }
    }

    public func dismissNotice(_ notice: TGHubSyncNotice) {
        self.host.with { host in
            host.dismissNotice(notice)
        }
    }

    public func importantWasShown() {
        self.host.with { host in
            host.importantWasShown()
        }
    }

    public func ghostChangeWasShown() {
        self.host.with { host in
            host.ghostChangeWasShown()
        }
    }

    public func ghostOffWasApplied() {
        self.host.with { host in
            host.ghostOffWasApplied()
        }
    }

    // MARK: - Files

    /// What the open chat has on the screen of the media that came with Sync (`tghubIsSyncMedia`): their files are loaded
    /// before all others.
    public func show(_ media: [EngineMedia]) {
        let fileIds = Set(media.compactMap { tghubLocalResources($0._asMedia()).first?.fileId })
        if self.shown.swap(fileIds) == fileIds {
            return
        }
        self.host.with { host in
            host.show(fileIds)
        }
    }

    /// For a local file the MediaBox does not have (`setupAccount`). It waits for ever if the file is not Sync's.
    func fetch(_ resource: LocalFileMediaResource) -> Signal<MediaResourceDataFetchResult, MediaResourceDataFetchError> {
        return self.host.signalWith { host, subscriber in
            return host.download(resource, subscriber: subscriber)
        }
    }
}

/// Every device of this account Telegram knows, for the comparison on the devices screen: the only request Sync makes
/// to Telegram.
public func tghubSyncTelegramSessions(engine: TelegramEngine) -> Signal<[RecentAccountSession], NoError> {
    return requestRecentAccountSessions(account: engine.account)
    |> map { sessions, _ -> [RecentAccountSession] in
        return sessions
    }
}
