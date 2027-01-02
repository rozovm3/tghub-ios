import Foundation
import Display
import SwiftSignalKit
import ComponentFlow
import TelegramCore
import TelegramPresentationData
import TelegramStringFormatting
import AccountContext
import AlertComponent

/// TGHub: "Delete for everyone, keep for me". Media that is not on this device is downloaded first, with a window that shows how
/// far it is. Then what is saved is deleted for everyone. About media that could not be saved there is one question, over
/// whatever screen is open by then.
public func tghubDeleteKeepingCopies(context: AccountContext, messageIds: [EngineMessage.Id]) {
    TGHubKeepingDownloadWindow(context: context, messageIds: messageIds, ended: { reason in
        if case .noNetwork = reason {
            // Nothing is deleted yet, not even what is saved already: it would go as soon as the network is back.
            tghubAskAboutUnsaved(context: context, messageIds: messageIds, reason: .noNetwork, notes: [], canGoWithoutMedia: true)
            return
        }
        tghubDeleteSaved(context: context, messageIds: messageIds, withoutMedia: false, reason: reason)
    }).start()
}

/// `reason`: why some of the media could not be downloaded.
private func tghubDeleteSaved(context: AccountContext, messageIds: [EngineMessage.Id], withoutMedia: Bool, reason: TGHubUnsavedReason?) {
    let _ = (context.engine.messages.tghubDeleteMessagesKeepingCopies(messageIds: messageIds, withoutMedia: withoutMedia)
    |> deliverOnMainQueue).startStandalone(next: { result in
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
        var notes: [String] = []
        if result.leftCount > 0 {
            notes.append(strings.notKept(result.leftCount, lacksRoom: result.lacksRoom))
        }
        if result.unsavedMedia.isEmpty {
            if !notes.isEmpty {
                tghubShowKeepingNotice(context: context, text: notes.joined(separator: "\n"))
            }
            return
        }
        tghubAskAboutUnsaved(context: context, messageIds: result.unsavedMedia, reason: result.unsavedReason ?? reason ?? .unavailable, notes: notes, canGoWithoutMedia: result.canGoWithoutMedia)
    })
}

/// None of these messages has been deleted. `notes`: what became of others.
private func tghubAskAboutUnsaved(context: AccountContext, messageIds: [EngineMessage.Id], reason: TGHubUnsavedReason, notes: [String], canGoWithoutMedia: Bool) {
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
    var actions: [AlertScreen.Action] = [
        AlertScreen.Action(title: strings.retryKeeping, type: .default, action: {
            tghubDeleteKeepingCopies(context: context, messageIds: messageIds)
        })
    ]
    if canGoWithoutMedia {
        actions.append(AlertScreen.Action(title: strings.deleteWithoutMedia(reason), type: .destructive, action: {
            tghubDeleteSaved(context: context, messageIds: messageIds, withoutMedia: true, reason: nil)
        }))
    }
    actions.append(AlertScreen.Action(title: presentationData.strings.Common_Cancel))
    context.sharedContext.presentGlobalController(AlertScreen(
        context: context,
        configuration: AlertScreen.Configuration(actionAlignment: .vertical, dismissOnOutsideTap: false),
        title: strings.mediaNotSaved(reason),
        text: ([strings.mediaNotSavedInfo(messageIds.count, reason: reason)] + notes).joined(separator: "\n\n"),
        actions: actions
    ), nil)
}

private func tghubShowKeepingNotice(context: AccountContext, text: String) {
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    context.sharedContext.presentGlobalController(UndoOverlayController(presentationData: presentationData, content: .info(title: nil, text: text, timeout: nil, customUndoText: nil), elevatedLayout: true, animateInAsReplacement: false, action: { _ in return false }), nil)
}

/// The download, and its window once it takes longer than a moment. It holds itself until it is over. "Cancel" and leaving the app
/// stop it for good: nothing is deleted then, and nothing goes on by itself.
private final class TGHubKeepingDownloadWindow {
    private let context: AccountContext
    private let messageIds: [EngineMessage.Id]
    private let ended: (TGHubUnsavedReason?) -> Void
    private let disposable = DisposableSet()
    private let text = ValuePromise<String>(ignoreRepeated: true)
    private var screen: AlertScreen?
    private var isShowing = false
    private var isOver = false

    init(context: AccountContext, messageIds: [EngineMessage.Id], ended: @escaping (TGHubUnsavedReason?) -> Void) {
        self.context = context
        self.messageIds = messageIds
        self.ended = ended
    }

    func start() {
        self.disposable.add((self.context.engine.messages.tghubDownloadForKeeping(messageIds: self.messageIds)
        |> deliverOnMainQueue).start(next: { download in
            if self.isOver {
                return
            }
            switch download {
            case let .progress(received, total):
                self.update(received: received, total: total)
            case let .ended(reason):
                self.close()
                self.ended(reason)
            }
        }))
        self.disposable.add((self.context.sharedContext.applicationBindings.applicationInForeground
        |> filter { !$0 }
        |> take(1)
        |> deliverOnMainQueue).start(next: { _ in
            if self.isOver {
                return
            }
            self.close()
            let presentationData = self.context.sharedContext.currentPresentationData.with { $0 }
            tghubShowKeepingNotice(context: self.context, text: TGHubStrings(languageCode: presentationData.strings.baseLanguageCode).keepingInterrupted)
        }))
    }

    private func close() {
        self.isOver = true
        self.disposable.dispose()
        self.screen?.dismiss(completion: nil)
        self.screen = nil
    }

    private func update(received: Int64, total: Int64) {
        let presentationData = self.context.sharedContext.currentPresentationData.with { $0 }
        let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
        let formatting = DataSizeStringFormatting(presentationData: presentationData)
        var lines: [String] = []
        if total > 0 {
            lines.append(strings.keepingProgress(received: dataSizeString(received, formatting: formatting), total: dataSizeString(total, formatting: formatting)))
        }
        lines.append(strings.keepingDownloadInfo)
        self.text.set(lines.joined(separator: "\n\n"))
        if self.isShowing {
            return
        }
        self.isShowing = true
        Queue.mainQueue().after(0.4, {
            if !self.isOver {
                self.show(title: strings.keepingDownload, presentationData: presentationData)
            }
        })
    }

    private func show(title: String, presentationData: PresentationData) {
        let content = self.text.get()
        |> map { text -> [AnyComponentWithIdentity<AlertComponentEnvironment>] in
            return [
                AnyComponentWithIdentity(id: "title", component: AnyComponent(AlertTitleComponent(title: title))),
                AnyComponentWithIdentity(id: "text", component: AnyComponent(AlertTextComponent(content: .plain(text))))
            ]
        }
        let screen = AlertScreen(
            configuration: AlertScreen.Configuration(dismissOnOutsideTap: false),
            contentSignal: content,
            actionsSignal: .single([
                AlertScreen.Action(title: presentationData.strings.Common_Cancel, action: {
                    self.close()
                })
            ]),
            updatedPresentationData: (initial: presentationData, signal: self.context.sharedContext.presentationData)
        )
        self.screen = screen
        self.context.sharedContext.presentGlobalController(screen, nil)
    }
}
