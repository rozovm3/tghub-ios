import Foundation
import Postbox

// TGHub Sync: the settings the devices share, as numbers of the core and back. What is saved is the same everywhere:
// the last change counts. The rules for Ghost Mode are in TGHubSyncGhost.swift. Marks, icons and transparency are not
// shared.

extension TGHubMessageHistorySettings {
    var tghubSyncValues: [(item: TGHubSyncSavingItem, value: UInt32)] {
        let flag: (Bool) -> UInt32 = { $0 ? 1 : 0 }
        let deleted: (TGHubChatKind) -> UInt32 = { flag(self.deletedIn.contains($0.rawValue)) }
        let edits: (TGHubChatKind) -> UInt32 = { flag(self.editsIn.contains($0.rawValue)) }
        let media: (TGHubMediaChatKind) -> UInt32 = { flag(self.mediaIn.contains($0.rawValue)) }
        let skipped: (TGHubMediaChatKind) -> UInt32 = { UInt32(bitPattern: self.media($0).skipped.rawValue) }
        let keep: (TGHubChatKind) -> UInt32 = { UInt32(max(0, self.retention($0).rawValue)) }
        return [
            (.deleted, flag(self.saveDeleted)),
            (.deletedPrivate, deleted(.privateChats)),
            (.deletedGroups, deleted(.groups)),
            (.deletedChannels, deleted(.channels)),
            (.edits, flag(self.saveEdits)),
            (.editsPrivate, edits(.privateChats)),
            (.editsGroups, edits(.groups)),
            (.editsChannels, edits(.channels)),
            (.media, flag(self.saveMedia)),
            (.mediaPrivate, media(.privateChats)),
            (.mediaPrivateGroups, media(.privateGroups)),
            (.mediaPublicGroups, media(.publicGroups)),
            (.mediaPrivateChannels, media(.privateChannels)),
            (.mediaPublicChannels, media(.publicChannels)),
            (.formatting, flag(self.saveFormatting)),
            (.reactions, flag(self.saveReactions)),
            (.bots, flag(self.saveInBots)),
            (.keepPrivate, keep(.privateChats)),
            (.keepGroups, keep(.groups)),
            (.keepChannels, keep(.channels)),
            (.mediaSkipPrivate, skipped(.privateChats)),
            (.mediaSkipPrivateGroups, skipped(.privateGroups)),
            (.mediaSkipPublicGroups, skipped(.publicGroups)),
            (.mediaSkipPrivateChannels, skipped(.privateChannels)),
            (.mediaSkipPublicChannels, skipped(.publicChannels))
        ]
    }

    mutating func tghubSyncApply(_ item: TGHubSyncSavingItem, _ value: UInt32) {
        let isOn = value != 0
        switch item {
        case .deleted:
            self.saveDeleted = isOn
        case .deletedPrivate:
            self.deletedIn.tghubSyncSet(TGHubChatKind.privateChats.rawValue, isOn)
        case .deletedGroups:
            self.deletedIn.tghubSyncSet(TGHubChatKind.groups.rawValue, isOn)
        case .deletedChannels:
            self.deletedIn.tghubSyncSet(TGHubChatKind.channels.rawValue, isOn)
        case .edits:
            self.saveEdits = isOn
        case .editsPrivate:
            self.editsIn.tghubSyncSet(TGHubChatKind.privateChats.rawValue, isOn)
        case .editsGroups:
            self.editsIn.tghubSyncSet(TGHubChatKind.groups.rawValue, isOn)
        case .editsChannels:
            self.editsIn.tghubSyncSet(TGHubChatKind.channels.rawValue, isOn)
        case .media:
            self.saveMedia = isOn
        case .mediaPrivate:
            self.mediaIn.tghubSyncSet(TGHubMediaChatKind.privateChats.rawValue, isOn)
        case .mediaPrivateGroups:
            self.mediaIn.tghubSyncSet(TGHubMediaChatKind.privateGroups.rawValue, isOn)
        case .mediaPublicGroups:
            self.mediaIn.tghubSyncSet(TGHubMediaChatKind.publicGroups.rawValue, isOn)
        case .mediaPrivateChannels:
            self.mediaIn.tghubSyncSet(TGHubMediaChatKind.privateChannels.rawValue, isOn)
        case .mediaPublicChannels:
            self.mediaIn.tghubSyncSet(TGHubMediaChatKind.publicChannels.rawValue, isOn)
        case .formatting:
            self.saveFormatting = isOn
        case .reactions:
            self.saveReactions = isOn
        case .bots:
            self.saveInBots = isOn
        case .icons, .translucent, .deletedMark, .editedMark:
            break
        case .keepPrivate:
            self.tghubSyncKeep(.privateChats, value)
        case .keepGroups:
            self.tghubSyncKeep(.groups, value)
        case .keepChannels:
            self.tghubSyncKeep(.channels, value)
        case .mediaSkipPrivate:
            self.tghubSyncSkip(.privateChats, value)
        case .mediaSkipPrivateGroups:
            self.tghubSyncSkip(.privateGroups, value)
        case .mediaSkipPublicGroups:
            self.tghubSyncSkip(.publicGroups, value)
        case .mediaSkipPrivateChannels:
            self.tghubSyncSkip(.privateChannels, value)
        case .mediaSkipPublicChannels:
            self.tghubSyncSkip(.publicChannels, value)
        }
    }

