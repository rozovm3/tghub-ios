/// TGHub: when the person's account was created, and the country of their number.
public struct TGHubProfileRegistration: Equatable {
    public let created: String
    public let country: String?

    public init(created: String, country: String?) {
        self.created = created
        self.country = country
    }
}

/// TGHub: the row of "Show ID and DC": "ID • DC 2, Amsterdam" over the ID (docs/spec/interface.md in the TGHub repository).
public struct TGHubProfilePeerId: Equatable {
    public let label: String
    public let text: String
    /// What its calendar says; nil: it has none.
    public let registration: TGHubProfileRegistration?

    public init(label: String, text: String, registration: TGHubProfileRegistration? = nil) {
        self.label = label
        self.text = text
        self.registration = registration
    }
}
