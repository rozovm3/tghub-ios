import Foundation
import UIKit
import Display
import AsyncDisplayKit
import SwiftSignalKit
import TelegramPresentationData
import ItemListUI
import PresentationDataUtils

// TGHub: the two list rows of the "Storage usage" screen (TGHubMessageHistoryStorageController): a ring diagram of what
// TGHub kept by kind with the total in its middle, and a segmented control for the chat tabs. Both are drawn here
// because the upstream storage screen's pie is internal to its module and ItemListUI has no segmented row.

struct TGHubPieSegment: Equatable {
    let value: Int64
    let color: UIColor
}

private final class TGHubPieView: UIView {
    var segments: [TGHubPieSegment] = []
    var title: String = ""
    var subtitle: String = ""
    var emptyColor: UIColor = .gray
    var titleColor: UIColor = .black
    var subtitleColor: UIColor = .gray

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.isOpaque = false
        self.backgroundColor = .clear
        self.isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) {
        preconditionFailure()
    }

    override func draw(_ rect: CGRect) {
        let lineWidth: CGFloat = 22.0
        let diameter = min(self.bounds.width, self.bounds.height)
        let radius = diameter / 2.0 - lineWidth / 2.0 - 2.0
        if radius <= 0.0 {
            return
        }
        let center = CGPoint(x: self.bounds.midX, y: self.bounds.midY)
        let total = self.segments.reduce(Int64(0)) { $0 + max($1.value, 0) }

        if total <= 0 {
            let path = UIBezierPath(arcCenter: center, radius: radius, startAngle: 0.0, endAngle: CGFloat.pi * 2.0, clockwise: true)
            path.lineWidth = lineWidth
            self.emptyColor.setStroke()
            path.stroke()
        } else {
            var start = -CGFloat.pi / 2.0
            for segment in self.segments where segment.value > 0 {
                let sweep = CGFloat(Double(segment.value) / Double(total)) * CGFloat.pi * 2.0
                let path = UIBezierPath(arcCenter: center, radius: radius, startAngle: start, endAngle: start + sweep, clockwise: true)
                path.lineWidth = lineWidth
                path.lineCapStyle = .butt
                segment.color.setStroke()
                path.stroke()
                start += sweep
            }
        }

        let titleAttributes: [NSAttributedString.Key: Any] = [.font: Font.semibold(24.0), .foregroundColor: self.titleColor]
        let subtitleAttributes: [NSAttributedString.Key: Any] = [.font: Font.regular(13.0), .foregroundColor: self.subtitleColor]
        let titleString = NSAttributedString(string: self.title, attributes: titleAttributes)
        let subtitleString = NSAttributedString(string: self.subtitle, attributes: subtitleAttributes)
        let titleSize = titleString.size()
        let subtitleSize = subtitleString.size()
        let totalHeight = titleSize.height + 2.0 + subtitleSize.height
        let top = center.y - totalHeight / 2.0
        titleString.draw(at: CGPoint(x: center.x - titleSize.width / 2.0, y: top))
        subtitleString.draw(at: CGPoint(x: center.x - subtitleSize.width / 2.0, y: top + titleSize.height + 2.0))
    }
}

/// The shared block background of a row in a blocks-style list.
class TGHubStorageBlockNode: ListViewItemNode {
    private let backgroundNode: ASDisplayNode
    private let topStripeNode: ASDisplayNode
    private let bottomStripeNode: ASDisplayNode
    private let maskNode: ASImageNode

    init() {
        self.backgroundNode = ASDisplayNode()
        self.backgroundNode.isLayerBacked = true

        self.topStripeNode = ASDisplayNode()
        self.topStripeNode.isLayerBacked = true

        self.bottomStripeNode = ASDisplayNode()
        self.bottomStripeNode.isLayerBacked = true

        self.maskNode = ASImageNode()
        self.maskNode.isUserInteractionEnabled = false

        super.init(layerBacked: false)
    }

