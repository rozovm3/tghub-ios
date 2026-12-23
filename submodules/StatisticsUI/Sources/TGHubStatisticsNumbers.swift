import Foundation
import TelegramPresentationData

/// TGHub: "Exact numbers" leaves the statistics screens as official. Inside this module the name means this function,
/// so the calls stay as they are upstream.
func compactNumericCountString(_ count: Int, decimalSeparator: String = ".", showDecimalPart: Bool = true) -> String {
    return officialCompactNumericCountString(count, decimalSeparator: decimalSeparator, showDecimalPart: showDecimalPart)
}
