import Foundation
import Postbox
import SwiftSignalKit

/// TGHub Ghost Mode, typing: drops hidden activities before `managedLocalTypingActivities` sees them,
/// so neither the activity nor its cancellation is sent. Waits until the settings are read.
func tghubFilterLocalInputActivities(_ activities: Signal<[PeerActivitySpace: [(PeerId, PeerInputActivityRecord)]], NoError>, ghostMode: TGHubGhostModeContext) -> Signal<[PeerActivitySpace: [(PeerId, PeerInputActivityRecord)]], NoError> {
    // TGHub Sync: turned off from another device, it waits for the user's next action, such as the next one of these.
    let watched = activities
    |> afterNext { [weak ghostMode] activities -> Void in
        if activities.values.contains(where: { records in records.contains(where: { tghubIsUserAction($0.1.activity) }) }) {
            ghostMode?.releaseActions()
        }
    }
    return combineLatest(watched, ghostMode.loaded, ghostMode.chatExceptions.loaded, ghostMode.holdsTyping.get())
    |> map { activities, settings, exceptions, isHeld -> [PeerActivitySpace: [(PeerId, PeerInputActivityRecord)]] in
        var settings = settings
        if isHeld {
            settings.dontSendTyping = true
        }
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

/// Whether the user is doing it at this moment: the others repeat or go on by themselves.
private func tghubIsUserAction(_ activity: PeerInputActivity) -> Bool {
    switch activity {
    case .typingText, .recordingVoice, .recordingInstantVideo, .choosingSticker:
        return true
    default:
        return false
    }
}
