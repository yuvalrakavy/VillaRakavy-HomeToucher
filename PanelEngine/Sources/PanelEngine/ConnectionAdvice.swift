/// The most likely reason that there is no connection, for telling the user what to do.
public enum ConnectionAdvice: Sendable, Equatable {
    case noNetwork
    case localNetworkNotAllowed
    /// The house announces itself on this network, but the panel does not work.
    case panelNotAnswering
    /// On a network, but not on Wi-Fi: probably away from home.
    case away
    /// On Wi-Fi, but the house is not there.
    case notFound
    case addressNotAnswering

    public init(target: PanelTarget, hasNetwork: Bool, hasWiFi: Bool, mayUseLocalNetwork: Bool, found: [String]) {
        guard hasNetwork else { self = .noNetwork; return }
        switch target {
        case _ where !mayUseLocalNetwork: self = .localNetworkNotAllowed
        case .direct: self = .addressNotAnswering
        case .zone(let name) where found.contains(name): self = .panelNotAnswering
        case .zone: self = hasWiFi ? .notFound : .away
        }
    }
}
