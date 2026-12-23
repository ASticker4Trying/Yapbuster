import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var store: ScoutStore
    @State private var isTesting = false
    @State private var testResult: String?
    @State private var showImporter = false
    @State private var importResult: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    // Saved on submit or when leaving the
                    // screen (C7) — not on every keystroke.
                    TextField("Bridge address", text: $store.bridgeURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .keyboardType(.URL)
                        .accessibilityLabel("Bridge address")
                        .onSubmit { store.save() }
                    TextField("Bridge key", text: $store.bridgeKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .accessibilityLabel("Bridge key")
                        .onSubmit { store.save() }
                    Button {
                        Task { await testConnection() }
                    } label: {
                        if isTesting {
                            HStack {
                                ProgressView()
                                Text("Testing…")
                            }
                        } else {
                            Text("Test connection")
                        }
                    }
                    .disabled(isTesting)
                    .accessibilityLabel("Test the bridge connection")
                    if let testResult = testResult {
                        Text(testResult)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(testResult)
                    }
                } header: {
                    Text("PC bridge")
                } footer: {
                    Text("Yapbuster asks your bridge about each title. The computer running your bridge needs to be on and reachable at this address.")
                }

                Section {
                    Toggle("Check watchlist in background", isOn: $store.backgroundChecks)
                        .accessibilityLabel("Check watchlist in background")
                        .onChange(of: store.backgroundChecks) { _, isOn in
                            store.save()
                            if isOn {
                                BackgroundCheck.requestNotificationPermission()
                                BackgroundCheck.schedule()
                            } else {
                                BackgroundCheck.cancel()
                            }
                        }
                } header: {
                    Text("Alerts")
                } footer: {
                    Text("Best effort: iOS decides when background checks run, so news can arrive a while after it happens. There's no push server — the app checks when iOS lets it, and when you open it.")
                }

                Section {
                    ForEach(ServiceCatalog.all, id: \.self) { service in
                        Toggle(service, isOn: Binding(
                            get: { store.hasService(service) },
                            set: { store.setService(service, on: $0) }
                        ))
                        .accessibilityLabel("I have \(service)")
                    }
                } header: {
                    Text("My services")
                } footer: {
                    Text("Pick the streaming services you have. Title pages then put your services first in Best way to watch, ahead of free services, Audio Vault, and your Stremio.")
                }

                Section {
                    Picker("Region", selection: $store.region) {
                        ForEach(ScoutRegion.all) { region in
                            Text(region.name).tag(region.code)
                        }
                    }
                    .accessibilityLabel("Region for availability lists")
                    .onChange(of: store.region) { _, _ in store.save() }
                } header: {
                    Text("Region")
                } footer: {
                    Text("Title pages list where a title can be watched in this region, from TMDB. That list doesn't confirm audio description there — the audio description verdict always comes from the US listings.")
                }

                Section {
                    Picker("Default speed", selection: $store.defaultRate) {
                        ForEach([0.75, 1.0, 1.25, 1.5, 1.75, 2.0], id: \.self) { value in
                            Text(value == 1.0 ? "Normal (1×)" : String(format: "%g×", value)).tag(value)
                        }
                    }
                    .accessibilityLabel("Default playback speed")
                    .onChange(of: store.defaultRate) { _, _ in store.save() }
                    Picker("Skip length", selection: $store.skipSeconds) {
                        ForEach([10, 15, 30, 45, 60], id: \.self) { value in
                            Text("\(value) seconds").tag(value)
                        }
                    }
                    .accessibilityLabel("Skip length, seconds")
                    .onChange(of: store.skipSeconds) { _, _ in store.save() }
                    Picker("Between episodes", selection: $store.countdownSeconds) {
                        Text("Play next right away").tag(0)
                        ForEach([3, 5, 10], id: \.self) { value in
                            Text("\(value) second countdown").tag(value)
                        }
                    }
                    .accessibilityLabel("Between episodes")
                    .onChange(of: store.countdownSeconds) { _, _ in store.save() }
                } header: {
                    Text("Playback")
                } footer: {
                    Text("Default speed applies to titles that don't have a remembered speed of their own. Skip length drives the player buttons and your AirPods squeezes. The countdown is the beat between episodes when one finishes.")
                }

                Section {
                    ShareLink(item: store.dataFileURL) {
                        Text("Export my lists")
                    }
                    .accessibilityLabel("Export my lists as a file")
                    Button("Import lists from a file") { showImporter = true }
                        .accessibilityLabel("Import lists from a file")
                    if let importResult {
                        Text(importResult)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(importResult)
                    }
                    Text("Downloads saved on this iPhone use \(phoneStorageText).")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Your data")
                } footer: {
                    Text("Your watchlist, watched history, and progress live in one file on this iPhone. The app keeps an automatic backup of it and restores from that backup if the main file is ever damaged. Export a copy to keep somewhere else; importing a copy replaces what's here now.")
                }

                Section {
                    Text("Yapbuster 2.7.2 (build 24)")
                        .accessibilityLabel("Yapbuster version 2.7.2, build 24")
                } header: {
                    Text("About")
                }
            }
            .yapScreen()
            .navigationTitle("Settings")
            .onAppear { store.flushPendingSave() }
            .onDisappear { store.save() }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
                switch result {
                case .success(let url):
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    if let data = try? Data(contentsOf: url), store.importData(data) {
                        importResult = "Imported. Your lists now match the file."
                        Announce.post("Lists imported.")
                    } else {
                        importResult = "That file isn't a Yapbuster export."
                        Announce.post("That file isn't a Yapbuster export.")
                    }
                case .failure:
                    importResult = "Import cancelled."
                }
            }
        }
    }

    /// Total size of the phone's vault downloads,
    /// for the Your data section.
    private var phoneStorageText: String {
        let dir = ScoutStore.vaultDownloadsDir()
        var bytes: Int64 = 0
        if let enumerator = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let url as URL in enumerator {
                if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                    bytes += Int64(size)
                }
            }
        }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Pings the bridge's /health route with whatever is
    /// currently typed (saved first), and reports the
    /// result on screen and by announcement (C7).
    private func testConnection() async {
        store.save()
        isTesting = true
        let ok = await store.client.ping()
        let result = ok
            ? "Connected — the bridge answered."
            : "Couldn't reach the bridge. Check the address and key, and that the PC is on."
        testResult = result
        Announce.post(result)
        isTesting = false
    }
}
