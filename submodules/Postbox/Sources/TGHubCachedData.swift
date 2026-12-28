import Foundation

// TGHub: what a transaction stores of what Telegram says about a person or a chat, and what that takes the place of
// (docs/spec/interface.md in the TGHub repository, "Дата создания аккаунта и город DC"). Nothing here changes what is
// written.

/// Called on the Postbox's queue, inside the transaction.
public protocol TGHubCachedDataObserver: AnyObject {
    func tghubCachedDataUpdated(_ transaction: Transaction, peerId: PeerId, from previous: CachedPeerData?, to updated: CachedPeerData)
}
