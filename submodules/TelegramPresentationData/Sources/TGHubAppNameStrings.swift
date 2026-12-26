import Foundation
import PresentationStrings

// TGHub: the program calls itself TGHub, not Telegram. Which texts speak of the program and not of the service is
// written in build-system/GenerateStrings/TGHubAppNameKeys.txt. Only what is shown changes, for the downloaded language
// and the built-in one alike: the saved language pack stays as the server has sent it.

/// The texts of a language as they are to be shown.
func tghubNamed(_ dict: [String: String]) -> [String: String] {
    var result = dict
    for key in TGHubAppName.keys {
        if let text = result[key] {
            result[key] = TGHubAppName.text(text, key: key)
        }
    }
    return result
}

/// The texts for the old parts of the interface, which look for a text that a language lacks in the English file themselves.
public func tghubLegacyDict(strings: PresentationStrings) -> [String: String] {
    var result = strings.primaryComponent.dict
    let defaultDict = defaultPresentationStrings.primaryComponent.dict
    for key in TGHubAppName.keys where result[key] == nil {
        result[key] = defaultDict[key]
    }
    return result
}
