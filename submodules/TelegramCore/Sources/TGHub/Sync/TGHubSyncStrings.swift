import Foundation

// TGHub Sync: its texts. The same, letter for letter, on all three platforms: docs/spec/sync-clients.md in the TGHub
// repository. No codes and no technical words: what a person cannot act on is not said.

public extension TGHubStrings {
    var sync: String { return "Sync" }

    // Not connected
    var syncIntro: String { return self.pick("Сохранённые сообщения, медиа и настройки TGHub будут одинаковы на всех ваших устройствах. Всё шифруется на устройстве: сервер видит только размеры и время.", "Saved messages, media and TGHub settings will be the same on all your devices. Everything is encrypted on the device: the server sees only sizes and times.") }
    var syncPasteLink: String { return self.pick("Вставить ссылку", "Paste Link") }
    var syncPasteLinkFooter: String { return self.pick("Нужна ссылка от владельца сервера Sync. Нажмите на неё в чате или вставьте здесь.", "You need a link from the owner of a Sync server. Tap it in a chat or paste it here.") }
    var syncNoLink: String { return self.pick("В буфере обмена нет ссылки Sync.", "There is no Sync link in the clipboard.") }
    var syncWrongLink: String { return self.pick("Эта ссылка Sync повреждена. Попросите новую у владельца сервера.", "This Sync link is damaged. Ask the owner of the server for a new one.") }
    var syncAlreadyConnected: String { return self.pick("Sync уже подключён. Чтобы перейти на другой сервер, сначала отключите это устройство.", "Sync is already connected. To use another server, disconnect this device first.") }

    // How it goes, and "Diagnostics"
    var syncLast: String { return self.pick("Последняя синхронизация", "Last synced") }
    var syncNever: String { return self.pick("ещё не было", "never") }
    func syncToday(_ time: String) -> String { return self.pick("сегодня в \(time)", "today at \(time)") }
    func syncFiles(_ count: Int) -> String { return self.pick("файлов \(count)", count == 1 ? "1 file" : "\(count) files") }
    func syncRecordsAndFiles(_ records: Int, _ files: Int) -> String { return self.pick("записей \(records)", records == 1 ? "1 record" : "\(records) records") + ", " + self.syncFiles(files) }
    /// `limit`: nil if there is none.
    func syncUsedOf(_ used: String, _ limit: String?) -> String {
        guard let limit else {
            return used
        }
        return self.pick("\(used) из \(limit)", "\(used) of \(limit)")
    }
    var syncDiagnostics: String { return self.pick("Диагностика", "Diagnostics") }
    var syncServerMedia: String { return self.pick("Медиа на сервере", "Media on the server") }
    var syncServerTexts: String { return self.pick("Тексты на сервере", "Texts on the server") }
    var syncWaitUpload: String { return self.pick("Ждут отправки", "Waiting to upload") }
    var syncWaitDownload: String { return self.pick("Ждут загрузки", "Waiting to download") }
    var syncLastError: String { return self.pick("Последняя ошибка", "Last error") }
    var syncNoError: String { return self.pick("не было", "none") }
    var syncCoreVersion: String { return self.pick("Версия ядра Sync", "Sync core version") }
    var syncAppVersion: String { return self.pick("Версия TGHub", "TGHub version") }
    var syncCopyDiagnostics: String { return self.pick("Скопировать диагностику", "Copy Diagnostics") }
    var syncCopyDiagnosticsFooter: String { return self.pick("В копии нет адреса сервера, ключей, имён, ID и текстов сообщений.", "The copy has no server address, keys, names, IDs or message texts.") }
    // Only in the copy
    var syncSystem: String { return self.pick("Система", "System") }
    var syncNow: String { return self.pick("Время", "Time") }
    var syncWarnings: String { return self.pick("Предупреждения", "Warnings") }
    func syncOnOff(_ value: Bool) -> String { return self.pick(value ? "вкл." : "выкл.", value ? "on" : "off") }

