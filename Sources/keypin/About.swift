import AppKit
import SwiftUI

struct AboutView: View {
    @ObservedObject var model: UpdateViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 14) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().interpolation(.high)
                    .frame(width: 56, height: 56)
                    .shadow(color: .black.opacity(0.12), radius: 3, y: 2)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.text("app.name")).font(.title2.weight(.bold))
                    Text(versionLabel).font(.callout).textSelection(.enabled)
                        .accessibilityIdentifier("about-version")
                    Text(L10n.format("about.requirements", model.info.minimumSystemVersion, AppBuildInfo.architecture))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 6)

            SettingsGroup {
                SettingRow(symbol: model.state == .failed ? "exclamationmark.triangle" : "arrow.down.circle",
                           title: L10n.text("about.updates"), caption: status) {
                    if model.state == .ready {
                        Button(L10n.text(model.pendingUpdateVersion == nil ? "about.check" : "about.review"),
                               action: model.check)
                            .modifier(PanelActionStyle(prominent: model.pendingUpdateVersion != nil))
                            .disabled(!model.canCheckForUpdates)
                            .accessibilityIdentifier("check-updates")
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("update-result")
                if model.state == .ready {
                    InsetDivider()
                    SettingRow(symbol: "arrow.clockwise", title: L10n.text("about.automatic-checks")) {
                        Toggle(L10n.text("about.automatic-checks"), isOn: Binding(
                            get: { model.automaticallyChecksForUpdates }, set: model.setAutomaticallyChecksForUpdates))
                            .panelSwitch()
                            .accessibilityIdentifier("automatic-update-checks")
                    }
                    InsetDivider()
                    SettingRow(symbol: "square.and.arrow.down", title: L10n.text("about.automatic-downloads")) {
                        Toggle(L10n.text("about.automatic-downloads"), isOn: Binding(
                            get: { model.automaticallyDownloadsUpdates }, set: model.setAutomaticallyDownloadsUpdates))
                            .panelSwitch()
                            .accessibilityIdentifier("automatic-update-downloads")
                    }
                    .disabled(!model.automaticallyChecksForUpdates)
                    .foregroundStyle(model.automaticallyChecksForUpdates ? Color.primary : .secondary)
                }
            }
            if model.state == .ready {
                Text(L10n.text(model.automaticallyChecksForUpdates ? "about.automatic-help" : "about.automatic-off"))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var versionLabel: String {
        if let version = model.info.version, let build = model.info.build {
            return L10n.format("about.version", version, String(build))
        }
        return L10n.text("about.local-build")
    }

    private var status: String {
        switch model.state {
        case .unconfigured: return L10n.text("about.update.unconfigured")
        case .failed: return L10n.text("about.update.failed")
        case .ready:
            if let version = model.pendingUpdateVersion { return L10n.format("about.update.available", version) }
            return L10n.text("about.update.idle")
        }
    }
}
