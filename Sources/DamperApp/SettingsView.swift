import AppKit
import DamperCore
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "General"
    case helper = "Helper & CLI"

    var id: String { rawValue }
}

struct SettingsView: View {
    @Bindable var model: DamperMonitorModel
    let initialTab: SettingsTab
    let onSettingsChanged: () -> Void

    @State private var selectedTab: SettingsTab
    @State private var newIgnoredApp: String = ""
    @State private var copiedMCPCommand: Bool = false
    private let quickIgnoreSuggestions = ["DaVinci Resolve", "Xcode", "Final Cut Pro", "Blender", "Ollama"]

    init(
        model: DamperMonitorModel,
        initialTab: SettingsTab = .general,
        onSettingsChanged: @escaping () -> Void
    ) {
        self.model = model
        self.initialTab = initialTab
        self.onSettingsChanged = onSettingsChanged
        self._selectedTab = State(initialValue: initialTab)
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            generalTab
                .tabItem {
                    Label("General", systemImage: "gearshape")
                }
                .tag(SettingsTab.general)

            helperAndCLITab
                .tabItem {
                    Label("Helper & CLI", systemImage: "wrench.and.screwdriver")
                }
                .tag(SettingsTab.helper)
        }
        // The tab strip sat right against the title bar.
        .padding(.top, 10)
        .frame(width: 520, height: 635)
        .onAppear {
            model.refreshHelperStatus()
        }
    }

    // MARK: - Tab 1: General & Alerts

    private var generalTab: some View {
        @Bindable var settings = model.settings

        return Form {
            Section("General") {
                Toggle("Open Damper at login", isOn: Binding(
                    get: { settings.openAtLogin },
                    set: { settings.setOpenAtLogin($0) }
                ))
                if let err = settings.openAtLoginError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                Picker("Menu bar readout", selection: $settings.menuBarStyle) {
                    ForEach(MenuBarDisplayStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                .onChange(of: settings.menuBarStyle) { _, _ in onSettingsChanged() }

                Picker("Background sampling", selection: $settings.backgroundIntervalSeconds) {
                    Text("Every 3 seconds").tag(3.0)
                    Text("Every 5 seconds (recommended)").tag(5.0)
                    Text("Every 10 seconds (ultra-light)").tag(10.0)
                }
                .onChange(of: settings.backgroundIntervalSeconds) { _, _ in onSettingsChanged() }
            }

            Section("Alerts") {
                Toggle("Notify on high drain while on battery", isOn: $settings.alertsEnabled)
                    .onChange(of: settings.alertsEnabled) { _, _ in onSettingsChanged() }

                Toggle("Notify when memory runs short", isOn: $settings.memoryPressureAlertsEnabled)
                    .onChange(of: settings.memoryPressureAlertsEnabled) { _, _ in onSettingsChanged() }

                HStack {
                    Text("Warning threshold")
                    Spacer()
                    Slider(value: $settings.batteryAlertWatts, in: 10...35, step: 1)
                        .frame(width: 150)
                        .onChange(of: settings.batteryAlertWatts) { _, _ in onSettingsChanged() }
                    Text("\(Int(settings.batteryAlertWatts)) W")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 38, alignment: .trailing)
                }

                HStack {
                    Text("High-drain highlight")
                    Spacer()
                    Slider(value: $settings.highAlertWatts, in: 18...55, step: 1)
                        .frame(width: 150)
                        .onChange(of: settings.highAlertWatts) { _, _ in onSettingsChanged() }
                    Text("\(Int(settings.highAlertWatts)) W")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 38, alignment: .trailing)
                }

                Picker("Sustained before alert", selection: $settings.sustainedSeconds) {
                    Text("15 seconds").tag(15.0)
                    Text("30 seconds").tag(30.0)
                    Text("60 seconds").tag(60.0)
                }
                .onChange(of: settings.sustainedSeconds) { _, _ in onSettingsChanged() }
            }

            Section("Apps That Never Alert") {
                HStack(spacing: 8) {
                    TextField("", text: $newIgnoredApp, prompt: Text("App name (e.g. DaVinci Resolve)"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            settings.addIgnoredApp(newIgnoredApp)
                            newIgnoredApp = ""
                            onSettingsChanged()
                        }
                    Button("Add") {
                        settings.addIgnoredApp(newIgnoredApp)
                        newIgnoredApp = ""
                        onSettingsChanged()
                    }
                    .disabled(newIgnoredApp.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                let unusedSuggestions = quickIgnoreSuggestions.filter { !settings.isIgnored($0) }
                if !unusedSuggestions.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(unusedSuggestions, id: \.self) { name in
                            Button("+ \(name)") {
                                settings.addIgnoredApp(name)
                                onSettingsChanged()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        Spacer(minLength: 0)
                    }
                }

                if settings.ignoredApps.isEmpty {
                    Text("None yet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(settings.ignoredApps, id: \.self) { app in
                        HStack {
                            Text(app)
                            Spacer()
                            Button {
                                settings.removeIgnoredApp(app)
                                onSettingsChanged()
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollIndicators(.never)
    }

    // MARK: - Tab 2: Privileged Helper & CLI / MCP

    private var helperAndCLITab: some View {
        Form {
            Section("System Helper (Optional)") {
                Toggle(isOn: Binding(
                    get: { model.helperStatus == .enabled || model.helperStatus == .requiresApproval },
                    set: { model.setHelperEnabled($0) }
                )) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 7) {
                            Text("Use the system helper")
                                .font(.body.weight(.medium))
                            helperStatusBadge
                        }
                        Text("Runs with administrator rights. Adds wakeups and full memory for system processes, and can restart the two services below. macOS asks you to approve it.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(model.helperStatus == .notFound)

                if model.helperStatus == .requiresApproval {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("Approve Damper in System Settings → Login Items & Extensions.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Button("Open Login Items…") {
                            model.openLoginItemsSettings()
                        }
                        .controlSize(.small)
                        Button {
                            model.refreshHelperStatus()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .controlSize(.small)
                        .help("Re-check approval status")
                    }
                }

                if let err = model.helperError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                if model.helperStatus != .enabled {
                    Text("Damper works without it, with no password and nothing extra running.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Restart a System Service") {
                ForEach(DamperHelperConstants.allowedServices) { svc in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(svc.displayName)
                                .font(.system(size: 12.5, weight: .medium))
                            Text(svc.summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 8)
                        let busy = model.restartingServiceID == svc.id
                        Button(busy ? "Restarting…" : "Restart") {
                            model.restartSafeService(id: svc.id)
                        }
                        .controlSize(.small)
                        .disabled(model.helperStatus != .enabled || model.restartingServiceID != nil)
                    }
                }
            }

            Section("Command Line & Agents") {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("MCP server for AI agents")
                            .font(.body.weight(.medium))
                        Text("/Applications/Damper.app/Contents/Helpers/damper mcp")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    Spacer(minLength: 8)
                    Button(copiedMCPCommand ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(
                            "/Applications/Damper.app/Contents/Helpers/damper mcp",
                            forType: .string
                        )
                        copiedMCPCommand = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                            copiedMCPCommand = false
                        }
                    }
                    .controlSize(.small)
                }
            }
        }
        .formStyle(.grouped)
        .scrollIndicators(.never)
    }

    private var helperStatusBadge: some View {
        let color: Color
        switch model.helperStatus {
        case .enabled: color = .green
        case .requiresApproval: color = .orange
        case .notRegistered, .notFound: color = .secondary
        }
        return Text(model.helperStatus.label)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundStyle(color)
            .fixedSize()
    }
}
