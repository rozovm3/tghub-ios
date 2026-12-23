import Foundation
import UIKit
import Display
import AppBundle
import TelegramCore
import TelegramPresentationData
import TGHubInterface

// TGHub: the history of deleted and edited messages draws its marks as icons beside a message's time when
// "Icons instead of marks" is on: a bin for a kept copy of a deleted message, a pen for an edited one.
// stringForMessageTimestampStatus puts `tghubDeletedIconMarker` into the date text; this node takes it out again.

/// A private-use character, never in a time or an author's name as Telegram writes them.
public let tghubDeletedIconMarker = "\u{E0D1}"

private final class TGHubStatusIconCache {
    private var images: [String: UIImage] = [:]
    private let lock = NSLock()

    func image(deleted: Bool, edited: Bool, color: UIColor, height: CGFloat) -> UIImage? {
        let key = "\(deleted)\(edited)\(color.argb)\(height)"
        self.lock.lock()
        defer { self.lock.unlock() }
        if let image = self.images[key] {
            return image
        }
        var names: [String] = []
        if edited {
            names.append("Chat/Context Menu/Edit")
        }
        if deleted {
            names.append("Chat/Context Menu/Delete")
        }
        let icons = names.compactMap { name -> UIImage? in
            return generateTintedImage(image: UIImage(bundleImageName: name), color: color)
        }
        if icons.isEmpty {
            return nil
        }
        let spacing: CGFloat = 1.0
        let side = height
        let size = CGSize(width: side * CGFloat(icons.count) + spacing * CGFloat(icons.count - 1), height: side)
        let image = generateImage(size, rotatedContext: { size, context in
            context.clear(CGRect(origin: CGPoint(), size: size))
            UIGraphicsPushContext(context)
            for (i, icon) in icons.enumerated() {
                icon.draw(in: CGRect(origin: CGPoint(x: CGFloat(i) * (side + spacing), y: 0.0), size: CGSize(width: side, height: side)))
            }
            UIGraphicsPopContext()
        })
        if let image {
            self.images[key] = image
        }
        return image
    }
}

private let tghubStatusIconCache = TGHubStatusIconCache()

func tghubStatusIcon(deleted: Bool, edited: Bool, color: UIColor, height: CGFloat) -> UIImage? {
    if !deleted && !edited {
        return nil
    }
    return tghubStatusIconCache.image(deleted: deleted, edited: edited, color: color, height: height)
}

// MARK: - Forward count

/// Stands on both sides of the forward count at the start of the date text.
private let tghubForwardCountMarker: Character = "\u{E0D2}"

/// The count of a message's forwards, when the server sent one and the setting shows it.
public func tghubForwardCount(message: EngineMessage) -> Int? {
    guard TGHubInterface.current.showForwardCount, message.adAttribute == nil else {
        return nil
    }
    for attribute in message.attributes {
        if let attribute = attribute as? ForwardCountMessageAttribute, attribute.count > 0 {
            return attribute.count
        }
    }
    return nil
}

func tghubMarkedForwardCount(_ count: Int) -> String {
    return "\(tghubForwardCountMarker)\(count)\(tghubForwardCountMarker)"
}

/// The date text without the marked forward count, and that count.
public func tghubSplitForwardCount(_ dateText: String) -> (dateText: String, forwardCount: Int?) {
    guard dateText.first == tghubForwardCountMarker else {
        return (dateText, nil)
    }
    let rest = dateText.dropFirst()
    guard let end = rest.firstIndex(of: tghubForwardCountMarker) else {
        return (dateText, nil)
    }
    return (String(rest[rest.index(after: end)...]), Int(rest[..<end]))
}

/// The arrow and the forward count, left of the views in the header of a message without a bubble.
public func tghubForwardCountImage(message: EngineMessage, decimalSeparator: String, font: UIFont, color: UIColor) -> UIImage? {
    guard let count = tghubForwardCount(message: message) else {
        return nil
    }
    return tghubForwardCountImage(text: compactNumericCountString(count, decimalSeparator: decimalSeparator), font: font, color: color)
}

/// The arrow and the number, drawn as one picture to the left of the views.
func tghubForwardCountImage(text: String, font: UIFont, color: UIColor) -> UIImage? {
    let string = NSAttributedString(string: text, font: font, textColor: color)
    let bounds = string.boundingRect(with: CGSize(width: 200.0, height: 100.0), options: .usesLineFragmentOrigin, context: nil)
    let side = floor(font.pointSize)
    let spacing: CGFloat = 1.0
    let height = max(side, ceil(bounds.height))
    let size = CGSize(width: side + spacing + ceil(bounds.width), height: height)
    let icon = generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Forward"), color: color)
    return generateImage(size, rotatedContext: { size, context in
        context.clear(CGRect(origin: CGPoint(), size: size))
        UIGraphicsPushContext(context)
        icon?.draw(in: CGRect(origin: CGPoint(x: 0.0, y: floor((size.height - side) / 2.0)), size: CGSize(width: side, height: side)))
        string.draw(at: CGPoint(x: side + spacing, y: floor((size.height - bounds.height) / 2.0)))
        UIGraphicsPopContext()
    })
}
