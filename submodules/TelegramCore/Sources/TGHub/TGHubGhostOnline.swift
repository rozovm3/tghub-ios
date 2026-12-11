import Foundation
import SwiftSignalKit

/// TGHub Ghost Mode, online: what `AccountPresenceManager` is told. While "don't send online" is on it
/// sees `false`, so opening the app sends neither `account.updateStatus(offline: false)` nor its
/// 30-second repeats. Waits until the settings are read. The same upstream signal still drives the
/// MTProto ping timing and the secret chats' `messages.receivedQueue`.
func tghubFilterOnlinePresence(_ shouldKeepOnlinePresence: Signal<Bool, NoError>, ghostMode: TGHubGhostModeContext) -> Signal<Bool, NoError> {
    return combineLatest(shouldKeepOnlinePresence, ghostMode.loaded)
    |> map { value, settings -> Bool in
        return value && !settings.dontSendOnline
    }
}
