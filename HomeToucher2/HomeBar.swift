//
//  HomeBar.swift
//  HomeToucher2
//

import SwiftUI

/// Slides in over the top of the panel, for switching homes and opening the settings.
/// While it is open the panel gets no touches, so closing it cannot press anything in the house.
struct HomeBar: View {
    let model: PanelModel

    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverOn
    /// Counts what the user does here. The bar closes when that stops.
    @State private var activity = 0

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.5)
                .ignoresSafeArea()
                .contentShape(.rect)
                .onTapGesture { model.closeBar() }
                .accessibilityLabel("Close")
                .accessibilityAddTraits(.isButton)
            HStack(spacing: 0) {
                homes
                Divider()
                    .frame(height: 32)
                Button { model.openSettings() } label: {
                    Image(systemName: "gearshape")
                        .font(.title3)
                        .frame(width: 60, height: 56)
                        .contentShape(.rect)
                }
                .accessibilityLabel("Settings")
            }
            .buttonStyle(.plain)
            .background(.regularMaterial, in: .rect(cornerRadius: 20))
            .clipShape(.rect(cornerRadius: 20))
            .frame(maxWidth: 700)
            .padding(12)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Homes and settings")
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { model.closeBar() }
        .task { await model.lookForHomes() }
        .task(id: activity) {
            guard !isVoiceOverOn, (try? await Task.sleep(for: .seconds(6))) != nil else { return }
            model.closeBar()
        }
    }

    /// As wide as the homes need. When there are too many for the screen they scroll.
    private var homes: some View {
        ViewThatFits(in: .horizontal) {
            row
            ScrollViewReader { reader in
                ScrollView(.horizontal) { row }
                    .scrollIndicators(.hidden)
                    .onScrollPhaseChange { _, _ in activity += 1 }
                    .onAppear { showSelected(with: reader) }
                    // The bar may be opened again while it is still closing, and is then the same one.
                    .onChange(of: model.settings.zone) { showSelected(with: reader) }
            }
        }
    }

    private func showSelected(with reader: ScrollViewProxy) {
        if let zone = model.settings.zone { reader.scrollTo(zone, anchor: .center) }
    }

    private var row: some View {
        HStack(spacing: 4) {
            ForEach(model.homes, id: \.self) { name in
                HomeButton(name: name, isSelected: name == model.settings.zone) {
                    model.select(zone: name)
                    model.closeBar()
                }
            }
        }
        .padding(.horizontal, 8)
    }
}

private struct HomeButton: View {
    let name: String
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: 6) {
                if isSelected { Image(systemName: "checkmark") }
                Text(name)
                    .lineLimit(1)
            }
            .fontWeight(isSelected ? .semibold : .regular)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(.white.opacity(isSelected ? 0.18 : 0), in: .capsule)
            .contentShape(.capsule)
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Shown once. Touches go through it to the panel.
struct BarHint: View {
    var body: some View {
        Label("Swipe down to switch home or open Settings", systemImage: "hand.draw")
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.regularMaterial, in: .capsule)
            .environment(\.colorScheme, .dark)
            .padding(12)
            .frame(maxHeight: .infinity, alignment: .top)
            .allowsHitTesting(false)
            .transition(.opacity)
    }
}
