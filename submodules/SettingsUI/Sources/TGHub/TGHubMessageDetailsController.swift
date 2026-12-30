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
import UndoUI
import TGHubInterface

// TGHub: the "Details" window of a message: what the app already knows about it, one row each. Nothing is requested.
// A tap copies the row's value.

private final class TGHubMessageDetailsArguments {
    let copy: (String) -> Void

    init(copy: @escaping (String) -> Void) {
        self.copy = copy
    }
}

private struct TGHubMessageDetailsEntry: ItemListNodeEntry {
    let index: Int32
    let title: String
    let value: String
    /// What a tap copies: a count without the separators between its digits.
    let copiedValue: String

    var section: ItemListSectionId {
        return 0
    }

    var stableId: Int32 {
        return self.index
    }

    static func ==(lhs: TGHubMessageDetailsEntry, rhs: TGHubMessageDetailsEntry) -> Bool {
        return lhs.index == rhs.index && lhs.title == rhs.title && lhs.value == rhs.value && lhs.copiedValue == rhs.copiedValue
    }

    static func <(lhs: TGHubMessageDetailsEntry, rhs: TGHubMessageDetailsEntry) -> Bool {
        return lhs.index < rhs.index
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! TGHubMessageDetailsArguments
        let copiedValue = self.copiedValue
        return ItemListTextWithLabelItem(presentationData: presentationData, label: self.title, text: self.value, style: .blocks, enabledEntityTypes: [], multiline: true, sectionId: self.section, action: {
            arguments.copy(copiedValue)
        })
    }
}

/// The date and the time, with seconds whatever "Time with seconds" says.
private func detailsDateText(_ timestamp: Int32, presentationData: PresentationData) -> String {
    var time: time_t = Int(timestamp)
    var timeinfo = tm()
    localtime_r(&time, &timeinfo)
    let dateText = stringForMediumDate(timestamp: timestamp, strings: presentationData.strings, dateTimeFormat: presentationData.dateTimeFormat, withTime: false)
    let timeText = stringForShortTimestamp(hours: timeinfo.tm_hour, minutes: timeinfo.tm_min, seconds: timeinfo.tm_sec, dateTimeFormat: presentationData.dateTimeFormat)
    return presentationData.strings.Time_MediumDate(dateText, timeText).string
}

private func messageDetailsEntries(message: EngineMessage, deletionNoticed: Int32?, accountPeerId: EnginePeer.Id, presentationData: PresentationData) -> [TGHubMessageDetailsEntry] {
    let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
    let rawMessage = message._asMessage()
    let botApi = TGHubInterface.current.peerIdFormat == .botApi

    var entries: [TGHubMessageDetailsEntry] = []
    func add(_ title: String, _ value: String?, copied: String? = nil) {
        if let value, !value.isEmpty {
            entries.append(TGHubMessageDetailsEntry(index: Int32(entries.count), title: title, value: value, copiedValue: copied ?? value))
        }
    }
    func addDate(_ title: String, _ timestamp: Int32?) {
        if let timestamp, timestamp > 0 {
            add(title, detailsDateText(timestamp, presentationData: presentationData))
        }
    }
    func addCount(_ title: String, _ count: Int) {
        if count > 0 {
            add(title, tghubExactNumber(Int64(count)), copied: "\(count)")
        }
    }

    add(strings.detailsMessageId, "\(rawMessage.id.id)")
    addDate(strings.detailsSent, rawMessage.timestamp)

    var editDate: Int32?
    var views = 0
    var forwards = 0
    for attribute in rawMessage.attributes {
        if let attribute = attribute as? EditedMessageAttribute {
            if !attribute.isHidden {
                editDate = attribute.date
            }
        } else if let attribute = attribute as? ViewCountMessageAttribute {
            views = attribute.count
        } else if let attribute = attribute as? ForwardCountMessageAttribute {
            forwards = attribute.count
        }
    }
    addDate(strings.detailsEdited, editDate)
    addDate(strings.detailsDeletionNoticed, deletionNoticed)
    addDate(strings.detailsForwarded, rawMessage.forwardInfo?.date)

    let chatPeerId: EnginePeer.Id?
    if let peer = rawMessage.peers[rawMessage.id.peerId] {
        chatPeerId = tghubShownPeerId(EnginePeer(peer))
    } else if rawMessage.id.peerId.namespace == Namespaces.Peer.SecretChat {
        chatPeerId = nil
    } else {
        chatPeerId = rawMessage.id.peerId
    }
    let chatNamespace = rawMessage.id.peerId.namespace
    let isOutgoing = !rawMessage.flags.contains(.Incoming)
    let senderId: EnginePeer.Id?
    if isOutgoing && (chatNamespace == Namespaces.Peer.CloudUser || chatNamespace == Namespaces.Peer.SecretChat) {
        // The server may leave the sender out, and then the message is stored with the chat's peer as its author.
        senderId = accountPeerId
    } else if let author = rawMessage.author {
        senderId = tghubShownPeerId(EnginePeer(author))
    } else if isOutgoing {
        senderId = accountPeerId
    } else {
        senderId = chatPeerId
    }
    add(strings.detailsSenderId, senderId.flatMap { tghubPeerIdText($0, botApi: botApi) })
    add(strings.detailsChatId, chatPeerId.flatMap { tghubPeerIdText($0, botApi: botApi) })

    addCount(strings.detailsViews, views)
    addCount(strings.detailsForwards, forwards)

    var fileName: String?
    var fileSize: Int64?
    var datacenterId: Int?
    for media in rawMessage.effectiveMedia {
        if let file = media as? TelegramMediaFile {
            fileName = file.fileName
            fileSize = file.size
            datacenterId = tghubDatacenterId(EngineMediaResource(file.resource))
            break
        } else if let image = media as? TelegramMediaImage, let representation = largestImageRepresentation(image.representations) {
            fileSize = representation.resource.size
            datacenterId = tghubDatacenterId(EngineMediaResource(representation.resource))
            break
        }
    }
    add(strings.detailsFile, fileName)
    if let fileSize, fileSize > 0 {
        add(strings.detailsSize, dataSizeString(fileSize, formatting: DataSizeStringFormatting(presentationData: presentationData)))
    }
    add(strings.detailsFileDc, datacenterId.flatMap { "DC \($0)" })

    return entries
}

public func tghubMessageDetailsController(context: AccountContext, message: EngineMessage) -> ViewController {
    var presentImpl: ((ViewController) -> Void)?
    let arguments = TGHubMessageDetailsArguments(copy: { value in
        UIPasteboard.general.string = value
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        presentImpl?(UndoOverlayController(presentationData: presentationData, content: .copy(text: presentationData.strings.Conversation_TextCopied), elevatedLayout: false, action: { _ in return false }))
    })
    let accountPeerId = context.account.peerId
    let signal = combineLatest(context.sharedContext.presentationData, context.account.tghubDeletionNoticed(messageId: message.id))
    |> deliverOnMainQueue
    |> map { presentationData, deletionNoticed -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
        let entries = messageDetailsEntries(message: message, deletionNoticed: deletionNoticed, accountPeerId: accountPeerId, presentationData: presentationData)
        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(strings.menuDetails), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: entries, style: .blocks, animateChanges: false)
        return (controllerState, (listState, arguments))
    }
    let controller = ItemListController(context: context, state: signal)
    presentImpl = { [weak controller] c in
        controller?.present(c, in: .current)
    }
    return controller
}
