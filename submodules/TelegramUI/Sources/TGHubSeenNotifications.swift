import Foundation
import UserNotifications
import SwiftSignalKit
import TelegramCore

/// TGHub: takes away the shown notifications of messages seen while Ghost Mode held their reads back, here or on another
/// device with Sync: the server tells nobody that they were read. Whenever a mark moves, and when the application comes to
/// the front or leaves it, for a notification that came after its mark. Of a topic only its own notifications go. The
/// notification service writes the chat, the topic and the message into them.
func tghubClearSeenNotifications(account: Account, applicationInForeground: Signal<Bool, NoError>) -> Disposable {
    let accountId = account.id.int64
    let readMarks: TGHubReadMarksContext = account.tghubGhostMode.readMarks
    return (combineLatest(readMarks.marks, applicationInForeground |> distinctUntilChanged)
    |> map { marks, _ -> TGHubReadMarks in
        return marks
    }
    |> mapToThrottled { marks -> Signal<TGHubReadMarks, NoError> in
        return .single(marks)
        |> then(.complete() |> delay(1.0, queue: Queue.mainQueue()))
    }).start(next: { marks in
        if marks.keys.isEmpty {
            return
        }
        UNUserNotificationCenter.current().getDeliveredNotifications(completionHandler: { notifications in
            var seen: [String] = []
            for notification in notifications {
                let info = notification.request.content.userInfo
                guard let accountIdString = info["accountId"] as? String, Int64(accountIdString) == accountId else {
                    continue
                }
                // A reaction names the message it is on, which may have been seen long before; a story is not in the chat.
                if notification.request.content.categoryIdentifier == "t" || info["story_id"] != nil {
                    continue
                }
                guard let peerIdString = info["peerId"] as? String, let peerId = Int64(peerIdString), let idString = info["msg_id"] as? String, let id = Int32(idString) else {
                    continue
                }
                let threadId = (info["threadId"] as? NSNumber)?.int64Value
                if marks.isSeen(peerId: EnginePeer.Id(peerId), threadId: threadId, id: id) {
                    seen.append(notification.request.identifier)
                }
            }
            if !seen.isEmpty {
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: seen)
            }
        })
    })
}
