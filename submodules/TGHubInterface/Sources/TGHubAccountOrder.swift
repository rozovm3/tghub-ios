import Foundation
import SwiftSignalKit

// TGHub: the order of the accounts, "Behavior" ▸ "Account Order": user IDs, kept beside the interface settings and apart
// from them, as TGHub Sync does not carry it (other devices have other accounts). Empty: the official order.
// Behaviour and tests: docs/spec/interface.md in the TGHub repository, "Порядок аккаунтов".

public enum TGHubAccountOrder {
    private static let defaultsKey = "tghub.accountOrder"

    private static let value = Atomic<[Int64]>(value: (UserDefaults.standard.array(forKey: TGHubAccountOrder.defaultsKey) as? [Int64]) ?? [])
    private static let promise = ValuePromise<[Int64]>(TGHubAccountOrder.current, ignoreRepeated: true)

    public static var current: [Int64] {
        return self.value.with { $0 }
    }

    public static func orders() -> Signal<[Int64], NoError> {
        return self.promise.get()
    }

    /// Called on the main thread.
    public static func set(_ order: [Int64]) {
        guard order != self.current else {
            return
        }
        let _ = self.value.swap(order)
        if order.isEmpty {
            UserDefaults.standard.removeObject(forKey: self.defaultsKey)
        } else {
            UserDefaults.standard.set(order, forKey: self.defaultsKey)
        }
        self.promise.set(order)
    }
}
