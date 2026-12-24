//
//  NoConnectionView.swift
//  HomeToucher2
//

import Network
import PanelEngine
import SwiftUI

/// Says which house cannot be reached, and why as far as this device can tell. The app keeps trying meanwhile.
struct NoConnectionView: View {
    let target: PanelTarget
    let tryNow: () -> Void
    let openSettings: () -> Void

    @Environment(\.openURL) private var openURL
    @State private var hasNetwork = true
    @State private var hasWiFi = true
    @State private var mayUseLocalNetwork = true
    @State private var found: [String] = []

    private var advice: ConnectionAdvice {
        ConnectionAdvice(target: target, hasNetwork: hasNetwork, hasWiFi: hasWiFi,
                         mayUseLocalNetwork: mayUseLocalNetwork, found: found)
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.6))
        .environment(\.colorScheme, .dark)
        .task {
            for await path in NWPathMonitor() {
                hasNetwork = path.status == .satisfied
                hasWiFi = path.availableInterfaces.contains { [.wifi, .wiredEthernet].contains($0.type) }
            }
        }
        .task {
            for await state in BonjourZones().states() {
                switch state {
                case .found(let zones):
                    found = zones.map(\.name)
                    mayUseLocalNetwork = true
                case .notAllowed:
                    mayUseLocalNetwork = false
                }
            }
        }
    }

    private var content: some View {
        VStack(spacing: 16) {
            title
                .font(.title2.bold())
            Text(advice.text)
                .foregroundStyle(.secondary)
            Label { Text("Still trying…") } icon: { ProgressView() }
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack(spacing: 16) {
                if advice == .localNetworkNotAllowed {
                    Button("Open iOS Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button("Try Now", action: tryNow)
                        .buttonStyle(.borderedProminent)
                }
                Button("Settings", action: openSettings)
                    .buttonStyle(.bordered)
            }
            .controlSize(.large)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 480)
        .padding(24)
    }

    private var title: Text {
        switch target {
        case .zone(let name): Text("No connection to \(name)", comment: "The variable is the name of a house")
        case .direct(let address): Text("No connection to \(address.host)", comment: "The variable is a network address")
        }
    }
}

private extension ConnectionAdvice {
    var text: LocalizedStringResource {
        switch self {
        case .noNetwork: "This device is not connected to a network."
        case .localNetworkNotAllowed: "HomeToucher may not use the local network. Turn on Local Network for it in iOS Settings."
        case .panelNotAnswering: "The home was found, but this panel does not answer. The server may be starting."
        case .away: "This device is not on Wi-Fi. When you are away, Tailscale must be connected."
        case .notFound: "This home was not found on this network. Check that this is the right Wi-Fi. When you are away, Tailscale must be connected."
        case .addressNotAnswering: "Nothing answers at this address. Check it in Settings."
        }
    }
}
