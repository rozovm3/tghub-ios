import Foundation

/// TGHub: "Save Last Seen" in a profile, what a tap on the status says: by what it is known that the person was there, and
/// what Telegram says of them.
public struct TGHubStatusNotice: Equatable {
    public let title: String?
    public let text: String
    /// Telegram's "when?" beside the status is here instead, as its status is.
    public let offersPremium: Bool

    public init(title: String?, text: String, offersPremium: Bool) {
        self.title = title
        self.text = text
        self.offersPremium = offersPremium
    }
}
