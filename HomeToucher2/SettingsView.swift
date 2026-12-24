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
    /// A new device needs a home before anything else. Later the homes are in the bar, and come last here.
    @State private var startsWithHomes: Bool
    /// The home that was chosen, while the panel's name is asked for.
    @State private var chosen: String?
    @State private var isNaming = false
    @State private var newName = ""

    init(model: PanelModel, settings: AppSettings) {
        self.model = model
        self.settings = settings
        _startsWithHomes = State(initialValue: settings.zone == nil)
    }

    var body: some View {
        NavigationStack {
            Form {
                if startsWithHomes { ZonesSection(model: model, settings: settings, choose: choose) }
                PanelSection(settings: settings)
                CacheSection(settings: settings, cache: model.cache)
                HomeOptionsSection(settings: settings)
                if !startsWithHomes { ZonesSection(model: model, settings: settings, choose: choose) }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .disabled(settings.zone == nil)
                }
            }
        }
        .alert("Name this panel", isPresented: $isNaming) {
            TextField("Name", text: $newName)
                .autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Continue") {
                settings.panelName = newName
                // Without a name nothing is chosen, and the next tap asks again.
                if let chosen, !settings.needsPanelName { select(chosen) }
            }
            .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("For example, “Dana’s iPhone”.")
        }
        // Without a home there is nothing to go back to.
        .interactiveDismissDisabled(settings.zone == nil)
    }

    private func choose(_ name: String) {
        if settings.needsPanelName {
            chosen = name
            isNaming = true
        } else {
            select(name)
        }
    }

    private func select(_ name: String) {
        model.select(zone: name)
        dismiss()
    }
}

/// The saved zones and those on this network.
private struct ZonesSection: View {
    let model: PanelModel
    let settings: AppSettings

    let choose: (String) -> Void

    var body: some View {
        let saved = model.zoneNames
        let names = model.homes
        Section {
            ForEach(names, id: \.self) { name in
                ZoneRow(name: name, isSelected: settings.zone == name) {
                    choose(name)
                }
                .deleteDisabled(!saved.contains(name))
            }
            .onDelete { offsets in
                for name in offsets.map({ names[$0] }) { model.remove(zone: name) }
            }
            if names.isEmpty {
                Label { Text("Looking for homes on this network…") } icon: { ProgressView() }
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Homes")
        } footer: {
            Text("A home is any house or apartment with its own HomeTouch server.")
        }
    }
}

private struct HomeOptionsSection: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Section {
            Toggle("Select the home by location", isOn: $settings.selectsByLocation)
            Toggle("Show test homes", isOn: $settings.showsTestHomes)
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

private struct CacheSection: View {
    @Bindable var settings: AppSettings
    let cache: FrameCache

    @State private var size = 0

    var body: some View {
        Section {
            Toggle("Cache screen images", isOn: $settings.cachesImages)
            LabeledContent("Cached images") { Text(Int64(size), format: .byteCount(style: .file)) }
            Button("Delete cached images", role: .destructive) {
                cache.clear()
                size = cache.size
            }
            .disabled(size == 0)
        } footer: {
            Text("Cached images make known screens appear faster.")
        }
        .onAppear { size = cache.size }
    }
}
