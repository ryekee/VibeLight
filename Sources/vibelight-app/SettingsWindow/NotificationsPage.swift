import SwiftUI
import VibeBrokerCore
import VibeBrokerNet

struct NotificationsPage: View {
    @ObservedObject var viewModel: AppViewModel
    @SwiftUI.State private var deviceKey: String = ""
    @SwiftUI.State private var testStatus: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader(title: "Push notifications (Bark)")
            SettingsBox {
                SettingsRow(
                    "Enable push",
                    description: "Send a phone push when a session needs you or finishes. Optional — off by default."
                ) {
                    Toggle("", isOn: Binding(
                        get: { viewModel.settings.pushEnabled },
                        set: { viewModel.settings.pushEnabled = $0 }
                    )).labelsHidden()
                }
                Divider().padding(.horizontal, 12)
                SettingsRow(
                    "Bark server URL",
                    description: "The public server, or your self-hosted Bark URL."
                ) {
                    TextField("https://api.day.app", text: Binding(
                        get: { viewModel.settings.barkServerURL },
                        set: { viewModel.settings.barkServerURL = $0 }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
                }
                Divider().padding(.horizontal, 12)
                SettingsRow(
                    "Device key",
                    description: "From the Bark iOS app. Stored on disk (~/.config/vibelight/bark_key)."
                ) {
                    SecureField("…", text: $deviceKey)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 240)
                        .onAppear { deviceKey = viewModel.settings.barkDeviceKey ?? "" }
                        .onChange(of: deviceKey) { newValue in viewModel.settings.barkDeviceKey = newValue }
                }
                Divider().padding(.horizontal, 12)
                SettingsRow(
                    "Send test notification",
                    description: testStatus.isEmpty
                        ? "Verify your server URL and device key."
                        : testStatus
                ) {
                    Button("Test") { Task { await sendTest() } }
                }
            }

            SettingsSectionHeader(title: "Notify me when")
            SettingsBox {
                SettingsRow("Agent is waiting on you", description: "WAITING_INPUT") {
                    Toggle("", isOn: Binding(
                        get: { viewModel.settings.notifyWaitingInput },
                        set: { viewModel.settings.notifyWaitingInput = $0 }
                    )).labelsHidden()
                }
                Divider().padding(.horizontal, 12)
                SettingsRow("Permission requested", description: "NEEDS_AUTH") {
                    Toggle("", isOn: Binding(
                        get: { viewModel.settings.notifyNeedsAuth },
                        set: { viewModel.settings.notifyNeedsAuth = $0 }
                    )).labelsHidden()
                }
                Divider().padding(.horizontal, 12)
                SettingsRow("Turn finished", description: "DONE") {
                    Toggle("", isOn: Binding(
                        get: { viewModel.settings.notifyDone },
                        set: { viewModel.settings.notifyDone = $0 }
                    )).labelsHidden()
                }
            }

            Text("Pause silences push too. Push still fires when you're away from home. Get the Bark app from the App Store. Note: the project name and any notification text are sent to your Bark server — when using the public server they transit a third party.")
                .font(.caption)
                .foregroundColor(.secondary)
                .padding(.top, 8)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func sendTest() async {
        // Test the value the user is currently typing (the live @State mirror),
        // not a re-read of the file store (whose write path is best-effort).
        let key = deviceKey.trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty, let url = URL(string: viewModel.settings.barkServerURL) else {
            testStatus = "✗ Server URL or device key missing"; return
        }
        let cfg = NotificationConfig(enabled: true, serverURL: url, deviceKey: key,
                                     triggerStates: viewModel.settings.pushTriggerStates)
        let notifier = BarkNotifier(config: cfg)
        switch await notifier.sendTest() {
        case .success:
            testStatus = "✓ Sent — check your phone"
        case .failure(.server(let code)):
            testStatus = "✗ Server returned \(code)"
        case .failure(.invalidConfig):
            testStatus = "✗ Invalid server URL or key"
        case .failure(.transport):
            testStatus = "✗ Could not reach the Bark server"
        }
    }
}