    func syncFault(_ kind: TGHubSyncFault.Kind) -> String {
        switch kind {
        case .noNetwork:
            return self.pick("нет сети", "no network")
        case .noAnswer:
            return self.pick("сервер не отвечает", "the server does not respond")
        case .refused:
            return self.pick("сервер отказал в подключении", "the server refused the connection")
        case .notSecure:
            return self.pick("защищённое соединение не установлено", "no secure connection was made")
        case .noRoom:
            return self.pick("место на сервере закончилось", "the server is out of space")
        case .file:
            return self.pick("не удалось прочитать или записать файл на устройстве", "a file on this device could not be read or written")
        case .other:
            return self.pick("другое", "other")
        }
    }

    // The question about a link
    var syncConnectQuestion: String { return self.pick("Подключиться к серверу Sync?", "Connect to this Sync server?") }
    var syncFirstDevice: String { return self.pick("Это моё первое устройство", "This is my first device") }
    var syncFurtherDevice: String { return self.pick("У меня уже есть Sync на другом устройстве", "I already use Sync on another device") }
    var syncConnecting: String { return self.pick("Подключение…", "Connecting…") }
    var syncStopConnecting: String { return self.pick("Отменить подключение", "Cancel Connecting") }

    // Connected
    var syncStatus: String { return self.pick("Состояние", "Status") }
    var syncUpToDate: String { return self.pick("Синхронизировано", "Up to date") }
    var syncSyncing: String { return self.pick("Синхронизация…", "Syncing…") }
    var syncUnreachable: String { return self.pick("Нет связи с сервером", "Server unreachable") }
    var syncStopped: String { return self.pick("Остановлено", "Stopped") }
    func syncStatusTitle(_ status: TGHubSyncState.Status) -> String {
        switch status {
        case .upToDate:
            return self.syncUpToDate
        case .syncing:
            return self.syncSyncing
        case .unreachable:
            return self.syncUnreachable
        case .stopped:
            return self.syncStopped
        }
    }
    var syncConnectDevice: String { return self.pick("Подключить устройство", "Connect a Device") }
    var syncDevices: String { return self.pick("Устройства", "Devices") }
    var syncUploadMedia: String { return self.pick("Отправлять медиа", "Upload Media") }
    var syncWifiOnly: String { return self.pick("Только по Wi-Fi", "Wi-Fi Only") }
    var syncDownloadMedia: String { return self.pick("Загружать фото и голосовые сами", "Auto-Download Photos and Voice") }
    var syncFileOnServer: String { return self.pick("На сервере Sync. Нажмите, чтобы загрузить", "On the Sync server. Tap to download") }
    var syncFileOnServerShort: String { return self.pick("На сервере Sync", "On the Sync server") }
    var syncUsed: String { return self.pick("Занято на сервере", "Used on the Server") }
    var syncServer: String { return self.pick("Сервер", "Server") }
    var syncDisconnectThis: String { return self.pick("Отключить это устройство", "Disconnect This Device") }
    var syncDisconnectThisText: String { return self.pick("Всё сохранённое останется на этом устройстве. Остальные устройства продолжат работать.", "Everything saved stays on this device. Your other devices go on as before.") }
    var syncDisconnect: String { return self.pick("Отключить", "Disconnect") }
    func syncErasedElsewhere(_ count: Int) -> String { return self.pick("Записей, стёртых на других устройствах за последние 7 дней: \(count). Они удалятся", "Records erased on your other devices in the last 7 days: \(count). They will be deleted") }
    var syncRestoreAndDisconnect: String { return self.pick("Вернуть их и отключить", "Restore Them and Disconnect") }
    var syncLeaving: String { return self.pick("Отключение… Сначала отправляется то, что ещё не ушло на сервер.", "Disconnecting… What has not reached the server yet is sent first.") }
    var syncLeaveNow: String { return self.pick("Отключить, не дожидаясь", "Disconnect Without Waiting") }
    var syncLeaveNowText: String { return self.pick("Другие устройства не узнают об отключении и не получат то, что ещё не отправлено. Отключите это устройство на одном из них.", "Your other devices will not learn of it and will not get what has not been sent. Disconnect this device on one of them.") }

