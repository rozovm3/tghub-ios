import Foundation

// TGHub: the strings of the interface settings ("Appearance", "Behavior") and of what they add. The same, letter for
// letter, on all three platforms: docs/spec/interface.md in the TGHub repository, "Тексты".

public extension TGHubStrings {
    // Settings ▸ TGHub
    var accountSettingsFooter: String { return self.pick("Свои у каждого аккаунта.", "Separate for each account.") }
    var sharedSettingsFooter: String { return self.pick("Общие для всех аккаунтов.", "Shared by all accounts.") }
    var interfaceAppearance: String { return self.pick("Внешний вид", "Appearance") }
    var interfaceBehavior: String { return self.pick("Поведение", "Behavior") }

    // Appearance ▸ Messages
    var sectionMessages: String { return self.pick("Сообщения", "Messages") }
    var removeMessageTails: String { return self.pick("Убрать хвост у сообщений", "Remove message tails") }
    var hideShareButton: String { return self.pick("Скрыть боковую кнопку «Поделиться»", "Hide side Share button") }
    var showForwardCount: String { return self.pick("Показывать число пересылок", "Show forward count") }
    var showOnlineIndicator: String { return self.pick("Показывать индикатор онлайна", "Show online indicator") }
    var pollResultsBeforeVoting: String { return self.pick("Итоги до голосования", "Results before voting") }
    var pollResultsBeforeVotingText: String { return self.pick("Голоса у каждого варианта опроса, пока вы не проголосовали", "Votes for each poll option before you vote") }
    var filterZalgo: String { return self.pick("Фильтр «zalgo»", "“Zalgo” filter") }
    var filterZalgoText: String { return self.pick("Убирает значки, которые наползают на соседние строки", "Removes marks that spill over other lines") }
    var messagesFooter: String { return self.pick("Индикатор онлайна — точка на аватарах в группах. Метки «изменено» и «удалено» настраиваются в «Сохранении сообщений».", "The online indicator is a dot on avatars in groups. The “edited” and “deleted” marks are set in “Message saving”.") }

    // Appearance ▸ Time and numbers
    var sectionTimeAndNumbers: String { return self.pick("Время и числа", "Time and numbers") }
    var timeWithSeconds: String { return self.pick("Время с секундами", "Time with seconds") }
    var timeWithSecondsText: String { return "12:34 → 12:34:56" }
    var exactNumbers: String { return self.pick("Числа без округления", "Exact numbers") }
    var exactNumbersText: String { return self.pick("1,2K → 1 234", "1.2K → 1,234") }
    var relativeLastSeen: String { return self.pick("Относительное время онлайна", "Relative last seen") }
    func relativeLastSeenText(_ isOn: Bool) -> String {
        if isOn {
            return self.pick("был(а) 5 минут назад", "last seen 5 minutes ago")
        } else {
            return self.pick("был(а) в 12:34:56", "last seen at 12:34:56")
        }
    }

    // Appearance ▸ Profile
    var sectionProfile: String { return self.pick("Профиль", "Profile") }
    var showIdAndDc: String { return self.pick("Показывать ID и DC", "Show ID and DC") }
    var showIdAndDcHidden: String { return self.pick("Не показывать", "Don't show") }
    var showIdAndDcTelegramApi: String { return "Telegram API" }
    var showIdAndDcBotApi: String { return "Bot API" }
    var hidePhoneNumber: String { return self.pick("Скрыть номер телефона", "Hide phone number") }
    var numberHidden: String { return self.pick("Номер скрыт", "Number hidden") }
    var profileFooter: String { return self.pick("Bot API добавляет минус для групп и −100 для супергрупп и каналов. Номер скрывается только на этом устройстве. Кто его видит, задаётся в разделе «Конфиденциальность».", "Bot API adds a minus sign for groups and −100 for supergroups and channels. The number is hidden on this device only. Who can see it is set in Privacy.") }

    // Behavior ▸ Message menu
    var sectionMessageMenu: String { return self.pick("Меню сообщения", "Message menu") }
    var menuItems: String { return self.pick("Пункты меню", "Menu items") }
    var menuCopyPhoto: String { return self.pick("Копировать фото", "Copy Photo") }
    var menuSaveToSavedMessages: String { return self.pick("Сохранить в Избранное", "Save to Saved Messages") }
    var menuRepeat: String { return self.pick("Повторить", "Repeat") }
    var menuClear: String { return self.pick("Очистить", "Clear") }
    var menuReport: String { return self.pick("Пожаловаться", "Report") }
    var menuDetails: String { return self.pick("Подробности", "Details") }
    var groupMessageMenu: String { return self.pick("Группировать меню сообщения", "Group message menu") }
    var messageMenuFooter: String { return self.pick("Группировка собирает основные действия в ряд значков внизу меню.", "Grouping puts the main actions in a row of icons at the bottom of the menu.") }

    // Behavior ▸ Archive
    var sectionArchive: String { return self.pick("Архив", "Archive") }
    var hideArchive: String { return self.pick("Скрыть архив из списка чатов", "Hide archive from chat list") }
    var openArchiveOnPull: String { return self.pick("Открывать архив при вытягивании", "Open archive on pull") }
    var disableUnarchiveSwipe: String { return self.pick("Отключить жест «Вернуть»", "Disable “Unarchive” swipe") }
    var archiveFooter: String { return self.pick("Скрытый архив открывается долгим нажатием на вкладку «Чаты». Свайп влево не будет возвращать чаты из архива.", "A hidden archive opens with a long press on the Chats tab. Swiping left will not unarchive chats.") }
    var archiveMenuItem: String { return self.pick("Архив", "Archive") }

    // Behavior ▸ Vibration, Translation
    var sectionVibration: String { return self.pick("Вибрация", "Vibration") }
    var inAppVibration: String { return self.pick("Вибрация в приложении", "In-app vibration") }
    var sectionTranslation: String { return self.pick("Перевод", "Translation") }
    var translateTo: String { return self.pick("Целевой язык", "Translate to") }
    var translateToAppLanguage: String { return self.pick("Язык приложения", "App language") }
    var translationSettings: String { return self.pick("Настройки перевода", "Translation settings") }

    // Behavior ▸ Accounts, and the menu of an account in the settings
    var sectionAccounts: String { return self.pick("Аккаунты", "Accounts") }
    var accountOrder: String { return self.pick("Порядок аккаунтов", "Account Order") }
    var changeAccountOrder: String { return self.pick("Изменить порядок", "Change Order") }

    // The "Details" window of a message
    var detailsMessageId: String { return self.pick("ID сообщения", "Message ID") }
    var detailsSent: String { return self.pick("Отправлено", "Sent") }
    var detailsEdited: String { return self.pick("Изменено", "Edited") }
    /// Not when it was deleted: Telegram does not tell that.
    var detailsDeletionNoticed: String { return self.pick("Удаление замечено", "Deletion noticed") }
    var detailsForwarded: String { return self.pick("Переслано, исходная дата", "Forwarded, original date") }
    var detailsSenderId: String { return self.pick("ID отправителя", "Sender ID") }
    var detailsChatId: String { return self.pick("ID чата", "Chat ID") }
    var detailsViews: String { return self.pick("Просмотры", "Views") }
    var detailsForwards: String { return self.pick("Пересылки", "Forwards") }
    var detailsFile: String { return self.pick("Файл", "File") }
    var detailsSize: String { return self.pick("Размер", "Size") }
    var detailsFileDc: String { return self.pick("DC файла", "File DC") }
}
