import Foundation
import Postbox
import SwiftSignalKit

/// TGHub Ghost Mode, typing: drops hidden activities before `managedLocalTypingActivities` sees them,
/// so neither the activity nor its cancellation is sent. Waits until the settings are read.
func tghubFilterLocalInputActivities(_ activities: Signal<[PeerActivitySpace: [(PeerId, PeerInputActivityRecord)]], NoError>, ghostMode: TGHubGhostModeContext) -> Signal<[PeerActivitySpace: [(PeerId, PeerInputActivityRecord)]], NoError> {
    return combineLatest(activities, ghostMode.loaded, ghostMode.chatExceptions.loaded)
    |> map { activities, settings, exceptions -> [PeerActivitySpace: [(PeerId, PeerInputActivityRecord)]] in
        var result: [PeerActivitySpace: [(PeerId, PeerInputActivityRecord)]] = [:]
        for (space, records) in activities {
            // TGHub: a chat's exception ("never send", "always send") goes over "Don't send typing status".
            let visible = records.filter { !settings.hides($0.1.activity, peerId: space.peerId, exceptions: exceptions) }
            if !visible.isEmpty {
                result[space] = visible
            }
        }
        return result
    }
}
