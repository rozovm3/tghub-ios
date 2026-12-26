import Foundation

// TGHub: a deletion may name a message that was never stored here: it came, but the state sync had to ask for the
// updates again, and by then the message was gone. The observer is told which messages a transaction is asked to delete,
// before it does, and may report one it knows; the report goes the way of a stored message's removal
// (TGHubMessageChanges.swift). Nothing here changes what is deleted. Without an observer nothing happens.

extension PostboxImpl {
    /// `globalIds`: of the messages outside channels, as the server names them.
    func tghubWillDelete(_ transaction: Transaction, ids: [MessageId], globalIds: [Int32]) {
        if ids.isEmpty && globalIds.isEmpty {
            return
        }
        self.tghubDeletionObserver?(transaction, ids, globalIds)
    }
}
