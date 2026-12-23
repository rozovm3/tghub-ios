import Foundation
import TelegramCore
import AccountContext
import TGHubInterface

// TGHub: "Hide phone number" (docs/spec/interface.md in the TGHub repository). The user's own number on this device's
// screens. Signing in, changing the number and sending one's own contact show it still, and other people's numbers are
// never touched.

/// Whether this is the account's own number, and it is hidden.
public func tghubHidesOwnPhone(context: AccountContext, peerId: EnginePeer.Id?) -> Bool {
    return peerId == context.account.peerId && TGHubInterface.current.hidePhoneNumber
}

/// In place of the number: the username, or "Number hidden".
public func tghubOwnPhoneSubstitute(username: String?, languageCode: String) -> String {
    if let username, !username.isEmpty {
        return "@\(username)"
    }
    return TGHubStrings(languageCode: languageCode).numberHidden
}

/// "Is this your number?": the country code and the last two digits are enough to recognize it. The number comes formatted.
public func tghubOwnPhoneForCheck(_ formattedNumber: String) -> String {
    guard TGHubInterface.current.hidePhoneNumber else {
        return formattedNumber
    }
    var characters = Array(formattedNumber)
    let codeEnd = characters.firstIndex(where: { $0.isWhitespace }) ?? min(2, characters.count)
    var shownDigits = 2
    for i in stride(from: characters.count - 1, through: codeEnd, by: -1) {
        guard characters[i].isNumber else {
            continue
        }
        if shownDigits > 0 {
            shownDigits -= 1
        } else {
            characters[i] = "•"
        }
    }
    return String(characters)
}
