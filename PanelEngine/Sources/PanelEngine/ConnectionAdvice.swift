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

    public init(zone: String, hasNetwork: Bool, hasWiFi: Bool, mayUseLocalNetwork: Bool, found: [String]) {
        self = if !hasNetwork {
            .noNetwork
        } else if !mayUseLocalNetwork {
            .localNetworkNotAllowed
        } else if found.contains(zone) {
            .panelNotAnswering
        } else {
            hasWiFi ? .notFound : .away
        }
    }
}
