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

// TGHub: "Edit history" of a message: its previous versions, kept in the account's database when an edit was seen
// (TelegramCore/Sources/TGHub/TGHubMessageHistory.swift), oldest first, then the message as it is now, each drawn as
// its message bubble with its media.

private final class TGHubEditHistoryArguments {
    let context: AccountContext

    init(context: AccountContext) {
        self.context = context
    }
}

private enum TGHubEditHistoryEntry: ItemListNodeEntry {
    case header(Int32, String)
    case bubble(Int32, EngineMessage, PresentationData)
    case empty(String)

    var section: ItemListSectionId {
        switch self {
        case let .header(index, _), let .bubble(index, _, _):
            return index
        case .empty:
            return 0
        }
    }

    var stableId: Int32 {
        switch self {
        case let .header(index, _):
            return index * 2
        case let .bubble(index, _, _):
            return index * 2 + 1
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
            if case let .bubble(rhsIndex, rhsMessage, rhsPresentationData) = rhs, index == rhsIndex, message.stableId == rhsMessage.stableId, message.text == rhsMessage.text, message.timestamp == rhsMessage.timestamp, presentationData.theme === rhsPresentationData.theme, presentationData.chatWallpaper == rhsPresentationData.chatWallpaper, presentationData.chatFontSize == rhsPresentationData.chatFontSize {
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
        case let .empty(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        }
    }
}

public func tghubEditHistoryController(context: AccountContext, message: EngineMessage) -> ViewController {
    let arguments = TGHubEditHistoryArguments(context: context)
    let signal = combineLatest(queue: .mainQueue(),
        context.sharedContext.presentationData,
        context.account.tghubMessageHistory.versionMessages(of: message)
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
                entries.append(.bubble(index, version, presentationData))
                index += 1
            }
            entries.append(.header(index, strings.currentVersion))
            entries.append(.bubble(index, message, presentationData))
        }
        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(strings.editHistory), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: entries, style: .blocks, animateChanges: false)
        return (controllerState, (listState, arguments))
    }
    return ItemListController(context: context, state: signal)
}
