#if DEBUG

import Foundation
import Postbox

// TGHub: the check of the list of chats with exceptions in a debug build (TGHubChatExceptionList.swift).

/// What does not agree, by name. Empty: all is well.
func tghubExceptionListSelfTest() -> [String] {
    var test = TGHubExceptionListSelfTest()
    test.checkOrder()
    test.checkFilter()
    test.checkWeaker()
    test.checkTexts()
    return test.failures
}

private struct TGHubExceptionListSelfTest {
    private(set) var failures: [String] = []

    private mutating func check(_ name: String, _ value: Bool) {
        if !value {
            self.failures.append("exceptions: \(name)")
        }
    }

    private func peer(_ id: Int64, _ namespace: PeerId.Namespace = Namespaces.Peer.CloudUser) -> PeerId {
        return PeerId(namespace: namespace, id: PeerId.Id._internalFromInt64Value(id))
    }

    private func chat(_ id: Int64, _ name: String?, _ save: TGHubExceptionMode, _ read: TGHubExceptionMode = .default, _ typing: TGHubExceptionMode = .default, usernames: [String] = []) -> TGHubExceptionChat {
        return TGHubExceptionChat(peerId: self.peer(id), exception: TGHubChatException(save: save, read: read, typing: typing), name: name, usernames: usernames)
    }

    private func ids(_ chats: [TGHubExceptionChat]) -> [Int64] {
        return chats.map { $0.peerId.id._internalGetInt64Value() }
    }

    mutating func checkOrder() {
        let chats = [self.chat(4, nil, .never), self.chat(1, "яблоко", .never), self.chat(3, nil, .never), self.chat(2, "Арбуз", .never), self.chat(5, "банан", .never)]
        self.check("by name", self.ids(tghubSortedExceptionChats(chats)) == [2, 5, 1, 3, 4])
    }

    mutating func checkFilter() {
        let chats = [self.chat(1, "Работа", .never), self.chat(2, "Bob", .default, .always, usernames: ["Builder", "second"]), self.chat(3, nil, .always, .never, .never)]
        let found: (TGHubExceptionKind?, String) -> [Int64] = { [self] kind, query in
            return self.ids(tghubFilteredExceptionChats(chats, kind: kind, query: query))
        }
        self.check("kinds", found(nil, "") == [1, 2, 3] && found(.saving, " ") == [1, 3] && found(.reading, "") == [2, 3] && found(.typing, "") == [3])
        self.check("names", found(nil, "РАБ") == [1] && found(nil, "бота ") == [1])
        self.check("usernames", found(nil, "@build") == [2] && found(nil, "SECOND") == [2])
        self.check("unknown", found(nil, "неизв") == [3] && found(nil, "unknown") == [3])
        self.check("both", found(.typing, "bob").isEmpty)
    }

    mutating func checkWeaker() {
        let chats = [
            self.chat(1, "a", .never), // Saving does not count.
            self.chat(2, "b", .default, .never),
            self.chat(3, "c", .default, .never, .never),
            self.chat(4, "d", .default, .default, .never),
            self.chat(5, "e", .always, .always, .always)
        ]
        func weaker(_ kind: TGHubExceptionKind?, reads: Bool = false, typing: Bool = false, onAction: Bool = false, scheduled: Bool = false) -> [Int] {
            let result = TGHubWeakerChats(chats, kind: kind, settings: TGHubGhostModeSettings(dontReadMessages: reads, dontSendTyping: typing, readAfterAction: onAction, useScheduledMessages: scheduled))
            return [result.always, result.onAction]
        }
        self.check("all off", weaker(nil) == [3, 0] && weaker(.saving) == [0, 0] && weaker(.reading) == [2, 0] && weaker(.typing) == [2, 0])
        self.check("hidden anyway", weaker(nil, reads: true) == [2, 0] && weaker(nil, typing: true) == [2, 0] && weaker(nil, reads: true, typing: true) == [0, 0])
        self.check("read on interaction", weaker(nil, reads: true, typing: true, onAction: true) == [0, 2] && weaker(nil, reads: true, onAction: true) == [2, 2])
        self.check("read when opened", weaker(nil, typing: true, onAction: true) == [2, 0])
        self.check("only typing", weaker(.typing, reads: true, typing: true, onAction: true) == [0, 0])
        self.check("scheduled", weaker(nil, reads: true, typing: true, onAction: true, scheduled: true) == [0, 0])

        let me = self.peer(1000)
        self.check("elsewhere", tghubExceptionsStayElsewhere(chats, kind: nil, accountPeerId: me) && tghubExceptionsStayElsewhere(chats, kind: .reading, accountPeerId: me))
        self.check("not elsewhere", !tghubExceptionsStayElsewhere(chats, kind: .saving, accountPeerId: me) && !tghubExceptionsStayElsewhere([chats[0], chats[4]], kind: nil, accountPeerId: me) && !tghubExceptionsStayElsewhere([chats[1]], kind: .typing, accountPeerId: me))
        let secret = TGHubExceptionChat(peerId: self.peer(7, Namespaces.Peer.SecretChat), exception: chats[2].exception, name: "f", usernames: [])
        self.check("a secret chat is only here", !tghubExceptionsStayElsewhere([secret], kind: nil, accountPeerId: me))
    }

    mutating func checkTexts() {
        let ru = TGHubStrings(isRussian: true)
        let en = TGHubStrings(isRussian: false)
        self.check("unknown chat", ru.unknownChat(self.peer(123, Namespaces.Peer.CloudChannel)) == "Неизвестный чат 123")
        self.check("question", ru.exceptionsResetQuestion(1) == "Сбросить исключения чатов: 1?" && en.exceptionsResetQuestion(1) == "Reset the exceptions of 1 chat?" && en.exceptionsResetQuestion(12) == "Reset the exceptions of 12 chats?")
        self.check("summary", ru.exceptionSummary(TGHubChatException(save: .never, read: .never, typing: .default)) == "Не сохранять · Никогда не читать")
        var weaker = TGHubWeakerChats([], kind: nil, settings: .default)
        for strings in [ru, en] {
            weaker.always = 0
            weaker.onAction = 0
            let parts: (Bool) -> [String] = { staysElsewhere in
                return strings.exceptionsResetText(weaker, staysElsewhere: staysElsewhere).components(separatedBy: "\n\n")
            }
            self.check("no warning", parts(false).count == 1 && parts(true).count == 2)
            weaker.always = 7
            weaker.onAction = 5
            let all = parts(true)
            self.check("warnings", all.count == 4 && all[1].contains(": 7.") && all[2].contains(": 5."))
        }
    }
}

#endif