    // The terms after the end of a connection
    var syncTermsHeld: String { return self.pick("Очистка по срокам остановлена. Проверьте сроки хранения", "Clean-up by age is paused. Check how long messages are kept") }
    var syncKeepTerms: String { return self.pick("Оставить эти сроки", "Keep These Terms") }
    var syncChangeTerms: String { return self.pick("Изменить", "Change") }

    // What is saved of the connection cannot be read
    var syncCannotOpen: String { return self.pick("Sync сейчас не может прочитать свои данные на этом устройстве и попробует ещё раз сам. Всё сохранённое на месте.", "Sync cannot read its data on this device right now and will try again by itself. Everything saved is still here.") }

    // The proxy
    var syncProxyMtproto: String { return self.pick("Sync не работает через MTProto-прокси. Выключите прокси или используйте SOCKS5.", "Sync does not work through an MTProto proxy. Turn it off or use SOCKS5.") }
    var syncProxySystem: String { return self.pick("Для Telegram включён прокси. Sync может работать через него только на iOS 17 и новее и не подключается напрямую, чтобы не раскрыть ваш адрес.", "A proxy is on for Telegram. Sync can use it only on iOS 17 or later, and does not connect directly, so as not to reveal your address.") }

    // A code for another device
    var syncEnterThisCode: String { return self.pick("Введите этот код в TGHub на новом устройстве: Настройки → TGHub → Sync", "Enter this code in TGHub on the new device: Settings → TGHub → Sync") }
    func syncCodeValidUntil(_ time: String) -> String { return self.pick("Код действует до \(time)", "The code is valid until \(time)") }
    var syncGettingCode: String { return self.pick("Получение кода…", "Getting a code…") }
    var syncNewCode: String { return self.pick("Новый код", "New Code") }
    var syncConnectDeviceQuestion: String { return self.pick("Подключить это устройство к вашей истории?", "Connect this device to your history?") }
    var syncConnectDeviceText: String { return self.pick("Оно сможет читать всё, что сохранено в Sync. Сверьте название и время входа.", "It will be able to read everything saved in Sync. Check its name and login time.") }
    var syncConnect: String { return self.pick("Подключить", "Connect") }
    var syncDecline: String { return self.pick("Отклонить", "Decline") }
    var syncDeviceConnected: String { return self.pick("Устройство подключено.", "The device is connected.") }
    var syncCodeUnavailable: String { return self.pick("Сейчас код получить нельзя. Проверьте связь с сервером и попробуйте ещё раз.", "A code cannot be made now. Check the connection to the server and try again.") }
    var syncInviteTooYoung: String { return self.pick("Это устройство подключено меньше суток и пока не может подключать другие. Получите код на устройстве, с которого вы начали Sync, или подождите.", "This device was connected less than a day ago and cannot connect others yet. Get the code on the device you started Sync with, or wait.") }
    var syncInviteAnyway: String { return self.pick("Всё равно показать код", "Show a Code Anyway") }

    // The code from another device
    var syncCodeTitle: String { return self.pick("Код", "Code") }
    var syncEnterCode: String { return self.pick("Введите код с подключённого устройства", "Enter the code from a connected device") }
    var syncEnterCodeFooter: String { return self.pick("На подключённом устройстве: Настройки → TGHub → Sync → Подключить устройство.", "On the connected device: Settings → TGHub → Sync → Connect a Device.") }
    var syncApproveOnOther: String { return self.pick("Подтвердите подключение на другом устройстве.", "Confirm the connection on the other device.") }

