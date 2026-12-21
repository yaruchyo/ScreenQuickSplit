import SwiftUI
import AppKit
import ScreenQuickSplitProtocol

struct MainView: View {
    let store: SessionStore

    var body: some View {
        let state = store.state
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text("SCREEN QUICK SPLIT").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text("A little space for you.").font(.largeTitle.bold())
                Text("Full-width focus. One-toggle presentations.").foregroundStyle(.secondary)
            }
            MonitorPicker(store: store)
            LayoutPreview(store: store)
            SplitPresetBar(store: store)
            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle(isOn: Binding(get: { store.state.presentationEnabled },
                                         set: { store.setPresentationEnabled($0) })) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Presentation mode").font(.title3.weight(.semibold))
                            let dims = store.splitDimensions
                            Text("One cable · \(dims.0) + \(dims.1)").font(.caption).foregroundStyle(.secondary)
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
                Button("Setup…") { store.showingSetup = true }
                Text(state.selectedMonitor?.name ?? "No display selected").foregroundStyle(.secondary)
                Spacer()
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
                Text("Share '\(ProductIdentity.presentationName)' in your meeting app.")
                Text("Keep the monitor's PIP/PBP off. Release the native session to restore ordinary desktops.")
                Text("\(ProductIdentity.name) \(ProductIdentity.version) · \(state.phase) · Panel latency unverified")
            }.font(.caption).foregroundStyle(.secondary)
        }
        .padding(28)
        .frame(minWidth: 620, idealWidth: 680, minHeight: 640)
        .sheet(isPresented: Binding(get: { store.showingSetup }, set: { store.showingSetup = $0 })) { SetupView(store: store) }
        .onChange(of: state.connected) { _, connected in
            if connected && (!state.compatible || !state.permissionsGranted ||
                state.selectedMonitor?.outputEligible != true) { store.showingSetup = true }
        }
    }
}

private struct LayoutPreview: View {
    let store: SessionStore

    private var caption: String {
        if store.state.busy { return "Applying layout…" }
        if store.editingSplit || store.splitIsPending { return "Preview · release the divider to apply" }
        if store.state.presentationEnabled { return "Split active · drag the divider to resize" }
        return "Split preview · enable Presentation mode to use this layout"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            GeometryReader { geometry in
                let width = geometry.size.width
                let divider = width * store.splitFraction
                let dimensions = store.splitDimensions
                let height = store.state.selectedMonitor?.height ?? 0
                ZStack(alignment: .leading) {
                    HStack(spacing: 0) {
                        panel("Presentation", width: dimensions.0, height: height,
                              color: Color.accentColor.opacity(0.12), compact: divider < 110)
                            .frame(width: divider)
                        panel("Private", width: dimensions.1, height: height,
                              color: Color.secondary.opacity(0.08), compact: width - divider < 110)
                            .frame(width: width - divider)
                    }
                    DividerHandle(store: store, previewWidth: width)
                        .frame(height: geometry.size.height)
                        .offset(x: divider - DividerHandle.hitWidth / 2)
                }
                .coordinateSpace(name: "partition-preview")
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.14)))
            }
            .frame(height: 158)
            Text(caption).font(.caption).foregroundStyle(.secondary)
        }
        .onExitCommand { store.cancelSplitEditing() }
    }
    private func panel(_ title: String, width: Int, height: Int, color: Color, compact: Bool) -> some View {
        VStack(spacing: 6) {
            Text(title).font(compact ? .caption : .headline).lineLimit(1).minimumScaleFactor(0.65)
            Text(height > 0 ? (compact ? "\(width)\n× \(height)" : "\(width) × \(height)") : "—")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(color)
    }
}

private struct DividerHandle: View {
    static let hitWidth: CGFloat = 28
    let store: SessionStore
    let previewWidth: CGFloat

    var body: some View {
        handle
            .frame(width: Self.hitWidth)
            .contentShape(Rectangle())
            .onHover { over in
                if over && store.canEditSplit { NSCursor.resizeLeftRight.set() }
                else { NSCursor.arrow.set() }
            }
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("partition-preview"))
                .onChanged { value in store.setSplitFraction(value.location.x / max(1, previewWidth)) }
                .onEnded { _ in store.commitSplit() })
            .allowsHitTesting(store.canEditSplit)
            .accessibilityElement()
            .accessibilityLabel("Workspace divider")
            .accessibilityValue(store.currentSplit.percentLabel)
            .accessibilityHint("Adjusts Presentation and Private workspace widths")
            .accessibilityAdjustableAction { direction in
                let step = direction == .increment ? 0.01 : -0.01
                store.setSplitFraction(store.splitFraction + step)
                store.commitSplit()
            }
            .accessibilityIdentifier("workspace-divider")
    }

    private var handle: some View {
        ZStack {
            Rectangle().fill(Color.primary.opacity(0.3)).frame(width: 1)
            RoundedRectangle(cornerRadius: 5)
                .fill(Color(nsColor: .controlBackgroundColor))
                .frame(width: 14, height: 38)
                .overlay(Image(systemName: "line.3.horizontal")
                    .font(.system(size: 9, weight: .semibold)).rotationEffect(.degrees(90)))
                .shadow(color: .black.opacity(0.16), radius: 3, y: 1)
        }
    }
}