    func applyBlock(theme: PresentationTheme, systemStyle: ItemListSystemStyle, params: ListViewItemLayoutParams, neighbors: ItemListNeighbors, insets: UIEdgeInsets, contentSize: CGSize) {
        let separatorHeight = UIScreenPixel

        self.backgroundNode.backgroundColor = theme.list.itemBlocksBackgroundColor
        self.topStripeNode.backgroundColor = theme.list.itemBlocksSeparatorColor
        self.bottomStripeNode.backgroundColor = theme.list.itemBlocksSeparatorColor

        if self.backgroundNode.supernode == nil {
            self.insertSubnode(self.backgroundNode, at: 0)
        }
        if self.topStripeNode.supernode == nil {
            self.insertSubnode(self.topStripeNode, at: 1)
        }
        if self.bottomStripeNode.supernode == nil {
            self.insertSubnode(self.bottomStripeNode, at: 2)
        }
        if self.maskNode.supernode == nil {
            self.insertSubnode(self.maskNode, at: 3)
        }

        let hasCorners = itemListHasRoundedBlockLayout(params)
        var hasTopCorners = false
        var hasBottomCorners = false
        switch neighbors.top {
        case .sameSection(false):
            self.topStripeNode.isHidden = true
        default:
            hasTopCorners = true
            self.topStripeNode.isHidden = hasCorners
        }
        let bottomStripeInset: CGFloat
        switch neighbors.bottom {
        case .sameSection(false):
            bottomStripeInset = 16.0 + params.leftInset
            self.bottomStripeNode.isHidden = false
        default:
            bottomStripeInset = 0.0
            hasBottomCorners = true
            self.bottomStripeNode.isHidden = hasCorners
        }

        self.maskNode.image = hasCorners ? PresentationResourcesItemList.cornersImage(theme, top: hasTopCorners, bottom: hasBottomCorners, glass: systemStyle == .glass) : nil

        self.backgroundNode.frame = CGRect(origin: CGPoint(x: 0.0, y: -min(insets.top, separatorHeight)), size: CGSize(width: params.width, height: contentSize.height + min(insets.top, separatorHeight) + min(insets.bottom, separatorHeight)))
        self.maskNode.frame = self.backgroundNode.frame.inset(by: UIEdgeInsets(top: 0.0, left: params.leftInset, bottom: 0.0, right: params.rightInset))
        self.topStripeNode.frame = CGRect(origin: CGPoint(x: 0.0, y: -min(insets.top, separatorHeight)), size: CGSize(width: params.width, height: separatorHeight))
        self.bottomStripeNode.frame = CGRect(origin: CGPoint(x: bottomStripeInset, y: contentSize.height - separatorHeight), size: CGSize(width: params.width - bottomStripeInset, height: separatorHeight))
    }

    override func animateInsertion(_ currentTimestamp: Double, duration: Double, options: ListViewItemAnimationOptions) {
        self.layer.animateAlpha(from: 0.0, to: 1.0, duration: 0.4)
    }

    override func animateRemoved(_ currentTimestamp: Double, duration: Double) {
        self.layer.animateAlpha(from: 1.0, to: 0.0, duration: 0.15, removeOnCompletion: false)
    }
}

// MARK: - Diagram

final class TGHubStoragePieItem: ListViewItem, ItemListItem {
    let systemStyle: ItemListSystemStyle
    let theme: PresentationTheme
    let sectionId: ItemListSectionId
    let segments: [TGHubPieSegment]
    let title: String
    let subtitle: String

    init(systemStyle: ItemListSystemStyle = .legacy, theme: PresentationTheme, sectionId: ItemListSectionId, segments: [TGHubPieSegment], title: String, subtitle: String) {
        self.systemStyle = systemStyle
        self.theme = theme
        self.sectionId = sectionId
        self.segments = segments
        self.title = title
        self.subtitle = subtitle
    }

