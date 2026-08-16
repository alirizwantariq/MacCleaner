import SwiftUI

struct SettingsView: View {
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section {
                Toggle("Ask before removing anything", isOn: $settings.requireConfirmation)
                Text("The confirmation sheet lists what is going to the Trash and what is going away for good. Leaving this on is strongly recommended.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } header: {
                Text("Safety")
            }

            Section {
                Picker("List files larger than", selection: $settings.largeFileThresholdMB) {
                    Text("100 MB").tag(100)
                    Text("250 MB").tag(250)
                    Text("500 MB").tag(500)
                    Text("1 GB").tag(1024)
                    Text("5 GB").tag(5120)
                }
                Text("Applies to the Large Files scan. A lower threshold finds more but takes longer.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } header: {
                Text("Scanning")
            }

            Section {
                Toggle("Show developer caches", isOn: $settings.showDeveloperTargets)
                Toggle("Hide locations with nothing to clean", isOn: $settings.hideEmptyTargets)
            } header: {
                Text("Display")
            }

            Section {
                LabeledContent("Full Disk Access") {
                    Button("Open System Settings…") {
                        SystemAccess.openFullDiskAccessSettings()
                    }
                }
                Text("Required to measure and clean system caches and logs. macOS will ask you to quit and reopen MacCleaner after granting it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } header: {
                Text("Permissions")
            }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 460)
    }
}

#Preview {
    SettingsView()
}
