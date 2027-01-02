import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import TelegramUIPreferences
import TelegramStringFormatting
import TextFormat
import ItemListUI
import PresentationDataUtils
import AccountContext
import UndoUI

// TGHub: "Edit history" of a message: its previous versions, kept in the account's database when an edit was seen
// (TelegramCore/Sources/TGHub/TGHubMessageHistory.swift), oldest first, then the message as it is now, each drawn as
// its message bubble with its media.

private final class TGHubEditHistoryArguments {
    let context: AccountContext
    let copy: (EngineMessage) -> Void
    /// The version's place among the previous versions, oldest first.
    let delete: (Int) -> Void

    init(context: AccountContext, copy: @escaping (EngineMessage) -> Void, delete: @escaping (Int) -> Void) {
        self.context = context
        self.copy = copy
        self.delete = delete
    }
}

private enum TGHubEditHistoryEntry: ItemListNodeEntry {
    case header(Int32, String)
    case bubble(Int32, EngineMessage, PresentationData)
    case copy(Int32, String, EngineMessage)
    case delete(Int32, String)
    case empty(String)

    var section: ItemListSectionId {
        switch self {
        case let .header(index, _), let .bubble(index, _, _), let .copy(index, _, _), let .delete(index, _):
            return index
        case .empty:
            return 0
        }
    }

    var stableId: Int32 {
        switch self {
        case let .header(index, _):
            return index * 4
        case let .bubble(index, _, _):
            return index * 4 + 1
        case let .copy(index, _, _):
            return index * 4 + 2
        case let .delete(index, _):
            return index * 4 + 3
        case .empty:
            return 0
        }
    }

    static func ==(lhs: TGHubEditHistoryEntry, rhs: TGHubEditHistoryEntry) -> Bool {
        switch lhs {
        case let .header(index, text):
            if case .header(index, text) = rhs {
                return true
            }
            return false
        case let .bubble(index, message, presentationData):
            if case let .bubble(rhsIndex, rhsMessage, rhsPresentationData) = rhs, index == rhsIndex, message.stableId == rhsMessage.stableId, message.stableVersion == rhsMessage.stableVersion, message.text == rhsMessage.text, message.timestamp == rhsMessage.timestamp, presentationData.theme === rhsPresentationData.theme, presentationData.chatWallpaper == rhsPresentationData.chatWallpaper, presentationData.chatFontSize == rhsPresentationData.chatFontSize {
                return true
            }
            return false
        case let .copy(index, text, message):
            if case let .copy(rhsIndex, rhsText, rhsMessage) = rhs, index == rhsIndex, text == rhsText, message.stableId == rhsMessage.stableId, message.stableVersion == rhsMessage.stableVersion, message.text == rhsMessage.text {
                return true
            }
            return false
        case let .delete(index, text):
            if case .delete(index, text) = rhs {
                return true
            }
            return false
        case let .empty(text):
            if case .empty(text) = rhs {
                return true
            }
            return false
        }
    }

    static func <(lhs: TGHubEditHistoryEntry, rhs: TGHubEditHistoryEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! TGHubEditHistoryArguments
        switch self {
        case let .header(_, text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: self.section)
        case let .bubble(_, message, chatPresentationData):
            // The version as a message bubble on the chat's wallpaper, with its photo, video or file.
            return TGHubMessageBubblesItem(context: arguments.context, systemStyle: .glass, theme: chatPresentationData.theme, componentTheme: chatPresentationData.theme, strings: chatPresentationData.strings, sectionId: self.section, fontSize: chatPresentationData.chatFontSize, chatBubbleCorners: chatPresentationData.chatBubbleCorners, wallpaper: chatPresentationData.chatWallpaper, dateTimeFormat: chatPresentationData.dateTimeFormat, nameDisplayOrder: chatPresentationData.nameDisplayOrder, messages: [message])
        case let .copy(_, text, message):
            return ItemListActionItem(presentationData: presentationData, title: text, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                arguments.copy(message)
            })
        case let .delete(index, text):
            return ItemListActionItem(presentationData: presentationData, title: text, kind: .destructive, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                arguments.delete(Int(index) - 1)
            })
        case let .empty(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        }
    }
}

/// A version whose photo or video is not here: a line about it and its text, as a kept copy has in the chat.
private func tghubShownVersion(_ version: EngineMessage, languageCode: String) -> EngineMessage {
    guard version.media.contains(where: { $0 is TelegramMediaExpiredContent }) else {
        return EngineMessage(version._asMessage().tghubShownRich(languageCode: languageCode))
    }
    let strings = TGHubStrings(languageCode: languageCode)
    return EngineMessage(version._asMessage().tghubShown(note: strings.absentMedia(.notHere)))
}

public func tghubEditHistoryController(context: AccountContext, message: EngineMessage) -> ViewController {
    var presentImpl: ((ViewController) -> Void)?
    let refresh = ValuePromise<Int>(0, ignoreRepeated: false)
    var refreshCount = 0
    let arguments = TGHubEditHistoryArguments(context: context, copy: { version in
        UIPasteboard.general.string = version._asMessage().tghubWords
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        presentImpl?(UndoOverlayController(presentationData: presentationData, content: .copy(text: presentationData.strings.Conversation_MessageCopied), elevatedLayout: false, action: { _ in return false }))
    }, delete: { index in
        let strings = tghubSyncStrings(context)
        tghubAskErasing(context: context, text: nil, answer: strings.deleteVersion, present: { c in
            presentImpl?(c)
        }, action: { erasing in
            let _ = context.account.tghubMessageHistory.removeVersion(of: message, index: index, erasing: erasing).startStandalone(completed: {
                Queue.mainQueue().async {
                    refreshCount += 1
                    refresh.set(refreshCount)
                }
            })
        })
    })
    let signal = combineLatest(queue: .mainQueue(),
        context.sharedContext.presentationData,
        refresh.get() |> mapToSignal { _ in
            return context.account.tghubMessageHistory.versionMessages(of: message)
        }
    )
    |> map { presentationData, versions -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
        var entries: [TGHubEditHistoryEntry] = []
        if versions.isEmpty {
            entries.append(.empty(strings.editHistoryEmpty))
        } else {
            var index: Int32 = 1
            for version in versions {
                let date = stringForMediumDate(timestamp: version.timestamp, strings: presentationData.strings, dateTimeFormat: presentationData.dateTimeFormat)
                entries.append(.header(index, strings.versionHeader(date)))
                entries.append(.bubble(index, tghubShownVersion(version, languageCode: presentationData.strings.baseLanguageCode), presentationData))
                // Of a protected copy that came with TGHub Sync too, as in its menu in the chat.
                if !version._asMessage().tghubWords.isEmpty && message._asMessage().tghubAllowsCopyingText {
                    entries.append(.copy(index, strings.copyVersion, version))
                }
                entries.append(.delete(index, strings.deleteVersion))
                index += 1
            }
            entries.append(.header(index, strings.currentVersion))
            entries.append(.bubble(index, EngineMessage(message._asMessage().tghubShownCopy(languageCode: presentationData.strings.baseLanguageCode)), presentationData))
        }
        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(strings.editHistory), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: entries, style: .blocks, animateChanges: false)
        return (controllerState, (listState, arguments))
    }
    let controller = ItemListController(context: context, state: signal)
    presentImpl = { [weak controller] c in
        controller?.present(c, in: .current)
    }
    return controller
}
