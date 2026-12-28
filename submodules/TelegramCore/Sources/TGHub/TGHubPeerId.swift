import Foundation

// TGHub: the ID of a user or a chat as it is written for the person ("Show ID and DC", the "Details" window).

/// The ID as Telegram API has it, or as Bot API has it: users alike, a basic group's is negative, a channel's or a
/// supergroup's is -(1000000000000 + id). A secret chat has no ID of its own to show: pass its user.
public func tghubPeerIdText(_ peerId: EnginePeer.Id, botApi: Bool) -> String {
    let value = peerId.id._internalGetInt64Value()
    guard botApi else {
        return "\(value)"
    }
    switch peerId.namespace {
    case Namespaces.Peer.CloudGroup:
        return "\(-value)"
    case Namespaces.Peer.CloudChannel:
        return "\(-(1_000_000_000_000 + value))"
    default:
        return "\(value)"
    }
}

/// The user on the other side of a secret chat; any other peer itself.
public func tghubShownPeerId(_ peer: EnginePeer) -> EnginePeer.Id {
    if case let .secretChat(secretChat) = peer {
        return secretChat.regularPeerId
    }
    return peer.id
}

/// The data center a file lies on, when its location says so. Nothing is requested.
public func tghubDatacenterId(_ resource: EngineMediaResource) -> Int? {
    guard let resource = resource._asResource() as? TelegramMultipartFetchableResource, resource.datacenterId > 0 else {
        return nil
    }
    return resource.datacenterId
}

/// The data center of the peer's photo, as far as the photo is known; nil without one.
private func tghubPhotoDatacenterId(_ peer: EnginePeer) -> Int? {
    guard let representation = peer.smallProfileImage else {
        return nil
    }
    return tghubDatacenterId(EngineMediaResource(representation.resource))
}

/// The profile's row: "ID • DC 2, Amsterdam" over the ID. Without a photo, "ID" alone.
public func tghubProfileIdRow(_ peer: EnginePeer, botApi: Bool, strings: TGHubStrings) -> (label: String, text: String) {
    let text = tghubPeerIdText(tghubShownPeerId(peer), botApi: botApi)
    if let datacenterId = tghubPhotoDatacenterId(peer) {
        let city = strings.datacenterCity(datacenterId).map { ", \($0)" } ?? ""
        return ("ID • DC \(datacenterId)\(city)", text)
    }
    return ("ID", text)
}