    func nodeConfiguredForParams(async: @escaping (@escaping () -> Void) -> Void, params: ListViewItemLayoutParams, synchronousLoads: Bool, neighbors: ListViewItemNeighbors, completion: @escaping (ListViewItemNode, @escaping () -> (Signal<Void, NoError>?, (ListViewItemApply) -> Void)) -> Void) {
        Queue.mainQueue().async {
            let node = TGHubStoragePieItemNode()
            let (layout, apply) = node.asyncLayout()(self, params, itemListNeighbors(item: self, topFacet: neighbors.previous?.base(ItemListNeighborFacet.self), bottomFacet: neighbors.next?.base(ItemListNeighborFacet.self)))

            node.contentSize = layout.contentSize
            node.insets = layout.insets

            completion(node, {
                return (nil, { _ in apply() })
            })
        }
    }

    func updateNode(async: @escaping (@escaping () -> Void) -> Void, node: @escaping () -> ListViewItemNode, params: ListViewItemLayoutParams, neighbors: ListViewItemNeighbors, animation: ListViewItemUpdateAnimation, completion: @escaping (ListViewItemNodeLayout, @escaping (ListViewItemApply) -> Void) -> Void) {
        Queue.mainQueue().async {
            if let nodeValue = node() as? TGHubStoragePieItemNode {
                let makeLayout = nodeValue.asyncLayout()

                let (layout, apply) = makeLayout(self, params, itemListNeighbors(item: self, topFacet: neighbors.previous?.base(ItemListNeighborFacet.self), bottomFacet: neighbors.next?.base(ItemListNeighborFacet.self)))
                completion(layout, { _ in
                    apply()
                })
            }
        }
    }
}

final class TGHubStoragePieItemNode: TGHubStorageBlockNode {
    private let pieNode: ASDisplayNode

    override init() {
        self.pieNode = ASDisplayNode(viewBlock: {
            return TGHubPieView()
        })
        super.init()
        self.addSubnode(self.pieNode)
    }

    func asyncLayout() -> (_ item: TGHubStoragePieItem, _ params: ListViewItemLayoutParams, _ neighbors: ItemListNeighbors) -> (ListViewItemNodeLayout, () -> Void) {
        return { [weak self] item, params, neighbors in
            let height: CGFloat = 212.0
            let contentSize = CGSize(width: params.width, height: height)
            let insets = itemListNeighborsGroupedInsets(neighbors, params)
            let layout = ListViewItemNodeLayout(contentSize: contentSize, insets: insets)

            return (layout, {
                guard let strongSelf = self else {
                    return
                }
                strongSelf.applyBlock(theme: item.theme, systemStyle: item.systemStyle, params: params, neighbors: neighbors, insets: insets, contentSize: contentSize)

                if let pieView = strongSelf.pieNode.view as? TGHubPieView {
                    pieView.segments = item.segments
                    pieView.title = item.title
                    pieView.subtitle = item.subtitle
                    pieView.emptyColor = item.theme.list.itemSecondaryTextColor.withAlphaComponent(0.2)
                    pieView.titleColor = item.theme.list.itemPrimaryTextColor
                    pieView.subtitleColor = item.theme.list.itemSecondaryTextColor
                    pieView.setNeedsDisplay()
                }
                let diameter: CGFloat = 180.0
                strongSelf.pieNode.frame = CGRect(origin: CGPoint(x: params.leftInset + floorToScreenPixels((params.width - params.leftInset - params.rightInset - diameter) / 2.0), y: floorToScreenPixels((height - diameter) / 2.0)), size: CGSize(width: diameter, height: diameter))
            })
        }
    }
}

// MARK: - Tabs

final class TGHubStorageSegmentedItem: ListViewItem, ItemListItem {
    let systemStyle: ItemListSystemStyle
    let theme: PresentationTheme
    let sectionId: ItemListSectionId
    let titles: [String]
    let selectedIndex: Int
    let updated: (Int) -> Void

    init(systemStyle: ItemListSystemStyle = .legacy, theme: PresentationTheme, sectionId: ItemListSectionId, titles: [String], selectedIndex: Int, updated: @escaping (Int) -> Void) {
        self.systemStyle = systemStyle
        self.theme = theme
        self.sectionId = sectionId
        self.titles = titles
        self.selectedIndex = selectedIndex
        self.updated = updated
    }

