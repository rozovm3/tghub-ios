import Foundation
import TelegramCore
import PresentationStrings
import TGHubInterface

// TGHub: "Exact numbers" separates groups of digits as the app's language does, not as the phone's region does.

/// The separator for the counts inside the app's strings. Also tells the number functions the app's language.
func tghubStringsGroupingSeparator(localizationSettings: LocalizationSettings, dateTimeFormat: PresentationDateTimeFormat) -> String {
    // A community translation ("ru-something") names its base language in the secondary component.
    let languageCode = localizationSettings.secondaryComponent?.languageCode ?? localizationSettings.primaryComponent.languageCode
    tghubSetNumberLanguage(languageCode)
    return TGHubInterface.current.exactNumbers ? tghubGroupingSeparator() : dateTimeFormat.groupingSeparator
}

/// The app's own English strings, made anew once the settings have changed: what is open redraws when it gets another
/// strings object.
func tghubDefaultPresentationStrings(dateTimeFormat: PresentationDateTimeFormat) -> PresentationStrings {
    tghubSetNumberLanguage(defaultPresentationStrings.baseLanguageCode)
    let exactNumbers = TGHubInterface.current.exactNumbers
    if !exactNumbers && TGHubInterface.revision == 0 {
        return defaultPresentationStrings
    }
    return PresentationStrings(primaryComponent: defaultPresentationStrings.primaryComponent, secondaryComponent: nil, groupingSeparator: exactNumbers ? tghubGroupingSeparator() : "")
}