struct SplitPresetBar: View {
    let store: SessionStore
    private let presets: [(String, SplitConfiguration)] = [
        ("50 / 50", .fiftyFifty),
        ("74 / 26", .seventyFourTwentySix),
        ("90 / 10", .ninetyTen),
    ]

    var body: some View {
        HStack {
            HStack(spacing: 3) {
                ForEach(presets, id: \.0) { label, config in
                    let selected = store.currentSplit.matches(config, totalWidth: store.state.selectedMonitor?.width ?? 3440)
                    Button { store.selectSplit(config) } label: {
                        Text(label).font(.callout.weight(selected ? .semibold : .regular)).monospacedDigit()
                            .frame(width: 82, height: 28)
                            .foregroundStyle(selected ? Color.accentColor : Color.primary)
                            .background(selected ? Color(nsColor: .controlBackgroundColor) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("split-preset-\(config.numerator)-\(config.denominator)")
                }
            }
            .padding(3)
            .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
            .disabled(!store.canEditSplit)
            Spacer()
            if !presets.contains(where: { store.currentSplit.matches($0.1, totalWidth: store.state.selectedMonitor?.width ?? 3440) }) {
                Text("Custom · \(store.currentSplit.percentLabel)").font(.caption).foregroundStyle(.secondary)
            }
        }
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
                Button("Setup and restore display configuration…") { store.showingSettingsSetup = true }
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
        .sheet(isPresented: Binding(get: { store.showingSettingsSetup }, set: { store.showingSettingsSetup = $0 })) { SetupView(store: store) }
    }
    private func permission(_ name: String, granted: Bool) -> some View {
        LabeledContent(name) {
            Label(granted ? "Granted" : "Required", systemImage: granted ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(granted ? Color.green : Color.secondary)
        }
    }
}

struct SetupView: View {
    let store: SessionStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let state = store.state
        VStack(alignment: .leading, spacing: 16) {
            Text("Set up Screen Quick Split").font(.title2.bold())
            Text("Apple Silicon technical preview · not notarized").font(.caption).foregroundStyle(.secondary)
            Form {
                Section("1. Compatibility") {
                    Label(state.compatible ? "Reviewed output backend available" : "Output backend unavailable",
                          systemImage: state.compatible ? "checkmark.circle.fill" : "exclamationmark.circle")
                    Text("Compatibility depends on the installed macOS display frameworks. Keep the MacBook’s built-in screen active. The verified output is one unscaled Dell U3425WE at 3440 × 1440; keep PIP/PBP and Screen Partition off.")
                        .font(.caption)
                    MonitorPicker(store: store)
                }
                Section("2. One-time display configuration") {
                    Label(state.selectedMonitor?.outputEligible == true ? "Runtime display role is ready" : "Runtime display role is not confirmed",
                          systemImage: state.selectedMonitor?.outputEligible == true ? "checkmark.circle.fill" : "circle")
                    Text("Configure Display installs a Dell-model override with administrator authorization and backs up any existing configuration. It persists after quitting. Reconnect the monitor afterward and choose Refresh.")
                        .font(.caption)
                    HStack {
                        Button("Configure Display…") { store.configureDisplay() }.disabled(!state.canConfigureDisplay)
                        Button("Refresh") { store.refresh() }.disabled(!state.canRecheck)
                    }
                    if let setup = state.setup {
                        Text(setup.message).font(.caption).textSelection(.enabled)
                    }
                    Button("Restore Original Configuration…") { store.confirmingSetupRestore = true }
                        .disabled(!state.canRestoreDisplay)
                }
                Section("3. Helper permissions") {
                    Label("Accessibility", systemImage: state.accessibility ? "checkmark.circle.fill" : "circle")
                    Label("Screen Recording", systemImage: state.screenRecording ? "checkmark.circle.fill" : "circle")
                    Text("Grant access to Screen Quick Split Helper in System Settings → Privacy & Security. Ad-hoc-signed updates may require granting access again.")
                        .font(.caption)
                    HStack {
                        Button("Grant permissions") { store.grantPermissions() }.disabled(!state.canGrantPermissions)
                        Button("Restart / recheck") { store.refresh() }.disabled(!state.canRecheck)
                    }
                }
            }
            .formStyle(.grouped)
            if state.busy { ProgressView("Waiting for the helper…") }
            Text(state.message).font(.caption).foregroundStyle(state.error ? .red : .secondary).textSelection(.enabled)
            HStack {
                Text("Setup never enables Presentation mode automatically.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 570, height: 650)
        .confirmationDialog("Restore the original Dell display configuration?", isPresented:
            Binding(get: { store.confirmingSetupRestore }, set: { store.confirmingSetupRestore = $0 })) {
            Button("Restore Original Configuration") { store.restoreDisplay() }
        } message: {
            Text("macOS will request administrator authorization. Reconnect the monitor afterward. The original backup is retained.")
        }
    }
}
