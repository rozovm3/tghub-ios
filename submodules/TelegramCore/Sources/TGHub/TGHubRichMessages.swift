import Foundation
import Postbox
import SwiftSignalKit

// TGHub: rich messages in the history of deleted and edited messages (TGHubMessageHistory.swift). Such a message has no
// text and no media of its own: both are in the page of its `RichTextMessageAttribute`. A kept copy or version has the
// page with copies of its files. A file that is not here is left out of the page: nothing points at Telegram's server.

extension RichTextMessageAttribute {
    /// The page as far as it is here: of a long one Telegram sends the beginning, and the rest when it is asked for.
    var tghubPage: InstantPage {
        return self.fullInstantPage ?? self.instantPage
    }

    /// The same with other media; those for which `f` gives none or a placeholder are left out.
    func tghubKept(_ f: (Media) -> Media?) -> RichTextMessageAttribute {
        let page = self.tghubPage
        var media: [MediaId: Media] = [:]
        for (id, item) in page.rawMedia {
            if let kept = f(item), !(kept is TelegramMediaExpiredContent) {
                media[id] = kept
            }
        }
        return RichTextMessageAttribute(instantPage: page.tghubWith(blocks: page.blocks, rawMedia: media), fullInstantPage: nil)
    }

    /// With the files of `other`, a copy of the same page, that this one has not.
    func tghubAdding(_ other: RichTextMessageAttribute?) -> RichTextMessageAttribute {
        guard let other else {
            return self
        }
        let page = self.tghubPage
        return RichTextMessageAttribute(instantPage: page.tghubWith(blocks: page.blocks, rawMedia: page.rawMedia.merging(other.tghubPage.rawMedia, uniquingKeysWith: { own, _ in own })), fullInstantPage: nil)
    }

    /// Without the media of these kinds; nil when it has none of them.
    func tghubRemoving(_ kinds: Set<TGHubSavedKind>) -> (attribute: RichTextMessageAttribute, removed: [Media])? {
        var removed: [Media] = []
        let attribute = self.tghubKept { media -> Media? in
            if let kind = tghubSavedKind(media), kinds.contains(kind) {
                removed.append(media)
                return nil
            }
            return media
        }
        return removed.isEmpty ? nil : (attribute, removed)
    }
}

/// Whether two messages say the same in their pages. The files have new references each time they come and do not count.
func tghubIsSamePage(_ lhs: RichTextMessageAttribute?, _ rhs: RichTextMessageAttribute?) -> Bool {
    guard let lhs, let rhs else {
        return lhs == nil && rhs == nil
    }
    return lhs === rhs || (lhs.instantPage.rtl == rhs.instantPage.rtl && lhs.instantPage.blocks == rhs.instantPage.blocks)
}

/// Whether this kept copy came from another device and so has no page: TGHub Sync passes on its words.
func tghubHasOnlyWords(_ copy: Message) -> Bool {
    return (copy.tghubDeleted?.isForeign ?? false) && copy.richText == nil
}

func tghubRichText(_ attributes: [MessageAttribute]) -> RichTextMessageAttribute? {
    for attribute in attributes {
        if let attribute = attribute as? RichTextMessageAttribute {
            return attribute
        }
    }
    return nil
}

private func tghubFilesOf(media: [Media], richText: RichTextMessageAttribute?) -> [Media] {
    let media = media + (richText.map { Array($0.tghubPage.rawMedia.values) } ?? [])
    return media + media.flatMap(tghubPaidMedia)
}

extension Message {
    /// Its media, those of its page if it is a rich message, and what is in paid media.
    var tghubFiles: [Media] {
        return tghubFilesOf(media: self.media, richText: self.richText)
    }

    /// Of a kept copy or version: its text, or the words of its page.
    public var tghubWords: String {
        return tghubWordsOf(text: self.text, richText: self.richText)
    }
}

extension StoreMessage {
    var tghubFiles: [Media] {
        return tghubFilesOf(media: self.media, richText: tghubRichText(self.attributes))
    }

    var tghubWords: String {
        return tghubWordsOf(text: self.text, richText: tghubRichText(self.attributes))
    }
}

extension TGHubMessageVersion {
    var files: [Media] {
        return tghubFilesOf(media: self.media, richText: self.richText)
    }

    var words: String {
        return tghubWordsOf(text: self.text, richText: self.richText)
    }
}

private func tghubWordsOf(text: String, richText: RichTextMessageAttribute?) -> String {
    guard text.isEmpty, let richText else {
        return text
    }
    return richText.tghubPage.tghubText
}

// MARK: - The page in words

