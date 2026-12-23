import SwiftUI
import ZIPFoundation

/// One in-flight (or failed) Audio Vault download to
/// this iPhone, shown as a live row in the Library.
struct ActivePhoneDownload: Identifiable {
    var id = UUID()
    var title: String
    var label: String
    var percent: Int = 0
    var state: String = "downloading" // downloading | unpacking | failed
    var error: String?

    var displayTitle: String {
        label.isEmpty ? title : "\(title) — \(label)"
    }
}

/// Owns downloads to this iPhone (2.5). Until now the
/// vault browser page owned them, so leaving the page
/// risked the download; now the browser hands the job
/// here and closes, and the download finishes in the
/// background — the Library shows its progress, and an
/// announcement (plus a soft haptic) lands when it's in.
@MainActor
final class VaultDownloadCenter: ObservableObject {
    @Published var active: [ActivePhoneDownload] = []
    private var downloaders: [UUID: VaultPhoneDownloader] = [:]

    func start(url: URL, cookie: String, context: VaultContext, store: ScoutStore) {
        let entry = ActivePhoneDownload(title: context.title, label: context.label)
        active.append(entry)
        let id = entry.id
        Announce.post("Downloading \(context.title) to this iPhone.")
        AppLog.post("phone download start: \(context.title)", store: store)
        Task {
            let dl = VaultPhoneDownloader()
            downloaders[id] = dl
            defer { downloaders[id] = nil }
            do {
                let file = try await dl.download(url: url, cookie: cookie) { fraction in
                    Task { @MainActor in
                        if let ix = self.active.firstIndex(where: { $0.id == id }) {
                            self.active[ix].percent = Int(fraction * 100)
                        }
                    }
                }
                if let ix = active.firstIndex(where: { $0.id == id }) {
                    active[ix].state = "unpacking"
                }
                let item = try VaultUnpack.unpack(file: file, context: context)
                store.addVaultLocalItem(item)
                active.removeAll { $0.id == id }
                Announce.post("Downloaded. \(item.episodes.count) \(item.episodes.count == 1 ? "episode" : "episodes") of \(context.title) saved on this iPhone.")
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                AppLog.post("phone download ok: \(context.title) \(item.episodes.count) episodes", store: store)
            } catch {
                if let ix = active.firstIndex(where: { $0.id == id }) {
                    active[ix].state = "failed"
                    active[ix].error = error.localizedDescription
                }
                Announce.post("The download of \(context.title) didn't finish.")
                AppLog.post("phone download failed: \(error.localizedDescription)", store: store)
            }
        }
    }

    func dismiss(_ entry: ActivePhoneDownload) {
        active.removeAll { $0.id == entry.id }
    }
}

/// Turns a downloaded vault file into a registered
/// local item: ZIPs unpack (audio entries only,
/// flattened, in episode order); a bare audio file
/// becomes a one-episode item. Moved out of the vault
/// browser in 2.5 — the download center uses it now.
enum VaultUnpack {
    static func unpack(file: URL, context: VaultContext) throws -> VaultLocalItem {
        let id = "L" + String(Int(Date().timeIntervalSince1970), radix: 36)
        let dir = ScoutStore.vaultDownloadsDir().appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let head = (try? FileHandle(forReadingFrom: file))?.readData(ofLength: 4) ?? Data()
        let isZip = head.count == 4 && head[0] == 0x50 && head[1] == 0x4b && head[2] == 0x03 && head[3] == 0x04
        var episodes: [VaultLocalEpisode] = []
        if isZip {
            let archive = try Archive(url: file, accessMode: .read)
            let audioExts: Set<String> = ["mp3", "m4a", "aac", "ogg", "oga", "flac", "wav", "opus"]
            var names: [String] = []
            for entry in archive where entry.type == .file {
                let base = (entry.path as NSString).lastPathComponent
                let ext = (base as NSString).pathExtension.lowercased()
                guard audioExts.contains(ext), !names.contains(base) else { continue }
                _ = try archive.extract(entry, to: dir.appendingPathComponent(base))
                names.append(base)
            }
            names.sort { a, b in
                let ka = a.components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap { Int($0) }
                let kb = b.components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap { Int($0) }
                for i in 0..<max(ka.count, kb.count) {
                    let d = (i < ka.count ? ka[i] : 0) - (i < kb.count ? kb[i] : 0)
                    if d != 0 { return d < 0 }
                }
                return a.localizedCaseInsensitiveCompare(b) == .orderedAscending
            }
            episodes = names.map {
                VaultLocalEpisode(name: ($0 as NSString).deletingPathExtension, file: $0)
            }
            if episodes.isEmpty {
                throw NSError(domain: "VaultBrowser", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "The ZIP held no audio files."])
            }
        } else {
            var name = file.lastPathComponent
            if name.isEmpty { name = "episode.mp3" }
            let dest = dir.appendingPathComponent(name)
            try FileManager.default.moveItem(at: file, to: dest)
            episodes = [VaultLocalEpisode(name: (name as NSString).deletingPathExtension, file: name)]
        }
        return VaultLocalItem(
            id: id, title: context.title, type: context.type,
            season: context.season, label: context.label,
            tmdbId: context.tmdbId, addedAt: Date().timeIntervalSince1970,
            episodes: episodes
        )
    }
}
