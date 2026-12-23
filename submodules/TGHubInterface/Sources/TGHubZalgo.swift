import Foundation

// TGHub: the "zalgo" filter. Text with dozens of marks stacked on its letters runs over the neighbouring lines; no more
// than two marks in a row are shown. Display only: what is copied, edited, forwarded and searched is the text itself.

private let maxMarksInRow = 2

/// Combining Diacritical Marks with their Extended and Supplement blocks, those for symbols, and the half marks. The
/// marks of Arabic, Hebrew, Thai and the Indic scripts have blocks of their own and are not here.
private func isZalgoMark(_ unit: UInt16) -> Bool {
    if unit < 0x0300 {
        return false
    }
    switch unit {
    case 0x0300 ... 0x036F, 0x1AB0 ... 0x1AFF, 0x1DC0 ... 0x1DFF, 0x20D0 ... 0x20FF, 0xFE20 ... 0xFE2F:
        return true
    default:
        return false
    }
}

/// The text without the excess marks, and where they were, for moving entities.
public struct TGHubZalgoFilteredText {
    public let string: String
    /// Ranges of the original text, in UTF-16 units, that are not in `string`; in order.
    public let removed: [Range<Int>]

    /// Where an offset of the original text is in `string`. One inside a removed range lands where it was.
    public func offset(_ offset: Int) -> Int {
        var shift = 0
        for range in self.removed {
            if range.lowerBound >= offset {
                break
            }
            shift += min(range.upperBound, offset) - range.lowerBound
        }
        return offset - shift
    }

    public func range(_ range: Range<Int>) -> Range<Int> {
        let lowerBound = self.offset(range.lowerBound)
        return lowerBound ..< max(lowerBound, self.offset(range.upperBound))
    }

    public func range(_ range: NSRange) -> NSRange {
        let lowerBound = self.offset(range.location)
        return NSRange(location: lowerBound, length: max(0, self.offset(range.location + range.length) - lowerBound))
    }
}

/// Nil when there is nothing to remove, or the filter is off: the text is shown as it is.
public func tghubZalgoFiltered(_ string: String) -> TGHubZalgoFilteredText? {
    // Most text has no such marks at all: this pass only counts.
    var marksInRow = 0
    var hasExcess = false
    for unit in string.utf16 {
        if isZalgoMark(unit) {
            marksInRow += 1
            if marksInRow > maxMarksInRow {
                hasExcess = true
                break
            }
        } else {
            marksInRow = 0
        }
    }
    guard hasExcess, TGHubInterface.current.filterZalgo else {
        return nil
    }

    var units: [UInt16] = []
    units.reserveCapacity(string.utf16.count)
    var removed: [Range<Int>] = []
    marksInRow = 0
    for (index, unit) in string.utf16.enumerated() {
        if isZalgoMark(unit) {
            marksInRow += 1
        } else {
            marksInRow = 0
        }
        if marksInRow <= maxMarksInRow {
            units.append(unit)
        } else if let last = removed.last, last.upperBound == index {
            removed[removed.count - 1] = last.lowerBound ..< (index + 1)
        } else {
            removed.append(index ..< (index + 1))
        }
    }
    return TGHubZalgoFilteredText(string: String(decoding: units, as: UTF16.self), removed: removed)
}

/// A name, title or preview as it is shown.
public func tghubWithoutZalgo(_ string: String) -> String {
    return tghubZalgoFiltered(string)?.string ?? string
}

/// An attributed text as it is shown, its attributes in their places.
public func tghubWithoutZalgo(_ string: NSAttributedString) -> NSAttributedString {
    guard let filtered = tghubZalgoFiltered(string.string) else {
        return string
    }
    let result = NSMutableAttributedString(attributedString: string)
    for range in filtered.removed.reversed() {
        result.deleteCharacters(in: NSRange(location: range.lowerBound, length: range.count))
    }
    return result
}