    // Why connecting has ended
    var syncWrongCode: String { return self.pick("Неверный код. Попросите новый код на подключённом устройстве.", "Wrong code. Get a new one on the connected device.") }
    var syncThreeFailures: String { return self.pick("Код не подошёл три раза. Если вы не ошибались, кто-то может вмешиваться в связь с сервером.", "The code failed three times. If you made no mistake, somebody may be interfering with the connection.") }
    var syncCodeTimeout: String { return self.pick("Время действия кода вышло. Нужен новый код.", "The code has expired. A new one is needed.") }
    var syncRefused: String { return self.pick("Подключение отклонено на другом устройстве.", "The connection was declined on the other device.") }
    var syncTooManyDevices: String { return self.pick("Подключено слишком много устройств. Сначала отключите одно из них.", "Too many devices are connected. Disconnect one of them first.") }
    var syncInvitationGone: String { return self.pick("Приглашение уже использовано или больше не действует. Попросите новую ссылку у владельца сервера. Если Sync уже есть на другом устройстве, подключитесь по коду с него.", "The invitation has been used or is no longer valid. Ask the owner of the server for a new link. If you already use Sync on another device, connect with a code from it.") }
    var syncWrongServer: String { return self.pick("По этому адресу отвечает не тот сервер, который указан в ссылке, или его версия не подходит. Проверьте ссылку и обновите TGHub.", "The server at this address is not the one in the link, or its version does not match. Check the link and update TGHub.") }
    var syncDenied: String { return self.pick("Владелец сервера закрыл доступ.", "The owner of the server has closed the access.") }
    var syncTelegramUnavailable: String { return self.pick("Telegram не сообщил, как называется этот сеанс. Проверьте связь и попробуйте ещё раз.", "Telegram did not say how this session is listed. Check the connection and try again.") }
    var syncJoinFailed: String { return self.pick("Не удалось подключиться. Попробуйте ещё раз.", "Could not connect. Try again.") }

    // Devices
    var syncThisDevice: String { return self.pick("Это устройство", "This device") }
    func syncConnectedOn(_ date: String) -> String { return self.pick("Подключено \(date)", "Connected \(date)") }
    func syncLoggedInOn(_ date: String) -> String { return self.pick("Вход: \(date)", "Logged in: \(date)") }
    var syncSessionEnded: String { return self.pick("Его сеанс Telegram завершён", "Its Telegram session has ended") }
    var syncDisconnected: String { return self.pick("Отключено", "Disconnected") }
    var syncDevicesFooter: String { return self.pick("Нажмите на устройство, чтобы отключить его.", "Tap a device to disconnect it.") }
    var syncDisconnectDevice: String { return self.pick("Отключить от Sync", "Disconnect from Sync") }
    var syncDisconnectDeviceText: String { return self.pick("Устройство перестанет получать новое. То, что оно уже получило, останется на нём.", "It will stop receiving anything new. What it already has stays on it.") }
    var syncStolen: String { return self.pick("Устройство украдено или потеряно", "The device was stolen or lost") }
    var syncLastHad: String { return self.pick("Когда оно было у вас в последний раз?", "When did you last have it?") }
    var syncUndoText: String { return self.pick("Всё, что оно записало после этого, будет отменено на всех устройствах.", "Everything it wrote after that will be undone on all devices.") }
    var syncUndoSoon: String { return self.pick("Отключить устройство можно в любое время. Отменить всё, что оно записало, получится только в течение 7 дней после кражи.", "You can disconnect the device at any time. Everything it wrote can be undone only within 7 days of the theft.") }
    var syncEndSession: String { return self.pick("Завершите и его сеанс Telegram: Настройки → Устройства.", "End its Telegram session too: Settings → Devices.") }
    var syncTooYoung: String { return self.pick("Это устройство подключено меньше суток и пока не может отключать другие.", "This device was connected less than a day ago and cannot disconnect others yet.") }
    var syncUndoNotKnown: String { return self.pick("Неизвестно, что устройство записало к этому времени. Выберите более позднее время или отключите без отмены.", "It is not known what it had written by then. Choose a later time, or disconnect without undoing.") }
    var syncUndoNotKnownDisconnected: String { return self.pick("Неизвестно, что устройство записало к этому времени. Выберите более позднее время.", "It is not known what it had written by then. Choose a later time.") }
    var syncDevicePending: String { return self.pick("Отключается…", "Disconnecting…") }
    var syncDeviceUndoing: String { return self.pick("Записанное им отменяется…", "What it wrote is being undone…") }
    var syncCheckTerms: String { return self.pick("Проверьте сроки хранения: TGHub → \(self.messageHistory). После отмены могли вернуться прежние.", "Check how long messages are kept: TGHub → \(self.messageHistory). Undoing may have brought earlier terms back.") }
    var syncRevokeFailed: String { return self.pick("Не удалось отключить устройство. Попробуйте ещё раз.", "Could not disconnect the device. Try again.") }

