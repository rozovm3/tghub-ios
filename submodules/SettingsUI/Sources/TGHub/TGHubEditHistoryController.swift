import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import TelegramStringFormatting
import TextFormat
import ItemListUI
import PresentationDataUtils
import AccountContext

// TGHub: "Edit history" of a message: its previous versions, kept in the account's database when an edit was seen
// (TelegramCore/Sources/TGHub/TGHubMessageHistory.swift), oldest first, then the message as it is now.

private enum TGHubEditHistoryEntry: ItemListNodeEntry {
    case header(Int32, String)
    case text(Int32, String)
    case empty(String)

    var section: ItemListSectionId {
        switch self {
        case let .header(index, _), let .text(index, _):
            return index
        case .empty:
            return 0
        }
    }

    var stableId: Int32 {
        switch self {
        case let .header(index, _):
            return index * 2
        case let .text(index, _):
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
        case let .text(index, text):
            if case .text(index, text) = rhs {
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
        switch self {
        case let .header(_, text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: self.section)
        case let .text(_, text):
            return ItemListMultilineTextItem(presentationData: presentationData, text: text, enabledEntityTypes: [], sectionId: self.section, style: .blocks)
        case let .empty(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        }
    }
}

private func tghubVersionText(_ text: String, mediaCount: Int, strings: TGHubStrings) -> String {
    var result = text
    if mediaCount > 0 {
        result = result.isEmpty ? strings.mediaCount(mediaCount) : "\(strings.mediaCount(mediaCount))\n\(result)"
    }
    return result.isEmpty ? " " : result
}

public func tghubEditHistoryController(context: AccountContext, message: EngineMessage) -> ViewController {
    let signal = combineLatest(queue: .mainQueue(),
        context.sharedContext.presentationData,
        context.account.tghubMessageHistory.versions(of: message)
    )
    |> map { presentationData, versions -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
        var entries: [TGHubEditHistoryEntry] = []
        if versions.isEmpty {
            entries.append(.empty(strings.editHistoryEmpty))
        } else {
            var index: Int32 = 1
            for version in versions {
                let date = stringForMediumDate(timestamp: version.date, strings: presentationData.strings, dateTimeFormat: presentationData.dateTimeFormat)
                entries.append(.header(index, strings.versionHeader(date)))
                entries.append(.text(index, tghubVersionText(version.text, mediaCount: version.mediaCount, strings: strings)))
                index += 1
            }
            entries.append(.header(index, strings.currentVersion))
            entries.append(.text(index, tghubVersionText(message.text, mediaCount: message.engineMedia.filter({ media in
                if case .webpage = media {
                    return false
                }
                return true
            }).count, strings: strings)))
        }
        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(strings.editHistory), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: entries, style: .blocks, animateChanges: false)
        return (controllerState, (listState, ()))
    }
    return ItemListController(context: context, state: signal)
}
