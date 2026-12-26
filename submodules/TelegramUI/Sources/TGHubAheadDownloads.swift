import Foundation
import Network
import RangeSet
import SwiftSignalKit
import TelegramCore
import TelegramUIPreferences
import AccountContext

// TGHub: new photos and files are downloaded before their chat is opened, as chosen in Message saving, Save media
// (docs/spec/media-download.md in the TGHub repository). Which ones, TelegramCore/Sources/TGHub/TGHubMediaAhead.swift
// decides. They go to Telegram's own fetch manager, one of each of its categories at a time and after everything else in
// it: the open chat, what the user pressed, Telegram's own prefetch. The files lie in Telegram's cache as any others.

/// So many of a chat's newest media wait at most.
private let tghubMaxWaitingInChat = 50
/// A download that has not moved for so long, in seconds, while the app is connected lets the next one go first. It may
/// have failed: the fetch manager does not tell, and would hold the next ones back for it.
private let tghubStuckTimeout: Double = 5.0 * 60.0
/// So often a download is tried that fails.
private let tghubMaxFailures = 2

private extension TGHubMediaKinds {
    var fetchCategory: FetchManagerCategory {
        switch self {
        case .photo:
            return .image
        case .voice:
            return .voice
        case .gif:
            return .animation
        default:
            return .file
        }
    }
}

private final class TGHubAheadDownloadsImpl {
    private struct Item {
        let index: EngineMessage.Index
        let category: FetchManagerCategory
        /// How often it had its turn already; the others go first then.
        var turns: Int = 0
        var failures: Int = 0
    }

    private final class Active {
        let item: Item
        let disposable = DisposableSet()
        var wasFetching = false
        var hasMoved = true

        init(item: Item) {
            self.item = item
        }

        deinit {
            self.disposable.dispose()
        }
    }

    private let queue: Queue
    private let engine: TelegramEngine
    private let history: TGHubMessageHistoryContext
    private let fetchManager: FetchManager
    private let pathMonitor = NWPathMonitor()

    private var waiting: [Item] = []
    private var active: [FetchManagerCategory: Active] = [:]
    private var isAllowed = false
    private var isOnline = false

    private let disposable = DisposableSet()
    private var timer: SwiftSignalKit.Timer?

    init(queue: Queue, sharedContext: SharedAccountContext, account: Account, engine: TelegramEngine, fetchManager: FetchManager) {
        self.queue = queue
        self.engine = engine
        self.history = account.tghubMessageHistory
        self.fetchManager = fetchManager

        // iOS does not tell whether the phone is roaming. Low Data Mode is what it offers for such times. Until it is known
        // nothing starts.
        let isLowDataMode = ValuePromise<Bool>(true, ignoreRepeated: true)
        self.pathMonitor.pathUpdateHandler = { path in
            isLowDataMode.set(path.isConstrained)
        }
        self.pathMonitor.start(queue: DispatchQueue(label: "TGHubAheadDownloads"))

        self.disposable.add((combineLatest(queue: queue,
            account.networkType,
            sharedContext.automaticMediaDownloadSettings,
            self.history.settings(),
            isLowDataMode.get()
        )
        |> map { networkType, automaticDownloadSettings, settings, isLowDataMode -> Bool in
            if networkType == .none || isLowDataMode {
                return false
            }
            // Where Telegram's own auto-download is off altogether, so is this.
            switch MediaAutoDownloadNetworkType(networkType) {
            case .wifi:
                return automaticDownloadSettings.wifi.enabled
            case .cellular:
                return automaticDownloadSettings.cellular.enabled && !settings.mediaAheadWifiOnly
            }
        }
        |> distinctUntilChanged).start(next: { [weak self] isAllowed in
            self?.setAllowed(isAllowed)
        }))

        self.disposable.add((account.networkState
        |> deliverOn(queue)).start(next: { [weak self] state in
            if case .online = state {
                self?.isOnline = true
            } else {
                self?.isOnline = false
            }
        }))

        self.disposable.add((self.history.arrivedMedia()
        |> deliverOn(queue)).start(next: { [weak self] media in
            self?.add(media)
        }))

        let timer = SwiftSignalKit.Timer(timeout: tghubStuckTimeout, repeat: true, completion: { [weak self] in
            self?.releaseStuck()
        }, queue: queue)
        self.timer = timer
        timer.start()
    }

    deinit {
        self.pathMonitor.cancel()
        self.timer?.invalidate()
        self.disposable.dispose()
    }

    private func setAllowed(_ value: Bool) {
        self.isAllowed = value
        self.history.setAllowsMediaAhead(value)
        if !value {
            // They go on when they are allowed again.
            for active in self.active.values {
                active.disposable.dispose()
                self.waiting.append(active.item)
            }
            self.active.removeAll()
        }
        self.startNext()
    }