    private mutating func tghubSyncSkip(_ kind: TGHubMediaChatKind, _ value: UInt32) {
        self.updateMedia(kind, { $0.skipped = TGHubMediaKinds(rawValue: Int32(bitPattern: value)) })
    }

    /// A term this client does not offer becomes the next longer one it does: nothing goes earlier than was asked for.
    private mutating func tghubSyncKeep(_ kind: TGHubChatKind, _ days: UInt32) {
        if days == 0 {
            self.retention.removeValue(forKey: kind.rawValue)
            return
        }
        let terms = TGHubRetention.allCases.filter { $0 != .forever }.sorted(by: { $0.rawValue < $1.rawValue })
        if let term = terms.first(where: { UInt32($0.rawValue) >= days }) {
            self.retention[kind.rawValue] = term.rawValue
        } else {
            self.retention.removeValue(forKey: kind.rawValue)
        }
    }
}

private extension Set where Element == String {
    mutating func tghubSyncSet(_ value: String, _ isOn: Bool) {
        if isOn {
            self.insert(value)
        } else {
            self.remove(value)
        }
    }
}

extension TGHubGhostModeSettings {
    var tghubSyncValues: [(item: TGHubSyncGhostItem, value: UInt32)] {
        let flag: (Bool) -> UInt32 = { $0 ? 1 : 0 }
        return [
            (.read, flag(self.dontReadMessages)),
            (.stories, flag(self.dontReadStories)),
            (.online, flag(self.dontSendOnline)),
            (.typing, flag(self.dontSendTyping)),
            (.offline, flag(self.sendOfflineAfterOnline)),
            (.readAfterAction, flag(self.readAfterAction)),
            (.scheduled, flag(self.useScheduledMessages)),
            (.silent, UInt32(max(0, self.sendWithoutSound.rawValue))),
            (.suggestStories, flag(self.suggestGhostModeForStories))
        ]
    }

    mutating func tghubSyncApply(_ item: TGHubSyncGhostItem, _ value: UInt32) {
        let isOn = value != 0
        switch item {
        case .read:
            self.dontReadMessages = isOn
        case .stories:
            self.dontReadStories = isOn
        case .online:
            self.dontSendOnline = isOn
        case .typing:
            self.dontSendTyping = isOn
        case .offline:
            self.sendOfflineAfterOnline = isOn
        case .readAfterAction:
            self.readAfterAction = isOn
        case .scheduled:
            self.useScheduledMessages = isOn
        case .silent:
            if let value = Int32(exactly: value).flatMap(TGHubSendWithoutSound.init(rawValue:)) {
                self.sendWithoutSound = value
            }
        case .suggestStories:
            self.suggestGhostModeForStories = isOn
        case .lockRead, .lockStories, .lockOnline, .lockTyping, .lockOffline:
            break
        }
    }
}

extension TGHubSyncGhostItem {
    /// The greater, the more private.
    func privacy(_ value: UInt32) -> UInt32 {
        switch self {
        case .readAfterAction:
            return 1 - min(value, 1)
        case .lockRead, .lockStories, .lockOnline, .lockTyping, .lockOffline:
            return 0
        default:
            return value
        }
    }
}

extension TGHubExceptionMode {
    /// For reading and typing: "never" holds back most, "always" least.
    var tghubSyncPrivacy: Int {
        switch self {
        case .always:
            return 0
        case .default:
            return 1
        case .never:
            return 2
        }
    }
}
