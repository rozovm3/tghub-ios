import Foundation
import Postbox
import SwiftSignalKit

// TGHub Ghost Mode: the user's own status as others see it. Upstream never stores the server's status for the
// account's own user (`updatePeerPresences` drops it) and shows itself as "online" while the app is open, since it
// would be sending online. While "Don't send online status" is on, the own profile shows instead the status the
// server last gave for the user (users and `updateUserStatus`, kept here, apart from Postbox's presence table), and
// after an offline that TGHub itself sends, that offline. No extra requests.
// Behaviour and tests: docs/spec/ghost-mode.md in the TGHub repository.

enum TGHubOwnPresenceKeys {
    // "TGH" 03, next to the Ghost Mode settings (01) and the read marks (02).
    static let account: ValueBoxKey = {
        let key = ValueBoxKey(length: 4)
        key.setInt32(0, value: 0x5447_4803)
        return key
    }()
}

private struct TGHubOwnPresenceEntry: Codable, Equatable {
    // 0 none, 1 present until `until`, 2 recently, 3 last week, 4 last month.
    var kind: Int32
    var until: Int32
    var isHidden: Bool

    init(_ status: UserPresenceStatus) {
        switch status {
        case .none:
            self.init(kind: 0, until: 0, isHidden: false)
        case let .present(until):
            self.init(kind: 1, until: until, isHidden: false)
        case let .recently(isHidden):
            self.init(kind: 2, until: 0, isHidden: isHidden)
        case let .lastWeek(isHidden):
            self.init(kind: 3, until: 0, isHidden: isHidden)
        case let .lastMonth(isHidden):
            self.init(kind: 4, until: 0, isHidden: isHidden)
        }
    }

    init(kind: Int32, until: Int32, isHidden: Bool) {
        self.kind = kind
        self.until = until
        self.isHidden = isHidden
    }

    var status: UserPresenceStatus {
        switch self.kind {
        case 1:
            return .present(until: self.until)
        case 2:
            return .recently(isHidden: self.isHidden)
        case 3:
            return .lastWeek(isHidden: self.isHidden)
        case 4:
            return .lastMonth(isHidden: self.isHidden)
        default:
            return .none
        }
    }
}

/// Called where upstream drops the server's status for the account's own user (`UpdatePeers.swift`), in that
/// transaction. Writes only a change.
func tghubRecordOwnServerPresence(transaction: Transaction, presence: PeerPresence?) {
    guard let presence = presence as? TelegramUserPresence else {
        return
    }
    tghubStoreOwnPresence(transaction: transaction, status: presence.status)
}

private func tghubStoreOwnPresence(transaction: Transaction, status: UserPresenceStatus) {
    let entry = TGHubOwnPresenceEntry(status)
    if transaction.getPreferencesEntry(key: TGHubOwnPresenceKeys.account)?.get(TGHubOwnPresenceEntry.self) == entry {
        return
    }
    transaction.setPreferencesEntry(key: TGHubOwnPresenceKeys.account, value: PreferencesEntry(entry))
}

extension TGHubGhostModeContext {
    /// After an offline TGHub itself sends ("Don't send online status" turned on while the app is open, "Go offline
    /// automatically"): others now see "last seen just now", which the server does not echo back to this session.
    func recordOwnOffline() {
        let timestamp = self.network.getApproximateRemoteTimestamp()
        let _ = self.postbox.transaction { transaction -> Void in
            tghubStoreOwnPresence(transaction: transaction, status: .present(until: timestamp))
        }.start()
    }

    /// The user's own status as others see it, while "Don't send online status" is on; nil otherwise (upstream's
    /// "online" applies). Before the server has given any, "last seen recently".
    public func ownStatusWhileNotSendingOnline() -> Signal<TelegramUserPresence?, NoError> {
        let stored = self.postbox.preferencesView(keys: [TGHubOwnPresenceKeys.account])
        |> map { view -> UserPresenceStatus? in
            return view.values[TGHubOwnPresenceKeys.account]?.get(TGHubOwnPresenceEntry.self)?.status
        }
        return combineLatest(self.settings(), stored, self.holdsOnline.get())
        |> map { settings, status, isHeld -> TelegramUserPresence? in
            guard settings.dontSendOnline || isHeld else {
                return nil
            }
            return TelegramUserPresence(status: status ?? .recently(isHidden: false), lastActivity: 0)
        }
        |> distinctUntilChanged
    }
}
