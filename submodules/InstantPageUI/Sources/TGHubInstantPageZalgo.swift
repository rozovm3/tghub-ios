import Foundation
import UIKit
import TextFormat
import TGHubInterface

// TGHub: the "zalgo" filter for the text of a rich message. A letter whose marks are not all shown is a run of its own:
// a quote takes the whole letter, and copying reads the letter with all its marks from this attribute (an
// object of its own for each letter, or two equal ones side by side would become one run).

let TGHubInstantPageOriginalTextAttribute = NSAttributedString.Key("TGHubInstantPageOriginalText")

/// The text of a `.plain` leaf without the excess marks; nil when it is shown as it is.
func tghubZalgoFilteredLeaf(_ string: String, attributes: [NSAttributedString.Key: Any], quoteSource: InstantPageQuoteSourceCursor?) -> NSAttributedString? {
    guard let filtered = tghubZalgoFiltered(string) else {
        return nil
    }
    let original = string as NSString
    let shown = filtered.string as NSString
    let flatStart = quoteSource?.flatOffset ?? 0
    let result = NSMutableAttributedString()

    func append(_ range: NSRange, isLetter: Bool) {
        if range.length <= 0 {
            return
        }
        var attributes = attributes
        if let quoteSource {
            attributes[InstantPageQuoteLeafAttribute] = InstantPageQuoteLeaf(node: quoteSource.node, flatStart: flatStart + range.location, flatLength: range.length, isAtomic: isLetter)
        }
        if isLetter {
            attributes[TGHubInstantPageOriginalTextAttribute] = OriginalTextAttribute(id: range.location, string: original.substring(with: range))
        }
        result.append(NSAttributedString(string: shown.substring(with: filtered.range(range)), attributes: attributes))
    }

    var position = 0
    for removed in filtered.removed {
        if removed.lowerBound < position {
            continue
        }
        let letter = original.rangeOfComposedCharacterSequence(at: removed.lowerBound)
        let start = max(position, letter.location)
        let end = max(removed.upperBound, letter.location + letter.length)
        append(NSRange(location: position, length: start - position), isLetter: false)
        append(NSRange(location: start, length: end - start), isLetter: true)
        position = end
    }
    append(NSRange(location: position, length: original.length - position), isLetter: false)

    quoteSource?.flatOffset += original.length
    return result
}
