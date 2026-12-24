//
//  SettingsView.swift
//  HomeToucher2
//

import CoreLocation
import PanelEngine
import SwiftUI

struct SettingsView: View {
    let model: PanelModel
    let settings: AppSettings

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                ZonesSection(model: model, settings: settings)
                PanelSection(settings: settings)
                AddressSection(settings: settings)
                PicturesSection(settings: settings, cache: model.cache)
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .disabled(settings.target == nil)
                }
            }
        }
        // Without anything to connect to there is nothing to go back to.
        .interactiveDismissDisabled(settings.target == nil)
    }
}

/// The saved zones and those on this network.
private struct ZonesSection: View {
    let model: PanelModel
    @Bindable var settings: AppSettings

    @Environment(\.dismiss) private var dismiss
    @State private var found: [String] = []

    var body: some View {
        let saved = model.zoneNames
        Section {
            ForEach(Set(saved).union(found).sorted(), id: \.self) { name in
                ZoneRow(name: name, isSelected: !settings.usesAddress && settings.zone == name) {
                    model.select(zone: name)
                    dismiss()
                }
                .deleteDisabled(!saved.contains(name))
            }
            .onDelete { offsets in
                let names = Set(saved).union(found).sorted()
                for name in offsets.map({ names[$0] }) { model.remove(zone: name) }
            }
            if saved.isEmpty, found.isEmpty {
                Label { Text("Looking for homes on this network…") } icon: { ProgressView() }
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Homes")
        } footer: {
            Text("A home is any house or apartment with its own HomeTouch server.")
        }
        .task {
            for await zones in BonjourZones().zones() { found = zones.map(\.name) }
        }
        Section {
            Toggle("Select the home by location", isOn: $settings.selectsByLocation)
        }
    }
}

private struct ZoneRow: View {
    let name: String
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack {
                Text(name)
                    .foregroundStyle(Color.primary)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                }
            }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct PanelSection: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Section {
            LabeledContent("Name") {
                TextField("Name", text: $settings.panelName, prompt: Text(UIDevice.current.name))
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
            }
        } header: {
            Text("This panel")
        } footer: {
            Text("Every device needs its own name. With a new name, the server treats this device as a new panel.")
        }
        Section {
            Toggle("Vibrate on touch", isOn: $settings.vibrates)
            Toggle("Keep the screen on while charging", isOn: $settings.staysOnWhileCharging)
        }
    }
}

private struct AddressSection: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Section {
            Toggle("Connect to an address", isOn: $settings.usesAddress)
            if settings.usesAddress {
                TextField("Address", text: $settings.address, prompt: Text(verbatim: "10.0.0.5:5900"))
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .environment(\.layoutDirection, .leftToRight)
            }
        } footer: {
            Text("Connects straight to one panel and does not look for a home.")
        }
    }
}

private struct PicturesSection: View {
    @Bindable var settings: AppSettings
    let cache: FrameCache

    @State private var size = 0

    var body: some View {
        Section {
            Toggle("Save pictures", isOn: $settings.savesPictures)
            LabeledContent("Saved pictures") { Text(Int64(size), format: .byteCount(style: .file)) }
            Button("Delete saved pictures", role: .destructive) {
                cache.clear()
                size = cache.size
            }
            .disabled(size == 0)
        } footer: {
            Text("Saved pictures make known screens appear faster.")
        }
        .onAppear { size = cache.size }
    }
}
