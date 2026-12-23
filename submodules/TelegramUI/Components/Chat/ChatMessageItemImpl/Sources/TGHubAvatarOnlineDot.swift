import Foundation
import UIKit
import AsyncDisplayKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import AccountContext
import TGHubInterface

// TGHub: the online dot on the avatars of a group's messages. It shows what the app already knows about the author and
// asks the server for nothing.

/// Whether a message is in a group or a supergroup, not in a channel whose posts are signed by their authors.
func tghubIsGroupMessage(_ message: EngineRawMessage) -> Bool {
    if message.adAttribute != nil {
        return false
    }
    let peer = message.peers[message.id.peerId]
    if let channel = peer as? TelegramChannel {
        if case .group = channel.info {
            return true
        }
        return false
    }
    return peer is TelegramGroup
}

/// Whether an avatar beside a message can carry the dot: a person in a group, not oneself and not a bot.
func tghubAvatarCanShowOnlineDot(context: AccountContext, peer: EnginePeer?, isInGroup: Bool) -> Bool {
    guard TGHubInterface.current.showOnlineIndicator, isInGroup, case let .user(user) = peer else {
        return false
    }
    return user.id.namespace == Namespaces.Peer.CloudUser && user.id != context.account.peerId && user.botInfo == nil && !user.isDeleted
}

final class TGHubAvatarOnlineDotNode: ASImageNode {
    static let dotSize = CGSize(width: 13.0, height: 13.0)

    private let disposable = MetaDisposable()
    private var timer: SwiftSignalKit.Timer?
    private var colors: (dot: UIColor, border: UIColor)?

    override init() {
        super.init()

        self.displaysAsynchronously = false
        self.displayWithoutProcessing = true
        self.isUserInteractionEnabled = false
        self.isHidden = true
    }

    deinit {
        self.disposable.dispose()
        self.timer?.invalidate()
    }

    func start(context: AccountContext, peerId: EnginePeer.Id) {
        self.disposable.set((context.engine.data.subscribe(TelegramEngine.EngineData.Item.Peer.Presence(id: peerId))
        |> deliverOnMainQueue).startStrict(next: { [weak self] presence in
            self?.update(presence: presence)
        }))
    }

    func updateColors(theme: PresentationTheme) {
        let dot = theme.chatList.onlineDotColor
        let border = theme.chatList.backgroundColor
        if let colors = self.colors, colors.dot == dot, colors.border == border {
            return
        }
        self.colors = (dot, border)
        self.image = generateImage(TGHubAvatarOnlineDotNode.dotSize, rotatedContext: { size, context in
            let bounds = CGRect(origin: CGPoint(), size: size)
            context.clear(bounds)
            context.setFillColor(border.cgColor)
            context.fillEllipse(in: bounds)
            context.setFillColor(dot.cgColor)
            context.fillEllipse(in: bounds.insetBy(dx: 2.0, dy: 2.0))
        })
    }

    private func update(presence: EnginePeer.Presence?) {
        self.timer?.invalidate()
        self.timer = nil

        var remaining: Int32 = 0
        if let presence, case let .present(until) = presence.status {
            remaining = until - Int32(CFAbsoluteTimeGetCurrent() + NSTimeIntervalSince1970)
        }
        self.isHidden = remaining <= 0
        if remaining > 0 {
            // The server does not say when a status it gave runs out.
            let timer = SwiftSignalKit.Timer(timeout: Double(min(remaining, 24 * 60 * 60)) + 1.0, repeat: false, completion: { [weak self] in
                self?.update(presence: presence)
            }, queue: Queue.mainQueue())
            self.timer = timer
            timer.start()
        }
    }
}