    // Erasing
    var syncEraseQuestion: String { return self.pick("Где удалить?", "Delete where?") }
    var syncEraseEverywhere: String { return self.pick("На всех устройствах", "On all devices") }
    var syncEraseHere: String { return self.pick("Только на этом", "Only on this one") }

    // "Storage usage": what the server has is cleared on this device, or deleted everywhere
    var syncClearHere: String { return self.pick("Очистить на устройстве", "Clear on This Device") }
    var syncDeleteEverywhere: String { return self.pick("Удалить везде", "Delete Everywhere") }
    var syncDeleteEverywhereText: String { return self.pick("Файлы будут удалены на сервере и на всех устройствах. Вернуть их нельзя.", "The files will be deleted on the server and on all devices. They cannot be brought back.") }
    func syncClearHereText(_ count: Int, _ size: String) -> String { return self.pick("Есть на сервере Sync: \(self.syncFiles(count)), \(size). Их можно очистить на этом устройстве и загрузить снова нажатием. Если отключить Sync или если файлы сотрут с сервера, загрузить их будет нельзя.", "On the Sync server: \(self.syncFiles(count)), \(size). You can clear them on this device and load them again with a tap. If you disconnect Sync or the files are deleted from the server, they cannot be loaded any more.") }
    var syncClearHereNothing: String { return self.pick("На этом устройстве нет файлов, которые есть и на сервере Sync.", "No files on this device are on the Sync server too.") }
    var syncClearHereOffline: String { return self.pick("Нет связи с сервером Sync. Очистить на устройстве можно только то, что есть на сервере, а сейчас это не проверить.", "No connection to the Sync server. Only what is on the server can be cleared on this device, and that cannot be checked now.") }
    /// Nil: nothing stays.
    func syncClearHereLeft(notYet: Int, never: Int) -> String? {
        var lines: [String] = []
        if notYet > 0 {
            lines.append(self.pick("Останутся здесь, на сервере их пока нет: \(self.syncFiles(notYet)).", "These stay here, they are not on the server yet: \(self.syncFiles(notYet))."))
        }
        if never > 0 {
            lines.append(self.pick("Останутся здесь, Sync их не передаёт: \(self.syncFiles(never)).", "These stay here, Sync does not carry them: \(self.syncFiles(never))."))
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
    var syncDeleteLeft: String { return self.pick("Удалить и их", "Delete Them Too") }
    func syncDeleteLeftText(_ count: Int) -> String { return self.pick("Будут удалены \(self.syncFiles(count)), которых нет на сервере. Возможно, это последняя копия. Вернуть их нельзя.", "This deletes \(self.syncFiles(count)) the server does not have. It may be the last copy. They cannot be brought back.") }

    // Hidden after a device was disconnected
    /// `devices`: which ones it was, if that is known. Nowhere that they had written the records: the user's own old ones
    /// can be among them.
    func syncHidden(_ count: Int, devices: [String]) -> String {
        let names = devices.joined(separator: ", ")
        if names.isEmpty {
            return self.pick("Скрыто записей: \(count). Посмотрите их перед удалением: среди них могут быть и ваши", "Hidden records: \(count). Look at them before deleting: some may be your own")
        }
        return self.pick("Скрыто записей: \(count) — после отключения: \(names). Посмотрите их перед удалением: среди них могут быть и ваши", "Hidden records: \(count), after disconnecting: \(names). Look at them before deleting: some may be your own")
    }
    var syncShowHidden: String { return self.pick("Посмотреть скрытое", "Show What Is Hidden") }
    var syncHiddenTitle: String { return self.pick("Скрытые записи", "Hidden Records") }
    var syncHiddenFooter: String { return self.pick("Нажмите на запись, чтобы вернуть или удалить её.", "Tap a record to bring it back or delete it.") }
    var syncHiddenNone: String { return self.pick("Скрытых записей нет.", "There are no hidden records.") }
    var syncHiddenMedia: String { return self.pick("Медиа", "Media") }
    var syncHiddenChat: String { return self.pick("Неизвестный чат", "Unknown chat") }
    func syncHiddenBy(_ devices: [String]) -> String { return self.pick("После отключения: \(devices.joined(separator: ", "))", "After disconnecting: \(devices.joined(separator: ", "))") }

    // Another invitation of the same server
    var syncRenewQuestion: String { return self.pick("Использовать новую ссылку?", "Use the new link?") }
    var syncRenew: String { return self.pick("Использовать", "Use") }
    var syncBringBack: String { return self.pick("Вернуть", "Bring back") }
    var syncDeleteHidden: String { return self.pick("Удалить", "Delete") }
    var syncDeleteHiddenText: String { return self.pick("Скрытые записи будут удалены с этого устройства. Вернуть их здесь будет нельзя.", "The hidden records will be deleted from this device. They cannot be brought back here.") }

    // Stops
    var syncForked: String { return self.pick("Сервер показывает устройствам разное. Синхронизация остановлена, сохранённое на месте. Свяжитесь с владельцем сервера.", "The server shows devices different things. Sync has stopped; what is saved is safe. Contact the owner of the server.") }
    func syncLogForked(_ device: String) -> String { return self.pick("Записи устройства «\(device)» пришли в двух разных видах: его данные скопировали, или сервер показывает разное. Синхронизация остановлена, сохранённое на месте. Отключите это устройство и подключите его заново. Если это не помогло, свяжитесь с владельцем сервера.", "The records of the device “\(device)” have come in two different forms: its data was copied, or the server shows different things. Sync has stopped; what is saved is safe. Disconnect this device and connect it again. If that does not help, contact the owner of the server.") }
    var syncTryAgain: String { return self.pick("Попробовать ещё раз", "Try Again") }
    var syncTryAgainText: String { return self.pick("Продолжайте, только если владелец сервера объяснил, что произошло.", "Go on only if the owner of the server has explained what happened.") }
    var syncRemoved: String { return self.pick("Это устройство отключено от Sync. Всё сохранённое осталось здесь. Если отключали не вы, создайте Sync заново и завершите чужие сеансы Telegram.", "This device was disconnected from Sync. Everything saved is still here. If it was not you, set up Sync again and end the other Telegram sessions.") }
    var syncLost: String { return self.pick("На сервере больше нет записей этого устройства. Всё сохранённое осталось здесь. Подключите устройство заново.", "The server no longer has this device's records. Everything saved is still here. Connect the device again.") }
    var syncBroken: String { return self.pick("Подключение к Sync на этом устройстве потеряно. Всё сохранённое осталось здесь. Подключите устройство заново.", "The connection to Sync on this device was lost. Everything saved is still here. Connect the device again.") }
    var syncCreateAgain: String { return self.pick("Создать Sync заново", "Set Up Sync Again") }
    var syncConnectByCode: String { return self.pick("Подключиться по коду", "Connect with a Code") }

    /// `device`: whose records came in two forms, if that is known.
    func syncStop(_ reason: TGHubSyncStopReason, device: String?) -> String {
        switch reason {
        case .removed:
            return self.syncRemoved
        case .fork:
            if let device, !device.isEmpty {
                return self.syncLogForked(device)
            }
            return self.syncForked
        case .lost:
            return self.syncLost
        case .damaged:
            return self.syncBroken
        }
    }

    func syncProxy(_ problem: TGHubSyncProxyProblem) -> String {
        switch problem {
        case .mtproto:
            return self.syncProxyMtproto
        case .system:
            return self.syncProxySystem
        }
    }

    func syncPairingFailed(_ failure: TGHubSyncPairingFailure) -> String {
        switch failure {
        case .code:
            return self.syncWrongCode
        case .timeout:
            return self.syncCodeTimeout
        case .refused:
            return self.syncRefused
        case .suspicious:
            return self.syncThreeFailures
        case .full:
            return self.syncTooManyDevices
        }
    }

    func syncJoinProblem(_ problem: TGHubSyncJoinProblem, proxy: TGHubSyncProxyProblem?) -> String {
        switch problem {
        case .invitation:
            return self.syncInvitationGone
        case .code:
            return self.syncWrongCode
        case let .pairing(failure):
            return self.syncPairingFailed(failure)
        case .tooManyAttempts:
            return self.syncThreeFailures
        case .server:
            return self.syncWrongServer
        case .denied:
            return self.syncDenied
        case .proxy:
            return self.syncProxy(proxy ?? .mtproto)
        case .telegram:
            return self.syncTelegramUnavailable
        case .failed:
            return self.syncJoinFailed
        }
    }

    // Warnings
    var syncHideWarnings: String { return self.pick("Скрыть предупреждения", "Hide Warnings") }

    // Ghost Mode on several devices
    var ghostModeOffElsewhere: String { return self.pick("Режим призрака выключен с другого устройства", "Ghost Mode was turned off from another device") }
    var ghostModeKeepOnHere: String { return self.pick("Оставить здесь", "Keep On Here") }
    var ghostModeOffQuestion: String { return self.pick("Выключить режим призрака?", "Turn off Ghost Mode?") }
    func ghostModeOffItemQuestion(_ item: String) -> String { return self.pick("Выключить «\(item)»?", "Turn off “\(item)”?") }
    var ghostModeOffHere: String { return self.pick("Только на этом устройстве", "Only on This Device") }
    var ghostModeOffEverywhere: String { return self.pick("На всех устройствах", "On All Devices") }
    var ghostModeChangedElsewhere: String { return self.pick("Режим призрака изменён на другом устройстве", "Ghost Mode was changed on another device") }

    /// `date`: the notice's moment in words, if it is known.
    func syncNotice(_ notice: TGHubSyncNotice, date: String?) -> String {
        let device = notice.device.flatMap { $0.isEmpty ? nil : $0 } ?? self.pick("другое устройство", "another device")
        switch notice.kind {
        case .server:
            return self.pick("Отвечает не тот сервер, к которому вы подключались, или его версия не подходит. Обновите TGHub или спросите владельца сервера.", "The server that answers is not the one you connected to, or its version does not match. Update TGHub or ask the owner of the server.")
        case .restored:
            if let date {
                return self.pick("Сервер восстановлен из копии от \(date). Проверьте список устройств и то, что удаляли после этого.", "The server was restored from a backup of \(date). Check the devices and what you have deleted since.")
            }
            return self.pick("Сервер восстановлен из копии. Проверьте список устройств и то, что удаляли недавно.", "The server was restored from a backup. Check the devices and what you have deleted lately.")
        case .noRoom:
            return self.pick("На сервере закончилось место. Новое ждёт на этом устройстве.", "The server is out of space. New records wait on this device.")
        case .denied:
            return self.syncDenied
        case .withheld:
            return self.pick("Сервер не отдаёт часть записей (\(device)). Спросите владельца сервера.", "The server keeps back some records (\(device)). Ask the owner of the server.")
        case .silent:
            return self.pick("Уже две недели ничего не приходило: \(device). Если оно вам больше не нужно, отключите его.", "Nothing has come for two weeks from: \(device). If you no longer use it, disconnect it.")
        case .notUnderstood:
            return self.pick("Часть новых записей понятна только новой версии. Обновите TGHub на этом устройстве.", "Some new records need a newer version. Update TGHub on this device.")
        case .notRemoved:
            return self.pick("Не удалось отключить: \(device). Попробуйте ещё раз.", "Could not disconnect: \(device). Try again.")
        case .stillCounts:
            return self.pick("Не удалось отменить всё, что записало отключённое устройство (\(device)). Проверьте настройки TGHub и последние удаления.", "Not everything written by the disconnected device (\(device)) could be undone. Check the TGHub settings and the latest deletions.")
        case .unreadable:
            return self.pick("Часть записей не удалось прочитать: \(device). Возможно, их прочитают другие ваши устройства.", "Some records could not be read: \(device). Your other devices may be able to read them.")
        case .noSnapshot:
            return self.pick("Более старые сообщения пока не удаётся получить с сервера. TGHub попробует ещё раз.", "Older messages cannot be read from the server yet. TGHub will try again.")
        case .clock:
            return self.pick("Одна из записей помечена будущим временем. Проверьте часы на своих устройствах.", "One of the records is dated in the future. Check the clocks of your devices.")
        case .removedDevice:
            return self.pick("От Sync отключено устройство: \(device). Если это сделали не вы, проверьте список устройств и сеансы Telegram.", "A device was disconnected from Sync: \(device). If it was not you, check the devices and the Telegram sessions.")
        case .contradicts:
            return self.pick("Сведения устройств расходятся: \(device). Спросите владельца сервера.", "What the devices report does not match: \(device). Ask the owner of the server.")
        case .leftOut:
            return self.pick("Это устройство не может читать новые записи: ему не передали доступ (\(device)). Если вы об этом ничего не знаете, отключите то устройство.", "This device cannot read new records: it was not given access to them (\(device)). If you know nothing of this, disconnect that device.")
        case .unsent:
            return self.pick("Часть записей осталась только на этом устройстве.", "Some records stayed on this device only.")
        case .alsoRemoved:
            return self.pick("Вместе с ним отключены: \(device). Их подключило отключённое устройство. Если какое-то из них ваше, подключите его заново.", "Disconnected together with it: \(device). The disconnected device had connected them. If one of them is yours, connect it again.")
        case .nothingSince:
            return self.pick("Устройство отключено: \(device). После указанного времени оно ничего не записало, отменять нечего. Если что-то всё же не так, отключите его ещё раз с более ранним временем.", "Disconnected: \(device). It wrote nothing after the time you gave, so there is nothing to undo. If something is still wrong, disconnect it again with an earlier time.")
        case .inviteGone:
            return self.pick("Сервер больше не знает ваш Sync: возможно, его восстановили из копии. Попросите у владельца сервера новую ссылку и вставьте её здесь. Всё сохранённое на месте.", "The server no longer knows your Sync: it may have been restored from a backup. Ask the owner of the server for a new link and paste it here. Everything saved is still here.")
        case .recovery:
            if let name = notice.device, !name.isEmpty {
                return self.pick("На устройстве «\(name)» задан ключ восстановления Sync. С ним можно читать новые записи и отключать устройства. Если это сделали не вы, отключите это устройство как украденное.", "A recovery key for Sync was set on “\(name)”. With it one can read new records and disconnect devices. If it was not you, disconnect that device as stolen.")
            }
            return self.pick("Задан новый ключ восстановления Sync. С ним можно читать новые записи и отключать устройства. Если это сделали не вы, отключите Sync на всех устройствах и создайте его заново.", "A new recovery key for Sync was set. With it one can read new records and disconnect devices. If it was not you, disconnect Sync on all devices and set it up again.")
        case .recoveryEnded:
            return self.pick("Ключ восстановления Sync больше не действует.", "The recovery key for Sync is no longer valid.")
        }
    }
}
