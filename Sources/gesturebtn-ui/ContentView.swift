import AppKit
import GestureCore
import SwiftUI

struct ContentView: View {
    @ObservedObject var editor: ConfigEditor

    var body: some View {
        VStack(spacing: 0) {
            if let error = editor.loadError {
                unusable(error)
            } else {
                form
                Divider()
                footer
            }
        }
        .frame(minWidth: 460, minHeight: 360)
    }

    private var form: some View {
        Form {
            Section {
                Picker("Gesture button", selection: $editor.draft.gestures.enabled) {
                    Text("Press and release").tag(false)
                    Text("Hold and swipe").tag(true)
                }
            } footer: {
                if editor.draft.gestures.enabled {
                    Text("The cursor stays still while the button is held.")
                }
            }

            Section {
                if editor.draft.gestures.enabled {
                    ActionRow(title: "Tap", action: $editor.draft.gestures.actions[.tap])
                    ActionRow(title: "Swipe up", action: $editor.draft.gestures.actions[.up])
                    ActionRow(title: "Swipe down", action: $editor.draft.gestures.actions[.down])
                    ActionRow(title: "Swipe left", action: $editor.draft.gestures.actions[.left])
                    ActionRow(title: "Swipe right", action: $editor.draft.gestures.actions[.right])
                    NumberRow(title: "Swipe threshold", caption: "Movement below this counts as a tap.",
                              value: $editor.draft.gestures.threshold)
                } else {
                    ActionRow(title: "On press", action: $editor.draft.gestureButton.onPress)
                    ActionRow(title: "On release", action: $editor.draft.gestureButton.onRelease)
                }
            } header: {
                Text("Actions")
            } footer: {
                if editor.draft.needsAccessibility {
                    Text("Keystrokes need gesturebtn to be allowed under System Settings → Privacy & Security → Accessibility.")
                }
            }

            Section("Background agent") {
                NumberRow(title: "Watchdog interval (seconds)", caption: "10 to 86400, or 0 to turn it off.",
                          value: $editor.draft.watchdogSeconds)
                Picker("Log level", selection: $editor.draft.logLevel) {
                    ForEach(LogLevel.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var footer: some View {
        HStack {
            switch editor.status {
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            case .saved(let message) where !editor.hasChanges:
                Text(message).foregroundStyle(.secondary)
            default:
                EmptyView()
            }
            Spacer()
            Button("Revert") { editor.revert() }.disabled(!editor.hasChanges)
            Button("Save") { editor.save() }
                .buttonStyle(.borderedProminent)
                .disabled(!editor.hasChanges)
        }
        .font(.callout)
        .padding()
    }

    private func unusable(_ error: String) -> some View {
        ContentUnavailableView {
            Label("Can't use this config file", systemImage: "exclamationmark.triangle")
        } description: {
            Text(error).textSelection(.enabled)
        } actions: {
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: editor.path)])
            }
            Button("Try Again") { editor.reload() }
        }
    }
}

/// An integer field that updates as you type and shows the real value once you leave it.
struct NumberRow: View {
    let title: String
    let caption: String
    @Binding var value: Int
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        LabeledContent {
            TextField(title, text: $text)
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .frame(width: 80)
                .focused($focused)
        } label: {
            Text(title)
            Text(caption)
        }
        .onChange(of: text) { if let number = Int(text) { value = number } }
        .onChange(of: value, initial: true) { if Int(text) != value { text = String(value) } }
        .onChange(of: focused) { if !focused { text = String(value) } }
    }
}
