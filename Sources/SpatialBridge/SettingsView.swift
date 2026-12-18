import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @ObservedObject var preferences: AppPreferences

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Toggle("Открывать Spatial Bridge при входе в систему", isOn: Binding(
                get: { preferences.loginRequested }, set: preferences.setLoginRequested
            ))
            .toggleStyle(.checkbox)
            .disabled(preferences.updatingLoginItem)
            if preferences.loginStatus == .requiresApproval {
                Text("Для автозапуска разрешите Spatial Bridge в объектах входа macOS.")
                    .font(.callout)
                Button("Открыть объекты входа…") { SMAppService.openSystemSettingsLoginItems() }
            }
            if let error = preferences.loginError {
                Text(error).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Divider()
            Picker("Режим при запуске", selection: Binding(
                get: { preferences.launchPresentation }, set: preferences.setLaunchPresentation
            )) {
                Text("В окне").tag(LaunchPresentation.window)
                Text("В фоне").tag(LaunchPresentation.background)
            }
            .pickerStyle(.segmented)
            Text("Этот режим применяется при следующем запуске приложения.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
        .frame(width: 445, alignment: .leading)
    }
}
