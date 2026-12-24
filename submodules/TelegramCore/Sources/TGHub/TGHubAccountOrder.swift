import Foundation

// TGHub: the order the user puts the accounts in (docs/spec/interface.md in the TGHub repository, "Порядок аккаунтов").
// It is a list of user IDs beside the interface settings (`TGHubAccountOrder`); the records of the accounts are left alone.

/// The accounts as the user ordered them. `accounts` come in the official order: the ones the list does not know keep it,
/// at the end. An empty list changes nothing.
public func tghubAccountsInOrder<T>(_ accounts: [T], order: [Int64], id: (T) -> Int64) -> [T] {
    var known: [(place: Int, account: T)] = []
    var others: [T] = []
    for account in accounts {
        if let place = order.firstIndex(of: id(account)) {
            known.append((place, account))
        } else {
            others.append(account)
        }
    }
    // Several accounts can have one place (the same user on the test servers): they keep the official order.
    let sorted = known.enumerated().sorted(by: { lhs, rhs in
        if lhs.element.place != rhs.element.place {
            return lhs.element.place < rhs.element.place
        }
        return lhs.offset < rhs.offset
    })
    return sorted.map { $0.element.account } + others
}

/// The list without the accounts that are gone: one that comes back later is the last again.
public func tghubAccountOrder(_ order: [Int64], keeping ids: Set<Int64>) -> [Int64] {
    return order.filter { ids.contains($0) }
}

/// The list after a row is dragged from one place to another.
public func tghubAccountOrder(_ order: [Int64], movingFrom fromIndex: Int, to toIndex: Int) -> [Int64] {
    guard order.indices.contains(fromIndex), order.indices.contains(toIndex) else {
        return order
    }
    var result = order
    let id = result.remove(at: fromIndex)
    result.insert(id, at: toIndex)
    return result
}
