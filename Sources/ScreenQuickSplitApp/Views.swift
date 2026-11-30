import SwiftUI
import ScreenQuickSplitProtocol

struct MainView: View {
    let store: SessionStore

    var body: some View {
        let state = store.state
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text("DELL U3425WE / MACOS").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text("A little space for you.").font(.largeTitle.bold())
                Text("Full-width focus. One-toggle presentations.").foregroundStyle(.secondary)
            }
            LayoutPreview(mode: state.mode)
            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle(isOn: Binding(get: { store.state.presentationEnabled },
                                         set: { store.setPresentationEnabled($0) })) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Presentation mode").font(.title3.weight(.semibold))
                            Text("One Thunderbolt · 2560 + 880").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.switch)
                    .disabled(!state.canToggle)
                    .accessibilityIdentifier("presentation-toggle")
                    HStack {
                        if state.busy { ProgressView().controlSize(.small) }
                        Text(state.headline).font(.callout.weight(.medium))
                        Spacer()
                    }
                    if state.busy { ProgressView().progressViewStyle(.linear) }
                }.padding(10)
            }
            Text(state.message)
                .foregroundStyle(state.error ? Color.red : Color.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                .accessibilityIdentifier("session-message")
            HStack {
                MonitorPicker(store: store)
                Button(state.permissionsGranted || state.resourcesRetained ? "Refresh" : "Restart / recheck") { store.refresh() }
                    .disabled(!state.canRecheck)
            }
            HStack {
                if !state.permissionsGranted {
                    Button("Grant permissions") { store.grantPermissions() }.disabled(!state.canGrantPermissions)
                }
                Button("Release native session") { store.release() }.disabled(!state.canRelease)
                Spacer()
                if let elapsed = state.requestToReplyMS {
                    Text(String(format: "%.2f s request-to-reply", elapsed / 1000))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 5) {
                Text("Share ‘\(ProductIdentity.presentationName)’ in your meeting app.")
                Text("Keep the monitor’s PIP/PBP off. Release the native session to restore ordinary desktops.")
                Text("\(ProductIdentity.name) \(ProductIdentity.version) · \(state.phase) · Panel latency unverified")
            }.font(.caption).foregroundStyle(.secondary)
        }
        .padding(28)
        .frame(minWidth: 620, idealWidth: 680, minHeight: 590)
    }
}

private struct LayoutPreview: View {
    let mode: WorkspaceMode
    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 6) {
                panel(mode == .split ? "Presentation" : mode == .full ? "Full width" : "Native desktop",
                      subtitle: mode == .split ? "2560 × 1440" : "3440 × 1440", color: .green.opacity(0.22))
                if mode == .split {
                    panel("Private", subtitle: "880 × 1440", color: .yellow.opacity(0.25))
                        .frame(width: (geometry.size.width - 24) * 0.256)
                }
            }
            .padding(9)
            .background(Color.primary.opacity(0.85), in: RoundedRectangle(cornerRadius: 12))
        }
        .frame(height: 136)
        .accessibilityElement(children: .combine)
    }
    private func panel(_ title: String, subtitle: String, color: Color) -> some View {
        VStack(spacing: 8) {
            Text(title).font(.headline)
            Text(subtitle).font(.caption)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
        .overlay(color)
        .clipShape(RoundedRectangle(cornerRadius: 5))
    }
}

struct MonitorPicker: View {
    let store: SessionStore
    var body: some View {
        Picker("Monitor", selection: Binding<UInt32?>(
            get: { store.state.selectedMonitor?.serial }, set: { store.selectMonitor(serial: $0) })) {
                Text("Choose a monitor…").tag(nil as UInt32?)
                ForEach(store.state.monitors) { monitor in Text(monitor.label).tag(Optional(monitor.serial)) }
            }
            .disabled(store.state.busy || store.state.resourcesRetained)
            .accessibilityIdentifier("monitor-picker")
    }
}

struct SettingsView: View {
    let store: SessionStore
    var body: some View {
        Form {
            Section("Display") {
                MonitorPicker(store: store)
                Text("Your selected monitor is saved in \(ProductIdentity.name) settings.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("\(ProductIdentity.helperDisplayName) permissions") {
                permission("Accessibility", granted: store.state.accessibility)
                permission("Screen Recording", granted: store.state.screenRecording)
                HStack {
                    Button("Grant permissions") { store.grantPermissions() }.disabled(!store.state.canGrantPermissions)
                    Button("Restart / recheck") { store.refresh() }.disabled(!store.state.canRecheck)
                }
                Text("Permission requests open only when you choose Grant permissions. Release the session before restarting the renderer.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Session") {
                LabeledContent("Phase", value: store.state.phase)
                LabeledContent("Attachment", value: store.state.attachment)
                LabeledContent("Renderer", value: ProductIdentity.helperDisplayName)
                Text(store.state.message).foregroundStyle(store.state.error ? .red : .secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 440)
    }
    private func permission(_ name: String, granted: Bool) -> some View {
        LabeledContent(name) {
            Label(granted ? "Granted" : "Required", systemImage: granted ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(granted ? Color.green : Color.secondary)
        }
    }
}
