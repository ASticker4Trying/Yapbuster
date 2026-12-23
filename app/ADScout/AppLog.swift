import Foundation

/// Fire-and-forget diagnostics to the bridge's applog
/// (2.2.1): playback and download events land in the
/// bridge log on the PC, where they can be read back
/// instead of guessed at after a crash report.
enum AppLog {
    static func post(_ message: String, store: ScoutStore?) {
        guard let store else { return }
        let client = store.client
        Task.detached {
            await client.postApplog("ADSCOUT " + message)
        }
    }
}
