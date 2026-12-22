import Foundation
import UIKit
import Display
import AppBundle

/// TGHub: the ghost after the chat list's title while Ghost Mode is on. The header's model makes one and keeps it while
/// the mode is on, so it is compared by identity.
public final class TGHubTitleGhost: Equatable {
    public let accessibilityLabel: String
    public let action: () -> Void
    
    public init(accessibilityLabel: String, action: @escaping () -> Void) {
        self.accessibilityLabel = accessibilityLabel
        self.action = action
    }
    
    public static func ==(lhs: TGHubTitleGhost, rhs: TGHubTitleGhost) -> Bool {
        return lhs === rhs
    }
}

/// TGHub: the ghost itself, between the title and the emoji status. A tap opens the Ghost Mode settings.
public final class TGHubTitleGhostView: HighlightableButton {
    public static let ghostSize = CGSize(width: 18.0, height: 22.0)
    
    private let iconView: UIImageView
    private var ghost: TGHubTitleGhost?
    
    override public init(frame: CGRect) {
        self.iconView = UIImageView(image: UIImage(bundleImageName: "Chat List/TGHubGhost")?.withRenderingMode(.alwaysTemplate))
        self.iconView.isUserInteractionEnabled = false
        
        super.init(frame: frame)
        
        self.addSubview(self.iconView)
        self.isAccessibilityElement = true
        self.accessibilityTraits = .button
        self.addTarget(self, action: #selector(self.ghostPressed), for: .touchUpInside)
    }
    
    required public init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public func update(ghost: TGHubTitleGhost, color: UIColor) {
        self.ghost = ghost
        self.accessibilityLabel = ghost.accessibilityLabel
        self.iconView.tintColor = color
        // The image is larger than the ghost drawn in its middle.
        let iconSize = self.iconView.image?.size ?? CGSize()
        self.iconView.frame = CGRect(origin: CGPoint(x: (TGHubTitleGhostView.ghostSize.width - iconSize.width) * 0.5, y: (TGHubTitleGhostView.ghostSize.height - iconSize.height) * 0.5), size: iconSize)
    }
    
    /// Whether a tap at `point`, in the ghost's own coordinates, is the ghost's. The area is taller than the ghost and
    /// ends `trailing` after it, where the emoji status starts.
    public func takesTap(at point: CGPoint, trailing: CGFloat) -> Bool {
        if self.isHidden || self.alpha < 0.01 {
            return false
        }
        return point.x >= -3.0 && point.x < TGHubTitleGhostView.ghostSize.width + trailing && point.y >= -11.0 && point.y < TGHubTitleGhostView.ghostSize.height + 11.0
    }
    
    @objc private func ghostPressed() {
        self.ghost?.action()
    }
}