    func nodeConfiguredForParams(async: @escaping (@escaping () -> Void) -> Void, params: ListViewItemLayoutParams, synchronousLoads: Bool, neighbors: ListViewItemNeighbors, completion: @escaping (ListViewItemNode, @escaping () -> (Signal<Void, NoError>?, (ListViewItemApply) -> Void)) -> Void) {
        Queue.mainQueue().async {
            let node = TGHubStorageSegmentedItemNode()
            let (layout, apply) = node.asyncLayout()(self, params, itemListNeighbors(item: self, topFacet: neighbors.previous?.base(ItemListNeighborFacet.self), bottomFacet: neighbors.next?.base(ItemListNeighborFacet.self)))

            node.contentSize = layout.contentSize
            node.insets = layout.insets

            completion(node, {
                return (nil, { _ in apply() })
            })
        }
    }

    func updateNode(async: @escaping (@escaping () -> Void) -> Void, node: @escaping () -> ListViewItemNode, params: ListViewItemLayoutParams, neighbors: ListViewItemNeighbors, animation: ListViewItemUpdateAnimation, completion: @escaping (ListViewItemNodeLayout, @escaping (ListViewItemApply) -> Void) -> Void) {
        Queue.mainQueue().async {
            if let nodeValue = node() as? TGHubStorageSegmentedItemNode {
                let makeLayout = nodeValue.asyncLayout()

                let (layout, apply) = makeLayout(self, params, itemListNeighbors(item: self, topFacet: neighbors.previous?.base(ItemListNeighborFacet.self), bottomFacet: neighbors.next?.base(ItemListNeighborFacet.self)))
                completion(layout, { _ in
                    apply()
                })
            }
        }
    }
}

final class TGHubStorageSegmentedItemNode: TGHubStorageBlockNode {
    private let controlNode: ASDisplayNode
    private var item: TGHubStorageSegmentedItem?
    private var hasAction = false

    override init() {
        self.controlNode = ASDisplayNode(viewBlock: {
            return UISegmentedControl()
        })
        super.init()
        self.addSubnode(self.controlNode)
    }

    func asyncLayout() -> (_ item: TGHubStorageSegmentedItem, _ params: ListViewItemLayoutParams, _ neighbors: ItemListNeighbors) -> (ListViewItemNodeLayout, () -> Void) {
        return { [weak self] item, params, neighbors in
            let height: CGFloat = 52.0
            let contentSize = CGSize(width: params.width, height: height)
            let insets = itemListNeighborsGroupedInsets(neighbors, params)
            let layout = ListViewItemNodeLayout(contentSize: contentSize, insets: insets)

            return (layout, {
                guard let strongSelf = self else {
                    return
                }
                let previousTitles = strongSelf.item?.titles
                strongSelf.item = item
                strongSelf.applyBlock(theme: item.theme, systemStyle: item.systemStyle, params: params, neighbors: neighbors, insets: insets, contentSize: contentSize)

                if let control = strongSelf.controlNode.view as? UISegmentedControl {
                    if previousTitles != item.titles {
                        control.removeAllSegments()
                        for (index, title) in item.titles.enumerated() {
                            control.insertSegment(withTitle: title, at: index, animated: false)
                        }
                    }
                    if !strongSelf.hasAction {
                        strongSelf.hasAction = true
                        control.addAction(UIAction(handler: { [weak control, weak strongSelf] _ in
                            guard let control = control, let strongSelf = strongSelf else {
                                return
                            }
                            strongSelf.item?.updated(control.selectedSegmentIndex)
                        }), for: .valueChanged)
                    }
                    if control.selectedSegmentIndex != item.selectedIndex {
                        control.selectedSegmentIndex = item.selectedIndex
                    }
                }
                let inset: CGFloat = 16.0
                strongSelf.controlNode.frame = CGRect(x: params.leftInset + inset, y: 10.0, width: params.width - params.leftInset - params.rightInset - inset * 2.0, height: 32.0)
            })
        }
    }
}
