import Foundation
import SwiftSignalKit

// TGHub: the interface settings, "Appearance" and "Behavior" of Settings ▸ TGHub.
//
// One value for the whole app, apart from Telegram's own settings and with nothing personal in it, so it lives in the
// app's UserDefaults. Formatting functions read it from many threads and have no account at hand: they take the copy
// kept in memory. The module depends on SwiftSignalKit alone, so that any other one can import it.
// Behaviour and tests: docs/spec/interface.md in the TGHub repository.

/// How a profile shows its ID.
public enum TGHubPeerIdFormat: Int32, CaseIterable {
    case hidden = 0
    case telegramApi = 1
    case botApi = 2
}

/// The optional items of a message's menu, in the order of the settings screen.
public enum TGHubMessageMenuItem: String, CaseIterable {
    // Raw values are the keys the settings are kept under, the same on all three platforms.
    case copyPhoto = "menuCopyPhoto"
    case saveToSavedMessages = "menuSave"
    case repeatMessage = "menuRepeat"
    case clearFile = "menuClear"
    case editHistory = "menuEditHistory"
    case report = "menuReport"
    case details = "menuDetails"

    fileprivate var isShownByDefault: Bool {
        switch self {
        case .repeatMessage, .clearFile:
            return false
        case .copyPhoto, .saveToSavedMessages, .editHistory, .report, .details:
            return true
        }
    }
}

public struct TGHubInterfaceSettings: Equatable {
    // Appearance
    public var removeMessageTails: Bool = true
    public var hideShareButton: Bool = true
    public var showForwardCount: Bool = true
    public var showOnlineIndicator: Bool = true
    public var showPollResults: Bool = true
    public var filterZalgo: Bool = true
    public var timeWithSeconds: Bool = true
    public var exactNumbers: Bool = true
    public var relativeLastSeen: Bool = false
    public var peerIdFormat: TGHubPeerIdFormat = .telegramApi
    public var hidePhoneNumber: Bool = false

    // Behavior
    public var hiddenMenuItems: Set<TGHubMessageMenuItem> = Set(TGHubMessageMenuItem.allCases.filter { !$0.isShownByDefault })
    public var groupMessageMenu: Bool = true
    public var hideArchive: Bool = false
    public var openArchiveOnPull: Bool = false
    public var disableUnarchiveSwipe: Bool = true
    public var saveLastSeen: Bool = false
    public var saveReadDates: Bool = false
    public var vibration: Bool = true

    public init() {
    }

    public func showsMenuItem(_ item: TGHubMessageMenuItem) -> Bool {
        return !self.hiddenMenuItems.contains(item)
    }

    /// Whether a change from `other` alters what open lists and chats show.
    fileprivate func looksDifferent(from other: TGHubInterfaceSettings) -> Bool {
        var lhs = self
        var rhs = other
        let behaviorKeys: [WritableKeyPath<TGHubInterfaceSettings, Bool>] = [\.groupMessageMenu, \.vibration, \.openArchiveOnPull, \.saveLastSeen, \.saveReadDates]
        for key in behaviorKeys {
            lhs[keyPath: key] = false
            rhs[keyPath: key] = false
        }
        lhs.hiddenMenuItems = Set()
        rhs.hiddenMenuItems = Set()
        return lhs != rhs
    }
}

private extension TGHubInterfaceSettings {
    /// The keys are the same on all three platforms (docs/spec/interface.md, "Ключи"): TGHub Sync will carry them.
    static let flags: [(key: String, path: WritableKeyPath<TGHubInterfaceSettings, Bool>)] = [
        ("removeMessageTail", \.removeMessageTails),
        ("hideShareButton", \.hideShareButton),
        ("showForwardCount", \.showForwardCount),
        ("showOnlineIndicator", \.showOnlineIndicator),
        ("pollResultsBeforeVoting", \.showPollResults),
        ("filterZalgo", \.filterZalgo),
        ("timeWithSeconds", \.timeWithSeconds),
        ("exactNumbers", \.exactNumbers),
        ("relativeLastSeen", \.relativeLastSeen),
        ("hidePhoneNumber", \.hidePhoneNumber),
        ("groupMessageMenu", \.groupMessageMenu),
        ("hideArchive", \.hideArchive),
        ("openArchiveOnPull", \.openArchiveOnPull),
        ("disableUnarchiveSwipe", \.disableUnarchiveSwipe),
        ("saveLastSeen", \.saveLastSeen),
        ("saveReadDates", \.saveReadDates),
        ("inAppVibration", \.vibration)
    ]

    /// What is not in the dictionary (a setting added by a later version) keeps its default.
    init(dictionary: [String: Any]) {
        self.init()
        for flag in TGHubInterfaceSettings.flags {
            if let value = dictionary[flag.key] as? Bool {
                self[keyPath: flag.path] = value
            }
        }
        if let rawValue = dictionary["showIdAndDc"] as? Int, let value = TGHubPeerIdFormat(rawValue: Int32(clamping: rawValue)) {
            self.peerIdFormat = value
        }
        for item in TGHubMessageMenuItem.allCases {
            if let isShown = dictionary[item.rawValue] as? Bool {
                if isShown {
                    self.hiddenMenuItems.remove(item)
                } else {
                    self.hiddenMenuItems.insert(item)
                }
            }
        }
    }

    var dictionary: [String: Any] {
        var result: [String: Any] = [:]
        for flag in TGHubInterfaceSettings.flags {
            result[flag.key] = self[keyPath: flag.path]
        }
        result["showIdAndDc"] = Int(self.peerIdFormat.rawValue)
        for item in TGHubMessageMenuItem.allCases {
            result[item.rawValue] = self.showsMenuItem(item)
        }
        return result
    }
}

public enum TGHubInterface {
    private static let defaultsKey = "tghub.interface"

    private struct State {
        var settings: TGHubInterfaceSettings
        var revision: Int32
    }

    private static let state = Atomic<State>(value: State(
        settings: TGHubInterfaceSettings(dictionary: UserDefaults.standard.dictionary(forKey: TGHubInterface.defaultsKey) ?? [:]),
        revision: 0
    ))
    private static let settingsPromise = ValuePromise<TGHubInterfaceSettings>(TGHubInterface.current, ignoreRepeated: true)
    private static let revisionPromise = ValuePromise<Int32>(0, ignoreRepeated: true)

    /// The settings as they are now, from any thread.
    public static var current: TGHubInterfaceSettings {
        return self.state.with { $0.settings }
    }

    /// Grows with every change that open lists and chats have to be drawn again for.
    public static var revision: Int32 {
        return self.state.with { $0.revision }
    }

    public static func settings() -> Signal<TGHubInterfaceSettings, NoError> {
        return self.settingsPromise.get()
    }

    /// `revision` as a signal: the presentation data is made anew with each value, which redraws everything open.
    public static func revisions() -> Signal<Int32, NoError> {
        return self.revisionPromise.get()
    }

    /// Called on the main thread, by the settings screens.
    public static func update(_ f: (inout TGHubInterfaceSettings) -> Void) {
        let updated = self.state.modify { state in
            var state = state
            let previous = state.settings
            f(&state.settings)
            if state.settings.looksDifferent(from: previous) {
                state.revision += 1
            }
            return state
        }
        UserDefaults.standard.set(updated.settings.dictionary, forKey: self.defaultsKey)
        self.settingsPromise.set(updated.settings)
        self.revisionPromise.set(updated.revision)
    }
}
