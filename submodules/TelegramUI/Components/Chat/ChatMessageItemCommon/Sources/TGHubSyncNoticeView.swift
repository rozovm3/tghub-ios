import Foundation
import UIKit
import Display
import TelegramCore

/// TGHub Sync: the line under the download button of a photo, video or round video whose file is on the Sync server and
/// not here. The full text, or the short one where there is no room; neither in a very small picture.
public final class TGHubSyncNoticeView: UIView {
    private let label: UILabel

    override public init(frame: CGRect) {
        self.label = UILabel()

        super.init(frame: frame)

        self.isUserInteractionEnabled = false
        self.clipsToBounds = true
        self.layer.cornerRadius = 9.0
        self.label.font = Font.regular(11.0)
        self.label.textAlignment = .center
        self.label.numberOfLines = 0
        self.addSubview(self.label)
    }

    required public init?(coder: NSCoder) {
        preconditionFailure()
    }

    /// `rect` is the picture, `maxWidth` how wide the line may be in it.
    public func update(strings: TGHubStrings, backgroundColor: UIColor, foregroundColor: UIColor, statusFrame: CGRect, rect: CGRect, maxWidth: CGFloat) {
        self.backgroundColor = backgroundColor
        self.label.textColor = foregroundColor
        let insets = CGSize(width: 7.0, height: 3.0)
        // The time and the marks are in the lower corner.
        let maxHeight = rect.maxY - 26.0 - (statusFrame.maxY + 6.0)
        self.isHidden = true
        for text in [strings.syncFileOnServer, strings.syncFileOnServerShort] {
            self.label.text = text
            let textSize = self.label.sizeThatFits(CGSize(width: max(0.0, maxWidth - insets.width * 2.0), height: CGFloat.greatestFiniteMagnitude))
            let size = CGSize(width: ceil(textSize.width) + insets.width * 2.0, height: ceil(textSize.height) + insets.height * 2.0)
            if size.width <= maxWidth && size.height <= maxHeight {
                self.frame = CGRect(origin: CGPoint(x: floor(rect.midX - size.width / 2.0), y: statusFrame.maxY + 6.0), size: size)
                self.label.frame = CGRect(origin: CGPoint(x: insets.width, y: insets.height), size: CGSize(width: size.width - insets.width * 2.0, height: size.height - insets.height * 2.0))
                self.isHidden = false
                break
            }
        }
    }
}
