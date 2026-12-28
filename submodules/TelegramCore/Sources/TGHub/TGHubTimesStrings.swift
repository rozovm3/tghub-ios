import Foundation

// TGHub: the strings of "Last Seen and Read Time" (docs/spec/read-date-last-seen.md in the TGHub repository), the same on
// all three platforms. The days and times put in are made by TelegramStringFormatting (TGHubTimesFormat.swift).

public extension TGHubStrings {
    // Behavior ▸ Last Seen and Read Time
    var sectionTimes: String { return self.pick("Онлайн и прочтение", "Last Seen and Read Time") }
    var saveReadDates: String { return self.pick("Сохранять дату чтения", "Save read time") }
    var saveLastSeen: String { return self.pick("Сохранять последний онлайн", "Save last seen") }
    var timesFooter: String { return self.pick("Когда собеседник прочитал ваше сообщение и когда он точно пользовался Telegram — для случаев, когда Telegram этого не показывает. TGHub запоминает только то, что Telegram и так прислал этому устройству, и ничего дополнительно не запрашивает. Одна последняя запись на человека, только на этом устройстве. Настройка общая, записи у каждого аккаунта свои. Выключение прячет записи, «Очистить» удаляет их во всех аккаунтах.", "When the other person read your message and when they certainly used Telegram, for the cases when Telegram does not show it. TGHub remembers only what Telegram has sent to this device anyway and asks for nothing more. One last record per person, on this device only. The setting is shared, each account has its own records. Switching off hides the records, “Clear” deletes them in all accounts.") }
    var clearTimes: String { return self.pick("Очистить", "Clear") }
    var clearTimesConfirm: String { return self.pick("Удалить сохранённые времена всех людей во всех аккаунтах?", "Delete the saved times of all people in all accounts?") }

    // Last seen
    func seenNotBefore(_ moment: String) -> String { return self.pick("был(а) не раньше \(moment)", "last seen no earlier than \(moment)") }
    /// Where the whole line has no room.
    func notBefore(_ moment: String) -> String { return self.pick("не раньше \(moment)", "no earlier than \(moment)") }
    func seenAbout(_ moment: String) -> String { return self.pick("был(а) ≈ \(moment)", "last seen ≈ \(moment)") }
    func telegramSays(_ status: String) -> String { return "Telegram: \(status)" }
    var youHideYours: String { return self.pick("Вы скрыли своё время, поэтому не видите чужое", "You hide your time, so you do not see that of others") }

    // Moments
    var yesterday: String { return self.pick("вчера", "yesterday") }
    /// `day`: "yesterday" or a date.
    func dayAt(_ day: String, time: String) -> String { return self.pick("\(day) в \(time)", "\(day) at \(time)") }

    // Read time. `date`: nil for today and yesterday.
    func readAt(_ time: String) -> String { return self.pick("Прочитано в \(time)", "Read at \(time)") }
    func readYesterdayAt(_ time: String) -> String { return self.pick("Прочитано вчера в \(time)", "Read yesterday at \(time)") }
    func readOn(_ date: String, at time: String) -> String { return self.pick("Прочитано \(date) в \(time)", "Read on \(date) at \(time)") }
    func readBetween(_ from: String, _ to: String) -> String { return self.pick("Прочитано между \(from) и \(to)", "Read between \(from) and \(to)") }
    func readYesterdayBetween(_ from: String, _ to: String) -> String { return self.pick("Прочитано вчера между \(from) и \(to)", "Read yesterday between \(from) and \(to)") }
    func readOn(_ date: String, between from: String, _ to: String) -> String { return self.pick("Прочитано \(date) между \(from) и \(to)", "Read on \(date) between \(from) and \(to)") }

    /// By what it is known that the person was there; nil: a reason of a later version.
    func seenBy(_ reason: TGHubSeenReason?) -> String {
        switch reason {
        case .message:
            return self.pick("написал(а) сообщение", "wrote a message")
        case .edit:
            return self.pick("изменил(а) сообщение", "edited a message")
        case .reaction:
            return self.pick("поставил(а) реакцию", "reacted to a message")
        case .typing:
            return self.pick("печатал(а)", "was typing")
        case .recording:
            return self.pick("записывал(а) сообщение", "was recording a message")
        case .read:
            return self.pick("прочитал(а) ваше сообщение", "read your message")
        case .online:
            return self.pick("был(а) в сети до того, как время скрыли", "was online before the time was hidden")
        case .story:
            return self.pick("опубликовал(а) историю", "posted a story")
        case .called:
            return self.pick("звонил(а) вам", "called you")
        case .answered:
            return self.pick("ответил(а) на ваш звонок", "answered your call")
        case .declined:
            return self.pick("сбросил(а) ваш звонок", "declined your call")
        case .videoChat:
            return self.pick("вошёл(ла) в видеочат группы", "joined a video chat of a group")
        case .joined:
            return self.pick("вступил(а) в группу", "joined a group")
        case .left:
            return self.pick("вышел(ла) из группы", "left a group")
        case .pinned:
            return self.pick("закрепил(а) сообщение", "pinned a message")
        case .theme:
            return self.pick("сменил(а) тему чата", "changed the chat theme")
        case .timer:
            return self.pick("сменил(а) таймер чата", "changed the chat timer")
        case .screenshot:
            return self.pick("сделал(а) снимок экрана", "took a screenshot")
        case .photo:
            return self.pick("сменил(а) фото профиля", "changed the profile photo")
        case .name:
            return self.pick("сменил(а) имя", "changed the name")
        case .emojiStatus:
            return self.pick("сменил(а) эмодзи-статус", "changed the emoji status")
        case .storyView:
            return self.pick("посмотрел(а) вашу историю", "viewed your story")
        case .vote:
            return self.pick("проголосовал(а) в опросе", "voted in a poll")
        case .groupRead:
            return self.pick("прочитал(а) сообщение в группе", "read a message in a group")
        case .gift:
            return self.pick("подарил(а) подарок", "sent a gift")
        case .payment:
            return self.pick("прислал(а) платёж", "sent a payment")
        case .game:
            return self.pick("сыграл(а) в игру", "played a game")
        case nil:
            return self.pick("пользовался(лась) Telegram", "used Telegram")
        }
    }
}
