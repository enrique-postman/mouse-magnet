import Foundation
import GestureCore

/// The config file being edited: loads it, holds unsaved edits, writes them back.
@MainActor
final class ConfigEditor: ObservableObject {
    enum Status: Equatable {
        case saved(String)
        case failed(String)
    }

    static let agentLabel = "com.local.gesturebtn"

    let path: String
    @Published var draft = Config()
    @Published private(set) var saved = Config()
    /// Set when the file exists but can't be used. Editing is blocked, so it's never overwritten.
    @Published private(set) var loadError: String?
    @Published private(set) var status: Status?

    var hasChanges: Bool { draft != saved }

    init(path: String) {
        self.path = path
        reload()
    }

    /// Reads the file again, dropping unsaved edits.
    func reload() {
        do {
            saved = try Config.load(path: path)
            loadError = nil
        } catch ConfigError.fileNotFound {
            saved = Config()
            loadError = nil
        } catch {
            loadError = "\(error)"
        }
        draft = saved
    }

    func revert() {
        status = nil
        reload()
    }

    @discardableResult
    func save() -> Bool {
        do {
            // Write through a symlink (e.g. into a dotfiles repo) instead of replacing it.
            let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            let exists = FileManager.default.fileExists(atPath: url.path)
            let current = exists ? try Data(contentsOf: url) : nil
            let data = try Config.applyingChanges(from: saved, to: draft, onto: current)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch let error as ConfigError {
            status = .failed("Not saved. \(error)")
            return false
        } catch {
            status = .failed("Not saved. \(error.localizedDescription)")
            return false
        }
        reload()
        status = .saved(applyToRunningAgent())
        return true
    }

    /// The LaunchAgent only reads the default config, so leave it alone for any other file.
    private func applyToRunningAgent() -> String {
        guard path == Config.defaultPath else { return "Saved." }
        let launchctl = Process()
        launchctl.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        launchctl.arguments = ["kill", "HUP", "gui/\(getuid())/\(Self.agentLabel)"]
        launchctl.standardError = FileHandle.nullDevice
        do {
            try launchctl.run()
            launchctl.waitUntilExit()
            if launchctl.terminationStatus == 0 { return "Saved and applied." }
        } catch {}
        return "Saved. The gesturebtn background agent isn't running; changes apply when it starts."
    }
}
