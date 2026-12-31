import Foundation

// TGHub: the preferences are kept in memory from the first time they are read, and a process does not learn of what another
// one has written since. An extension lives on between its calls, so what must not be out of date is read from the database.

extension PreferencesTable {
    func tghubStoredEntry(key: ValueBoxKey) -> PreferencesEntry? {
        return self.valueBox.get(self.table, key: key).map { PreferencesEntry(data: $0.makeData()) }
    }
}
