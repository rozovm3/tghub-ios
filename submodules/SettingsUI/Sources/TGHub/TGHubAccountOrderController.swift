import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import ItemListUI
import ItemListPeerItem
import PresentationDataUtils
import AccountContext
import AccountUtils
import ContextUI
import TGHubInterface

// TGHub: Settings ▸ TGHub ▸ Behavior ▸ "Account Order": all accounts, the current one too, with handles to drag them by.
// Behaviour and tests: docs/spec/interface.md in the TGHub repository, "Порядок аккаунтов".

private struct TGHubAccountOrderEntry: ItemListNodeEntry {
    let index: Int32
    let context: AccountContext
    let peer: EnginePeer

    var section: ItemListSectionId {
        return 0
    }

    var stableId: Int64 {
        return self.context.account.id.int64
    }

    var userId: Int64 {
        return self.context.account.peerId.id._internalGetInt64Value()
    }

    static func ==(lhs: TGHubAccountOrderEntry, rhs: TGHubAccountOrderEntry) -> Bool {
        return lhs.index == rhs.index && lhs.context === rhs.context && lhs.peer == rhs.peer
    }

    static func <(lhs: TGHubAccountOrderEntry, rhs: TGHubAccountOrderEntry) -> Bool {
        return lhs.index < rhs.index
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        return ItemListPeerItem(
            presentationData: presentationData,
            systemStyle: .glass,
            dateTimeFormat: presentationData.dateTimeFormat,
            nameDisplayOrder: presentationData.nameDisplayOrder,
            context: self.context,
            peer: self.peer,
            nameStyle: .plain,
            presence: nil,
            text: .none,
            label: .none,
            // No account is deleted here: only the handle is shown.
            editing: ItemListPeerItemEditing(editable: false, editing: true, canBeReordered: true, revealed: nil),
            switchValue: nil,
            enabled: true,
            selectable: false,
            sectionId: self.section,
            action: nil,
            setPeerIdWithRevealedOptions: { _, _ in },
            removePeer: { _ in }
        )
    }
}

public func tghubAccountOrderController(context: AccountContext) -> ViewController {
    // The order while a row is dragged. It is saved, and every list of accounts follows, when the row is let go.
    let draggedOrder = Atomic<[Int64]?>(value: nil)
    let draggedOrderPromise = ValuePromise<[Int64]?>(nil, ignoreRepeated: true)

    let signal = combineLatest(queue: .mainQueue(),
        context.sharedContext.presentationData,
        activeAccountsAndPeers(context: context, includePrimary: true),
        draggedOrderPromise.get()
    )
    |> map { presentationData, accountsAndPeers, draggedOrder -> (ItemListControllerState, (ItemListNodeState, Any)) in
        var presentationData = presentationData
        presentationData = presentationData.withUpdated(theme: presentationData.theme.withModalBlocksBackground())
        let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)

        let accounts = tghubAccountsInOrder(accountsAndPeers.1, order: draggedOrder ?? [], id: { $0.0.account.peerId.id._internalGetInt64Value() })
        var entries: [TGHubAccountOrderEntry] = []
        for (accountContext, peer, _) in accounts {
            entries.append(TGHubAccountOrderEntry(index: Int32(entries.count), context: accountContext, peer: peer))
        }

        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(strings.accountOrder), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: entries, style: .blocks, animateChanges: true)
        return (controllerState, (listState, context))
    }

    let controller = ItemListController(context: context, state: signal)
    controller.setReorderEntry({ (fromIndex: Int, toIndex: Int, entries: [TGHubAccountOrderEntry]) -> Signal<Bool, NoError> in
        let order = entries.map { $0.userId }
        let updatedOrder = tghubAccountOrder(order, movingFrom: fromIndex, to: toIndex)
        guard updatedOrder != order else {
            return .single(false)
        }
        let _ = draggedOrder.swap(updatedOrder)
        draggedOrderPromise.set(updatedOrder)
        return .single(true)
    })
    controller.setReorderCompleted({ (_: [TGHubAccountOrderEntry]) -> Void in
        if let order = draggedOrder.with({ $0 }) {
            TGHubAccountOrder.set(order)
        }
    })
    return controller
}

/// The item of the menu of an account in the settings.
public func tghubAccountOrderContextMenuItem(strings: PresentationStrings, open: @escaping () -> Void) -> ContextMenuItem {
    return .action(ContextMenuActionItem(text: TGHubStrings(languageCode: strings.baseLanguageCode).changeAccountOrder, icon: { theme in
        return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/ReorderItems"), color: theme.contextMenu.primaryColor)
    }, action: { c, _ in
        c?.dismiss(completion: {
            open()
        })
    }))
}
