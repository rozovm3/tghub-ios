import Foundation
import UIKit
import Display
import AppBundle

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
