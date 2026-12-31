import Foundation
import SwiftSignalKit

// TGHub: an application older than its data does not open them and leaves them as they are. Official Telegram empties
// such a database, and the kept messages, which no server has, would go with it.

/// The version of what TGHub itself saves: the kept messages and versions, the marks, the settings of an account, the rows
/// of TGHub Sync. To be raised with a change after which a build that does not know it would lose or damage any of that by
/// writing it again; not for something new it only leaves out.
let tghubDataVersion: Int32 = 1

/// Whether a database has been written by a newer version of Telegram (`userVersion`) or of TGHub (`tghubVersion`, nil for
/// one from before there was a number).
public func tghubIsNewerData(userVersion: Int32?, supported: Int32, tghubVersion: Int32?, tghubSupported: Int32) -> Bool {
    return (userVersion ?? 0) > supported || (tghubVersion ?? 0) > tghubSupported
}

private let newerDataFound = ValuePromise<Bool>(false, ignoreRepeated: true)

/// Whether an account was not opened since its data are newer than the application.
public var tghubNewerDataFound: Signal<Bool, NoError> {
    return newerDataFound.get()
}

/// Asked before anything is written.
func tghubRefusesNewerData(_ metadataTable: MetadataTable, supported: Int32) -> Bool {
    let userVersion = metadataTable.userVersion()
    let tghubVersion = metadataTable.tghubDataVersion()
    if !tghubIsNewerData(userVersion: userVersion, supported: supported, tghubVersion: tghubVersion, tghubSupported: tghubDataVersion) {
        return false
    }
    postboxLog("openPostbox, TGHub: the data are newer than supported (\(userVersion ?? 0), \(tghubVersion ?? 0)), left as they are")
    newerDataFound.set(true)
    return true
}
