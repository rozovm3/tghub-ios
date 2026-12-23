/// TGHub: the row of "Show ID and DC": "ID • DC 2" over the ID (docs/spec/interface.md in the TGHub repository).
public struct TGHubProfilePeerId: Equatable {
    public let label: String
    public let text: String

    public init(label: String, text: String) {
        self.label = label
        self.text = text
    }
}
