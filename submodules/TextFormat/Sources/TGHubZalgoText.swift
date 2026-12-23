import Foundation
import TGHubInterface

// TGHub: the "zalgo" filter for a message's text. Copy, quote and the selection of a text node read the text under its
// characters from `originalTextAttributeKey`, as for a custom emoji's placeholder: a letter whose marks are not all shown
// keeps the letter with all of them there, so all three still give the message's own text.

/// The attributed text as it is shown, its attributes in their places. The same object when there is nothing to remove.
public func tghubZalgoFilteredMessageText(_ string: NSAttributedString) -> NSAttributedString {
    guard let filtered = tghubZalgoFiltered(string.string) else {
        return string
    }
    let original = string.string as NSString
    let result = NSMutableAttributedString(attributedString: tghubWithoutZalgo(string))
    var id = 1_000_000
    var lastUpperBound = 0
    for removed in filtered.removed {
        if removed.lowerBound < lastUpperBound {
            continue
        }
        let letter = original.rangeOfComposedCharacterSequence(at: removed.lowerBound)
        lastUpperBound = max(removed.upperBound, letter.location + letter.length)
        let shown = filtered.range(letter)
        if shown.length <= 0 || shown.location + shown.length > result.length {
            continue
        }
        result.addAttribute(originalTextAttributeKey, value: OriginalTextAttribute(id: id, string: original.substring(with: letter)), range: shown)
        id += 1
    }
    return result
}

/// The message's own text back from what `tghubZalgoFilteredMessageText` gave.
public func tghubOriginalMessageText(_ string: NSAttributedString) -> NSAttributedString {
    var replacements: [(range: NSRange, text: String)] = []
    string.enumerateAttribute(originalTextAttributeKey, in: NSRange(location: 0, length: string.length), options: [], using: { value, range, _ in
        if let value = value as? OriginalTextAttribute {
            replacements.append((range, value.string))
        }
    })
    if replacements.isEmpty {
        return string
    }
    let result = NSMutableAttributedString(attributedString: string)
    for (range, text) in replacements.reversed() {
        result.replaceCharacters(in: range, with: text)
    }
    return result
}
