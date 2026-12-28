import Foundation

/// TGHub: what the calendar in a profile says: when the account was created and, under it, the country of the number.
public func tghubRegistrationToast(created: String, country: String?) -> UndoOverlayContent {
    if let country {
        // The title is shown as it is, the text is not: it is read as Markdown.
        return .info(title: created, text: country, timeout: nil, customUndoText: nil)
    }
    let text = created.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")").replacingOccurrences(of: "**", with: "*\u{2060}*")
    return .info(title: nil, text: text, timeout: nil, customUndoText: nil)
}
