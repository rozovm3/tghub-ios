import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import PresentationDataUtils
import AccountContext

/// TGHub Ghost Mode, "Suggest Ghost Mode for stories": the first story view of an opened story screen is held
/// while the user is asked whether to send views. Views asked for meanwhile wait; the answer either turns
/// "Don't read stories" on (they are then marked seen on the phone only) or lets them through. One question per
/// opened screen.
final class TGHubStoryViewPrompt {
    private enum State {
        case notAsked
        case asking([EngineStoryId])
        case answered
    }

    private var state: State = .notAsked

    /// The story's progress stands still while the question is shown.
    var isAsking: Bool {
        if case .asking = self.state {
            return true
        }
        return false
    }

    /// Whether the view of `id` waits for the answer. `markAsSeen` sends the held views when the user has
    /// answered; `updated` relayouts the screen (its progress pause).
    func holds(id: EngineStoryId, context: AccountContext, present: (ViewController) -> Void, markAsSeen: @escaping ([EngineStoryId]) -> Void, updated: @escaping () -> Void) -> Bool {
        guard let ghostMode = context.account.tghubGhostMode else {
            return false
        }
        let settings = ghostMode.current
        if !settings.suggestGhostModeForStories || settings.dontReadStories || id.peerId == context.account.peerId {
            return false
        }
        switch self.state {
        case .answered:
            return false
        case var .asking(ids):
            ids.append(id)
            self.state = .asking(ids)
            return true
        case .notAsked:
            self.state = .asking([id])
        }

        let presentationData = context.sharedContext.currentPresentationData.with { $0 }.withUpdated(theme: defaultDarkColorPresentationTheme)
        let strings = TGHubStrings(languageCode: presentationData.strings.baseLanguageCode)
        let finish: (Bool) -> Void = { [weak self] hide in
            guard let self, case let .asking(ids) = self.state else {
                return
            }
            self.state = .answered
            if hide {
                // The views go out only once the setting is in effect, so none reaches the server.
                let _ = (ghostMode.updateSettings({ settings in
                    var settings = settings
                    settings.dontReadStories = true
                    return settings
                })
                |> then(ghostMode.loaded |> filter { $0.dontReadStories } |> take(1) |> ignoreValues)
                |> deliverOnMainQueue).start(completed: {
                    markAsSeen(ids)
                    updated()
                })
            } else {
                markAsSeen(ids)
                updated()
            }
        }
        present(textAlertController(context: context, updatedPresentationData: (presentationData, .single(presentationData)), title: strings.ghostMode, text: strings.storyPromptText, actions: [
            TextAlertAction(type: .genericAction, title: strings.storyPromptView, action: {
                finish(false)
            }),
            TextAlertAction(type: .defaultAction, title: strings.storyPromptHide, action: {
                finish(true)
            })
        ], actionLayout: .vertical, dismissOnOutsideTap: false))
        updated()
        return true
    }
}
