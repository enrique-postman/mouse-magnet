import AppKit
import GestureCore
import SwiftUI

@main
struct MouseMagnetApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    // The window is made in AppDelegate, because a SwiftUI window can't ask about
    // unsaved changes before it closes. This scene only provides the menus.
    var body: some Scene {
        Settings { EmptyView() }
            .commands {
                CommandGroup(replacing: .appSettings) {}
                CommandGroup(replacing: .newItem) {}
                CommandGroup(replacing: .saveItem) {
                    Button("Close") { NSApp.keyWindow?.performClose(nil) }.keyboardShortcut("w")
                    // Always enabled: SwiftUI doesn't reliably refresh a disabled menu
                    // item, and Command-S would then do nothing.
                    Button("Save") { if delegate.editor.hasChanges { delegate.editor.save() } }.keyboardShortcut("s")
                }
                CommandGroup(replacing: .help) {}
            }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let editor = ConfigEditor(path: AppDelegate.configPath)
    private var window: NSWindow?

    /// `--config PATH`, as in the gesturebtn command.
    private static var configPath: String {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--config"), i + 1 < args.count else { return Config.defaultPath }
        return URL(fileURLWithPath: (args[i + 1] as NSString).expandingTildeInPath).path
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        let content = NSHostingController(rootView: ContentView(editor: editor))
        content.sizingOptions = .minSize
        let window = NSWindow(contentViewController: content)
        window.title = "Mouse Magnet"
        window.subtitle = (editor.path as NSString).abbreviatingWithTildeInPath
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 520, height: 560))
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
        NSApp.activate()
    }

    /// Pick up edits made by hand while another app was in front.
    func applicationDidBecomeActive(_ notification: Notification) {
        if !editor.hasChanges { editor.reload() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        confirmLosingChanges() ? .terminateNow : .terminateCancel
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { confirmLosingChanges() }

    /// False: stay open.
    private func confirmLosingChanges() -> Bool {
        guard editor.hasChanges else { return true }
        let alert = NSAlert()
        alert.messageText = "Save your changes?"
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don't Save")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return editor.save()
        case .alertThirdButtonReturn:
            editor.revert() // so quitting after the window closes doesn't ask again
            return true
        default: return false
        }
    }
}