public extension InstantPage {
    /// The page as plain text, for copying, and for TGHub Sync, whose records have no place for a page. Signs stand for
    /// media, as in `tghubSyncDescription`.
    var tghubText: String {
        var reader = TGHubPageReader(media: self.rawMedia)
        reader.read(self.blocks)
        return reader.lines.joined(separator: "\n")
    }
}

extension InstantPage {
    func tghubWith(blocks: [InstantPageBlock], rawMedia: [MediaId: Media]) -> InstantPage {
        return InstantPage(blocks: blocks, rawMedia: rawMedia, isComplete: self.isComplete, rtl: self.rtl, url: self.url, views: self.views)
    }

    /// Whether the page has a part that this version does not know.
    var tghubHasUnknownParts: Bool {
        var reader = TGHubPageReader(media: self.rawMedia)
        reader.read(self.blocks)
        return reader.hasUnknownParts
    }

    /// Whether the page names a photo or file it does not have.
    var tghubLacksMedia: Bool {
        var reader = TGHubPageReader(media: self.rawMedia)
        reader.read(self.blocks)
        return reader.mediaIds.contains(where: { self.rawMedia[$0] == nil })
    }
}

/// A text with its link, unless it shows the link itself.
private func tghubLinked(_ text: String, _ link: String) -> String {
    func bare(_ value: String) -> String {
        var value = value
        for prefix in ["https://", "http://", "mailto:", "tel:"] where value.hasPrefix(prefix) {
            value = String(value.dropFirst(prefix.count))
        }
        return value.hasSuffix("/") ? String(value.dropLast()) : value
    }
    if link.isEmpty || bare(text) == bare(link) {
        return text
    }
    return text.isEmpty ? link : "\(text) (\(link))"
}

/// Reads a page from top to bottom. No `default` in the switches: a new case has to say where its text is.
private struct TGHubPageReader {
    let media: [MediaId: Media]
    var lines: [String] = []
    /// The photos and files the page shows.
    var mediaIds = Set<MediaId>()
    var hasUnknownParts = false

    init(media: [MediaId: Media]) {
        self.media = media
    }

