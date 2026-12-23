import Foundation
import UIKit
import TGHubInterface

// TGHub: "In-app vibration" (docs/spec/interface.md in the TGHub repository). `HapticFeedback` asks the setting itself;
// these are for the places that hold a generator of their own. Notifications and calls do not come here.

public extension UIImpactFeedbackGenerator {
    func tghubImpactOccurred() {
        if TGHubInterface.current.vibration {
            self.impactOccurred()
        }
    }

    func tghubImpactOccurred(intensity: CGFloat) {
        if TGHubInterface.current.vibration {
            self.impactOccurred(intensity: intensity)
        }
    }
}

public extension UISelectionFeedbackGenerator {
    func tghubSelectionChanged() {
        if TGHubInterface.current.vibration {
            self.selectionChanged()
        }
    }
}

public extension UINotificationFeedbackGenerator {
    func tghubNotificationOccurred(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        if TGHubInterface.current.vibration {
            self.notificationOccurred(type)
        }
    }
}
