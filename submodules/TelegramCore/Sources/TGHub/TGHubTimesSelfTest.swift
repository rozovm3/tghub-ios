#if DEBUG

import Foundation
import Postbox

// TGHub: the check of "Save Read Time" and "Save Last Seen" in a debug build, with that of TGHub Sync. Only the rules of
// TGHubTimes.swift: neither the network nor the database is touched.

/// What does not agree, by name. Empty: all is well.
func tghubTimesSelfTest() -> [String] {
    var test = TGHubTimesSelfTest()
    test.checkReads()
    test.checkMoments()
    test.checkShown()
    test.checkSigns()
    test.checkActions()
    test.checkRows()
    return test.failures
}

private struct TGHubTimesSelfTest {
    private(set) var failures: [String] = []

    private let me = PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(1))
    private let other = PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(2))
    private let third = PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(3))
    private let day: Int32 = 24 * 60 * 60
    private let now: Int32 = 1_800_000_000

    private mutating func check(_ name: String, _ value: Bool) {
        if !value {
            self.failures.append("times: \(name)")
        }
    }

    // MARK: - Read times

    mutating func checkReads() {
        let live = TGHubReadTime.read(maxId: 20, before: 10, packetDate: self.now - 2, contact: 5, now: self.now)
        self.check("live", live == TGHubReadTime(minId: 10, maxId: 20, after: TGHubReadTime.exact, date: self.now - 2))
        let waited = TGHubReadTime.read(maxId: 20, before: 10, packetDate: self.now - 3, contact: 5, now: self.now)
        self.check("waited", waited == TGHubReadTime(minId: 10, maxId: 20, after: self.now - 3, date: self.now))
        let late = TGHubReadTime.read(maxId: 20, before: 10, packetDate: nil, contact: self.now - 600, now: self.now)
        self.check("late", late == TGHubReadTime(minId: 10, maxId: 20, after: self.now - 600, date: self.now))
        self.check("late, no contact", TGHubReadTime.read(maxId: 20, before: 10, packetDate: nil, contact: 0, now: self.now) == nil)
        self.check("contact ahead", TGHubReadTime.read(maxId: 20, before: 10, packetDate: nil, contact: self.now + 1, now: self.now) == nil)
        self.check("nothing new", TGHubReadTime.read(maxId: 20, before: 20, packetDate: self.now, contact: 5, now: self.now) == nil)
        self.check("no message", TGHubReadTime.read(maxId: 0, before: nil, packetDate: self.now, contact: 5, now: self.now) == nil)
        for before in [nil, 0] as [Int32?] {
            let read = TGHubReadTime.read(maxId: 20, before: before, packetDate: self.now, contact: 5, now: self.now)
            self.check("mark not known", read?.minId == 19 && read?.maxId == 20)
        }
        if let live, let late {
            self.check("contains", !live.contains(10) && live.contains(11) && live.contains(20) && !live.contains(21))
            self.check("kept", !live.isReplaced(by: late) && !late.isReplaced(by: live))
            self.check("replaced", live.isReplaced(by: TGHubReadTime(minId: 20, maxId: 21, after: 5, date: self.now)))
        }
    }

    mutating func checkMoments() {
        // The start of a minute.
        let minute = self.now / 60 * 60
        let exact = TGHubReadTime(minId: 1, maxId: 2, after: TGHubReadTime.exact, date: minute + 7)
        self.check("exact", exact.moment(sentAt: minute) == .exact(minute + 7))
        let between = TGHubReadTime(minId: 1, maxId: 2, after: minute - 600, date: minute + 7)
        self.check("exact, sent later", exact.moment(sentAt: minute + 9) == .exact(minute + 9))
        self.check("between", between.moment(sentAt: minute - 900) == .between(minute - 600, minute + 7))
        self.check("sent later", between.moment(sentAt: minute - 300) == .between(minute - 300, minute + 7))
        self.check("same minute", between.moment(sentAt: minute + 1) == .minute(minute + 7))
        self.check("next minute", between.moment(sentAt: minute - 1) == .between(minute - 1, minute + 7))
    }

    // MARK: - Last seen

    private func presence(_ status: UserPresenceStatus, lastActivity: Int32 = 0) -> TelegramUserPresence {
        return TelegramUserPresence(status: status, lastActivity: lastActivity)
    }

    mutating func checkShown() {
        let shown: (Int32, TelegramUserPresence?) -> Bool = { [now = self.now, day = self.day] days, presence in
            return tghubShowsSeen(date: now - days * day, presence: presence, now: now)
        }
        self.check("time told", !shown(0, self.presence(.present(until: self.now - 60))))
        self.check("recently", shown(2, self.presence(.recently(isHidden: false))) && !shown(4, self.presence(.recently(isHidden: true))))
        self.check("week", shown(6, self.presence(.lastWeek(isHidden: false))) && !shown(8, self.presence(.lastWeek(isHidden: false))))
        self.check("month", shown(30, self.presence(.lastMonth(isHidden: false))) && !shown(32, self.presence(.lastMonth(isHidden: false))))
        self.check("long ago", shown(400, self.presence(.none)) && shown(400, nil))
        self.check("online now", !shown(0, self.presence(.recently(isHidden: false), lastActivity: self.now - 5)))

        let minute = self.now / 60 * 60
        let seen = TGHubSeenTime(date: minute + 5, reason: .typing)
        self.check("same minute seen", !seen.isReplaced(by: minute + 59) && !seen.isReplaced(by: minute - 1) && seen.isReplaced(by: minute + 60))
        self.check("reason numbers", TGHubSeenReason.allCases.map { $0.rawValue } == Array(1 ... 27))
    }

    private func signs(chatId: PeerId? = nil, namespace: MessageId.Namespace = Namespaces.Message.Cloud, flags: StoreMessageFlags = [.Incoming], authorId: PeerId? = nil, attributes: [MessageAttribute] = [], media: [Media] = []) -> [TGHubSeenSign] {
        let message = TGHubStoredMessage(id: MessageId(peerId: chatId ?? self.other, namespace: namespace, id: 5), timestamp: self.now, flags: flags, forwardInfo: nil, authorId: authorId ?? self.other, attributes: attributes, media: media)
        return tghubSeenSigns(message, accountPeerId: self.me)
    }

    private func sign(_ peerId: PeerId, _ date: Int32, _ reason: TGHubSeenReason) -> TGHubSeenSign {
        return TGHubSeenSign(peerId: peerId, date: date, reason: reason, chatId: self.other)
    }

    mutating func checkSigns() {
        let written = self.sign(self.other, self.now, .message)
        let edited = EditedMessageAttribute(date: self.now + 60, isHidden: false)
        self.check("message", self.signs() == [written])
        self.check("scheduled by them", self.signs(flags: [.Incoming, .WasScheduled]).isEmpty)
        self.check("not in the cloud", self.signs(namespace: Namespaces.Message.Local).isEmpty)
        self.check("own message", self.signs(flags: [], authorId: self.me).isEmpty)
        self.check("edited", self.signs(attributes: [edited]) == [written, self.sign(self.other, self.now + 60, .edit)])
        self.check("edited, hidden", self.signs(attributes: [EditedMessageAttribute(date: self.now + 60, isHidden: true)]) == [written])
        self.check("own edit", self.signs(flags: [], authorId: self.me, attributes: [edited]).isEmpty)

        let recent: (PeerId, Bool, Int32?) -> ReactionsMessageAttribute.RecentPeer = { peerId, isMy, date in
            return ReactionsMessageAttribute.RecentPeer(value: .builtin("👍"), isLarge: false, isUnseen: false, isMy: isMy, peerId: peerId, timestamp: date)
        }
        let reactions = ReactionsMessageAttribute(canViewList: true, isTags: false, reactions: [], recentPeers: [recent(self.third, false, self.now + 90), recent(self.me, true, self.now + 90), recent(self.other, false, nil)], topPeers: [])
        self.check("reaction", self.signs(flags: [], authorId: self.me, attributes: [reactions]) == [self.sign(self.third, self.now + 90, .reaction)])
    }

    mutating func checkActions() {
        let action: (TelegramMediaActionType, Bool) -> [TGHubSeenReason] = { [self] type, isIncoming in
            return self.signs(flags: isIncoming ? [.Incoming] : [], authorId: isIncoming ? self.other : self.me, media: [TelegramMediaAction(action: type)]).map { $0.reason }
        }
        let call: (PhoneCallDiscardReason?, Int32?) -> TelegramMediaActionType = { reason, duration in
            return .phoneCall(callId: 1, discardReason: reason, duration: duration, isVideo: false)
        }
        self.check("called", action(call(.missed, nil), true) == [.called])
        self.check("answered", action(call(.hangup, 30), false) == [.answered])
        self.check("declined", action(call(.busy, nil), false) == [.declined])
        self.check("not answered", action(call(.missed, nil), false).isEmpty && action(call(.hangup, nil), false).isEmpty)
        self.check("joined", action(.addedMembers(peerIds: [self.other]), true) == [.joined])
        self.check("added others", action(.addedMembers(peerIds: [self.third]), true).isEmpty)
        self.check("let in", action(.joinedByRequest, true).isEmpty)
        self.check("left", action(.removedMembers(peerIds: [self.other]), true) == [.left] && action(.removedMembers(peerIds: [self.third]), true).isEmpty)
        self.check("screenshot", action(.historyScreenshot, true) == [.screenshot])
        self.check("unknown", action(.unknown, true).isEmpty)
    }

    // MARK: - Rows

    mutating func checkRows() {
        let values: [Int32] = [0, -1, 1, Int32.max, Int32.min, 1_800_000_000]
        let data = tghubEncodeTimes(values)
        self.check("row", data.count == 24 && tghubDecodeTimes(data, count: 6) == values)
        self.check("longer row", tghubDecodeTimes(data, count: 2) == [0, -1])
        self.check("short row", tghubDecodeTimes(data, count: 7) == nil && tghubDecodeTimes(Data(), count: 1) == nil)
    }
}

#endif