    private mutating func add(_ line: String) {
        if !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self.lines.append(line)
        }
    }

    private mutating func add(_ text: RichText) {
        let line = self.string(text)
        self.add(line)
    }

    private mutating func add(_ caption: InstantPageCaption) {
        self.add(caption.text)
        self.add(caption.credit)
    }

    private mutating func add(_ id: MediaId, sign: String, caption: InstantPageCaption) {
        self.mediaIds.insert(id)
        var line = sign
        if let file = self.media[id] as? TelegramMediaFile {
            for attribute in file.attributes {
                if case let .Audio(false, _, title, performer, _) = attribute {
                    let name = [performer ?? "", title ?? ""].filter { !$0.isEmpty }.joined(separator: " - ")
                    if !name.isEmpty {
                        line += " " + name
                    }
                }
            }
            if line == sign, !file.isVideo, let fileName = file.fileName, !fileName.isEmpty {
                line += " " + fileName
            }
        }
        self.add(line)
        self.add(caption)
    }

    private mutating func string(_ text: RichText) -> String {
        switch text {
        case .empty:
            return ""
        case let .plain(text):
            return text
        case let .bold(text), let .italic(text), let .underline(text), let .strikethrough(text), let .fixed(text), let .subscript(text), let .superscript(text), let .marked(text):
            return self.string(text)
        case let .url(text, url, _):
            return tghubLinked(self.string(text), url)
        case let .email(text, email):
            return tghubLinked(self.string(text), email)
        case let .phone(text, phone):
            return tghubLinked(self.string(text), phone)
        case let .concat(texts):
            var result = ""
            for text in texts {
                result += self.string(text)
            }
            return result
        case let .image(id, _):
            self.mediaIds.insert(id)
            return "\u{1F5BC}"
        case let .anchor(text, _):
            return self.string(text)
        case let .formula(latex):
            return latex
        case let .textCustomEmoji(_, alt):
            return alt
        case let .textAutoEmail(text), let .textAutoPhone(text), let .textAutoUrl(text), let .textBankCard(text), let .textTonAddress(text), let .textBotCommand(text), let .textCashtag(text), let .textHashtag(text), let .textMention(text), let .textSpoiler(text):
            return self.string(text)
        case let .textMentionName(text, _):
            return self.string(text)
        case let .textDate(text, _, _):
            return self.string(text)
        case let .textButton(button):
            return "[" + self.string(button.text) + "]"
        }
    }

    mutating func read(_ blocks: [InstantPageBlock]) {
        for block in blocks {
            switch block {
            case .unsupported:
                self.hasUnknownParts = true
            case .divider, .anchor:
                break
            case let .title(text), let .subtitle(text), let .header(text), let .subheader(text), let .paragraph(text), let .footer(text), let .kicker(text), let .thinking(text):
                self.add(text)
            case let .authorDate(author, _):
                self.add(author)
            case let .heading(text, _), let .preformatted(text, _):
                self.add(text)
            case let .formula(latex):
                self.add(latex)
            case let .list(items, ordered):
                for (index, item) in items.enumerated() {
                    let first = self.lines.count
                    var number: String?
                    var checked: Bool?
                    switch item {
                    case .unknown:
                        self.hasUnknownParts = true
                    case let .text(text, itemNumber, isChecked):
                        number = itemNumber
                        checked = isChecked
                        self.add(text)
                    case let .blocks(blocks, itemNumber, isChecked):
                        number = itemNumber
                        checked = isChecked
                        self.read(blocks)
                    }
                    if self.lines.count > first {
                        let sign: String
                        if let checked {
                            sign = checked ? "\u{2611} " : "\u{2610} "
                        } else {
                            sign = ordered ? "\(number ?? "\(index + 1)"). " : "\u{2022} "
                        }
                        self.lines[first] = sign + self.lines[first]
                    }
                }
            case let .blockQuote(blocks, caption, _):
                self.read(blocks)
                self.add(caption)
            case let .pullQuote(text, caption):
                self.add(text)
                self.add(caption)
            case let .image(id, caption, _, _, _):
                self.add(id, sign: "\u{1F5BC}", caption: caption)
            case let .video(id, caption, _, _, _):
                self.add(id, sign: "\u{1F3AC}", caption: caption)
            case let .audio(id, caption):
                self.add(id, sign: "\u{1F3B5}", caption: caption)
            case let .document(id, caption):
                self.add(id, sign: "\u{1F4CE}", caption: caption)
            case let .buttonRow(_, buttons):
                var labels: [String] = []
                for button in buttons {
                    labels.append("[" + self.string(button.text) + "]")
                }
                self.add(labels.joined(separator: " "))
            case let .cover(block):
                self.read([block])
            case let .webEmbed(url, _, _, caption, _, _, _):
                self.add(url ?? "")
                self.add(caption)
            case let .postEmbed(url, _, _, author, _, blocks, caption):
                self.add(author)
                self.read(blocks)
                self.add(url)
                self.add(caption)
            case let .collage(items, caption), let .slideshow(items, caption):
                self.read(items)
                self.add(caption)
            case let .channelBanner(channel):
                self.add(channel?.title ?? "")
            case let .table(title, rows, _, _, _):
                self.add(title)
                for row in rows {
                    var cells: [String] = []
                    for cell in row.cells {
                        cells.append(cell.text.map { self.string($0) } ?? "")
                    }
                    if cells.contains(where: { !$0.isEmpty }) {
                        self.add(cells.joined(separator: " | "))
                    }
                }
            case let .details(title, blocks, _):
                self.add(title)
                self.read(blocks)
            case let .relatedArticles(title, articles):
                self.add(title)
                for article in articles {
                    self.add(tghubLinked(article.title ?? "", article.url))
                }
            case let .map(latitude, longitude, _, _, caption):
                self.add("\u{1F4CD} \(latitude), \(longitude)")
                self.add(caption)
            }
        }
    }
}

// MARK: - Shown

/// The pages made for showing, so that one stored page is always shown by the same object: the bubble tells by it
/// whether anything has changed. `shown` is nil for a page that is shown as it is.
private let tghubShownPages = Atomic<[(stored: RichTextMessageAttribute, languageCode: String, shown: RichTextMessageAttribute?)]>(value: [])
private let tghubMaxShownPages = 200

/// The page of a kept copy or version with a line before it about what is not saved of it; nil when nothing is to be said.
func tghubShownPage(_ stored: RichTextMessageAttribute, languageCode: String) -> RichTextMessageAttribute? {
    if let known = tghubShownPages.with({ $0.last(where: { $0.stored === stored && $0.languageCode == languageCode }) }) {
        return known.shown
    }
    let strings = TGHubStrings(languageCode: languageCode)
    let page = stored.tghubPage
    var notes: [InstantPageBlock] = []
    if !page.isComplete {
        notes.append(.paragraph(.italic(.plain(strings.partialPage))))
    }
    if page.tghubLacksMedia {
        notes.append(.paragraph(.italic(.plain(strings.absentMedia(.notHere)))))
    }
    let shown = notes.isEmpty ? nil : RichTextMessageAttribute(instantPage: page.tghubWith(blocks: notes + page.blocks, rawMedia: page.rawMedia), fullInstantPage: nil)
    let _ = tghubShownPages.modify { pages in
        var pages = Array(pages.suffix(tghubMaxShownPages - 1))
        pages.append((stored: stored, languageCode: languageCode, shown: shown))
        return pages
    }
    return shown
}
