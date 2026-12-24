//
//  ContentView.swift
//  HomeToucher2
//

import PanelEngine
import SwiftUI

struct ContentView: View {
    @Bindable var model: PanelModel

    var body: some View {
        ZStack {
            PanelPicture(model: model, isDimmed: !model.isConnected)
                .ignoresSafeArea()
            if model.showsNoConnection, let zone = model.settings.zone {
                GeometryReader { geometry in
                    NoConnectionView(zone: zone, tryNow: model.tryNow) { model.openSettings() }
                        .padding(.bottom, geometry.fold.map { geometry.size.height - $0 } ?? 0)
                }
            }
            FreeSpaceButtons(model: model)
            if model.showsBar { HomeBar(model: model) }
            if model.showsHint { BarHint() }
        }
        .animation(.snappy, value: model.showsBar)
        .animation(.default, value: model.showsHint)
        .statusBarHidden()
        .sheet(isPresented: $model.showsSettings, onDismiss: model.settingsClosed) {
            SettingsView(model: model, settings: model.settings)
        }
        .panelNameQuestion(isPresented: $model.asksForName) {
            // Short, so that both buttons fit side by side above the keyboard.
            Button("Skip", role: .cancel) { model.answerName(nil) }
        } onName: { name in
            model.answerName(name)
        }
    }
}

/// The panel itself: exact pixels, and a finger's press and release, are UIKit's job.
private struct PanelPicture: UIViewRepresentable {
    let model: PanelModel
    let isDimmed: Bool

    func makeUIView(context: Context) -> FrameBufferView {
        let view = FrameBufferView()
        model.attach(view)
        return view
    }

    func updateUIView(_ view: FrameBufferView, context: Context) {
        view.isDimmed = isDimmed
    }
}

private extension GeometryProxy {
    /// The top of the fold, while an iPhone Duo is half open with the fold running from side to side.
    var fold: CGFloat? {
        guard #available(iOS 27.1, *) else { return nil }
        return reservedRegions(kind: .division).first { $0.isActive && $0.frame.width > $0.frame.height }?.frame.minY
    }
}

/// Buttons where the panel leaves space: in the strip that an iPhone Duo keeps clear on one side,
/// and below the picture in a window that is higher than it needs. Elsewhere the panel uses the whole screen.
private struct FreeSpaceButtons: View {
    let model: PanelModel

    var body: some View {
        GeometryReader { geometry in
            let insets = geometry.safeAreaInsets
            let size = geometry.size
            let strip = abs(insets.leading - insets.trailing)
            // For a picture as wide as the window.
            let below = model.panelSize.map { (size.height - size.width * CGFloat($0.height) / CGFloat($0.width)) / 2 } ?? 0
            if strip >= 44 {
                VStack(spacing: 24) { PanelButtons(model: model, width: strip) }
                    .position(x: insets.leading > insets.trailing ? -strip / 2 : size.width + strip / 2, y: size.height / 2)
            } else if below >= 90 {
                HStack(spacing: 24) { PanelButtons(model: model, width: 120) }
                    .position(x: size.width / 2, y: size.height - 50)
            }
        }
        .foregroundStyle(.white.opacity(0.75))
        // The strip is on a side of the phone, whatever the language.
        .environment(\.layoutDirection, .leftToRight)
    }
}

private struct PanelButtons: View {
    let model: PanelModel
    let width: CGFloat

    var body: some View {
        if model.homes.count > 1 {
            ZoneMenu(names: model.homes, selected: model.settings.zone, select: model.select)
                .frame(width: width)
        }
        Button { model.openSettings() } label: {
            Image(systemName: "gearshape")
                .font(.title2)
                .frame(width: width, height: 60)
                .contentShape(.rect)
        }
        .accessibilityLabel("Settings")
    }
}

private struct ZoneMenu: View {
    let names: [String]
    let selected: String?
    let select: (String) -> Void

    var body: some View {
        Menu {
            ForEach(names, id: \.self) { name in
                Button { select(name) } label: {
                    if name == selected {
                        Label(name, systemImage: "checkmark")
                    } else {
                        Text(name)
                    }
                }
            }
        } label: {
            VStack(spacing: 6) {
                Image(systemName: "house")
                    .font(.title2)
                if let selected {
                    Text(selected)
                        .font(.caption2)
                        .lineLimit(3)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: 60)
            .contentShape(.rect)
        }
        .accessibilityLabel("Switch home")
    }
}
