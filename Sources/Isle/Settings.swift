import SwiftUI
import ServiceManagement

struct SettingsView: View {
    private var ha: HomeAssistant { Services.shared.home }
    @State private var url = Services.shared.home.baseURL
    @State private var token = ""
    @State private var search = ""
    @State private var login = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Section("Home Assistant") {
                TextField("URL", text: $url)
                SecureField("Long-lived access token", text: $token, prompt: Text(Keychain.get("ha.token").isEmpty ? "Paste token" : "Saved in Keychain"))
                HStack {
                    Text(ha.status).foregroundStyle(.secondary)
                    Spacer()
                    Button("Create token…") { if let u = URL(string: url + "/profile/security") { NSWorkspace.shared.open(u) } }
                    Button("Save & Connect") {
                        UserDefaults.standard.set(url.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")), forKey: "ha.url")
                        if !token.isEmpty { Keychain.set("ha.token", token.trimmingCharacters(in: .whitespacesAndNewlines)); token = "" }
                        ha.connect()
                    }
                }
            }
            Section("Pinned controls") {
                TextField("Search lights, scenes, scripts", text: $search)
                List(ha.catalog.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.id.localizedCaseInsensitiveContains(search) }) { e in
                    Toggle(isOn: Binding(get: { ha.favorites.contains(e.id) }, set: { ha.setFavorite(e.id, $0) })) {
                        Text(e.name) + Text("  \(e.id)").foregroundStyle(.secondary).font(.caption)
                    }
                }
                .frame(height: 180)
            }
            Section("General") {
                Toggle("Launch at login", isOn: $login).onChange(of: login) { _, on in
                    do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                    catch { login = SMAppService.mainApp.status == .enabled }
                }
                Toggle("Discord notifications", isOn: Binding(get: { Services.shared.discord.enabled }, set: { Services.shared.discord.enabled = $0 }))
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 600)
        .onAppear { ha.loadCatalog() }
        .onChange(of: ha.connected) { _, c in if c { ha.loadCatalog() } }
    }
}