    private func add(_ media: [TGHubAheadMedia]) {
        var peerIds = Set<EnginePeer.Id>()
        for item in media {
            let index = item.message.index
            if self.waiting.contains(where: { $0.index.id == index.id }) || self.active.values.contains(where: { $0.item.index.id == index.id }) {
                continue
            }
            peerIds.insert(index.id.peerId)
            self.waiting.append(Item(index: index, category: item.kind.fetchCategory))
        }
        for peerId in peerIds {
            let indices = self.waiting.filter({ $0.index.id.peerId == peerId }).map(\.index).sorted()
            if indices.count > tghubMaxWaitingInChat {
                let oldest = indices[indices.count - tghubMaxWaitingInChat]
                self.waiting.removeAll(where: { $0.index.id.peerId == peerId && $0.index < oldest })
            }
        }
        self.startNext()
    }

    private func startNext() {
        if !self.isAllowed {
            return
        }
        for category in [FetchManagerCategory.image, .voice, .animation, .file] where self.active[category] == nil {
            // The newest first; what has had its turn already, last.
            var next: Int?
            for i in 0 ..< self.waiting.count where self.waiting[i].category == category {
                if let current = next {
                    let item = self.waiting[i]
                    let best = self.waiting[current]
                    if item.turns > best.turns || (item.turns == best.turns && item.index < best.index) {
                        continue
                    }
                }
                next = i
            }
            if let next {
                self.start(self.waiting.remove(at: next))
            }
        }
    }

    private func start(_ item: Item) {
        let active = Active(item: item)
        self.active[item.category] = active
        // As the message and the settings are now: it may have been deleted, edited or downloaded while it waited.
        active.disposable.add((self.engine.data.get(TelegramEngine.EngineData.Item.Messages.Message(id: item.index.id))
        |> deliverOn(self.queue)).start(next: { [weak self, weak active] message in
            guard let self, let active, self.active[item.category] === active else {
                return
            }
            guard let message, let media = self.history.mediaAhead(in: message), media.kind.fetchCategory == item.category else {
                self.end(active)
                return
            }
            self.fetch(media, active: active)
        }))
    }

    private func fetch(_ media: TGHubAheadMedia, active: Active) {
        active.disposable.add((self.engine.resources.status(resource: media.resource)
        |> deliverOn(self.queue)).start(next: { [weak self, weak active] status in
            guard let self, let active, self.active[active.item.category] === active else {
                return
            }
            active.hasMoved = true
            switch status {
            case .Local:
                self.end(active)
            case .Fetching:
                active.wasFetching = true
            case .Remote, .Paused:
                // Failed, or stopped by whoever else was downloading it.
                if active.wasFetching {
                    self.end(active, result: .failed)
                }
            }
        }))
        // It may be here already.
        guard self.active[active.item.category] === active else {
            return
        }

        let statsCategory: MediaResourceStatsCategory
        if let file = media.reference.media as? TelegramMediaFile {
            statsCategory = statsCategoryForFileWithAttributes(file.attributes)
        } else {
            statsCategory = .image
        }
        // Its own entry, not the message's: the chat's would take the lowest priority of the two.
        active.disposable.add(self.fetchManager.interactivelyFetched(
            category: active.item.category,
            location: .chat(active.item.index.id.peerId),
            locationKey: .free,
            mediaReference: media.reference,
            resourceReference: media.reference.resourceReference(media.resource._asResource()),
            ranges: RangeSet<Int64>(0 ..< Int64.max),
            statsCategory: statsCategory,
            elevatedPriority: false,
            userInitiated: false,
            priority: .backgroundPrefetch(locationOrder: HistoryPreloadIndex(index: nil, threadId: nil, hasUnread: false, isMuted: true, isPriority: false), localOrder: active.item.index),
            storeToDownloadsPeerId: nil
        ).start())
    }

    private enum Result {
        case done
        case failed
        /// It waited, for others in the fetch manager or for the server.
        case postponed
    }

    private func end(_ active: Active, result: Result = .done) {
        active.disposable.dispose()
        self.active.removeValue(forKey: active.item.category)
        var item = active.item
        item.turns += 1
        switch result {
        case .done:
            break
        case .failed:
            item.failures += 1
            if item.failures < tghubMaxFailures {
                self.waiting.append(item)
            }
        case .postponed:
            self.waiting.append(item)
        }
        // Not from within: what is here already ends at once, one after another.
        self.queue.justDispatch { [weak self] in
            self?.startNext()
        }
    }

    private func releaseStuck() {
        if !self.isOnline {
            return
        }
        for active in Array(self.active.values) {
            if active.hasMoved {
                active.hasMoved = false
            } else {
                self.end(active, result: active.wasFetching ? .failed : .postponed)
            }
        }
    }
}

final class TGHubAheadDownloads {
    private let impl: QueueLocalObject<TGHubAheadDownloadsImpl>

    init(sharedContext: SharedAccountContext, account: Account, engine: TelegramEngine, fetchManager: FetchManager) {
        let queue = Queue.mainQueue()
        self.impl = QueueLocalObject(queue: queue, generate: {
            return TGHubAheadDownloadsImpl(queue: queue, sharedContext: sharedContext, account: account, engine: engine, fetchManager: fetchManager)
        })
    }
}
