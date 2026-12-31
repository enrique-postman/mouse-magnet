import AppKit
import GestureCore
import SwiftUI
import UniformTypeIdentifiers

/// Picks the action for one trigger, with the fields that action type has in the config.
struct ActionRow: View {
    let title: String
    @Binding var action: Action?

    private enum Kind: String, CaseIterable {
        case nothing = "Nothing"
        case openApp = "Open app"
        case keystroke = "Keystroke"
        case shell = "Shell command"
    }

    private var kind: Kind {
        switch action {
        case nil: return .nothing
        case .openApp: return .openApp
        case .keystroke: return .keystroke
        case .shell: return .shell
        }
    }

    private func select(_ new: Kind) {
        guard new != kind else { return }
        switch new {
        case .nothing: action = nil
        case .openApp: action = .openApp(name: "", bundleID: nil)
        case .keystroke: action = .keystroke(key: "", keyCode: 0, modifiers: [])
        case .shell: action = .shell(command: "")
        }
    }

    var body: some View {
        VStack(alignment: .leading) {
            Picker(title, selection: Binding { kind } set: { select($0) }) {
                ForEach(Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            switch action {
            case nil:
                EmptyView()
            case .shell(let command):
                TextField("Command", text: Binding { command } set: { action = .shell(command: $0) },
                          prompt: Text("Command, run with zsh"))
                    .labelsHidden()
                    .fontDesign(.monospaced)
            case .openApp(let name, let bundleID):
                AppFields(name: name, bundleID: bundleID) { action = .openApp(name: $0, bundleID: $1) }
            case .keystroke(let key, let keyCode, let modifiers):
                KeystrokeFields(key: key, keyCode: keyCode, modifiers: modifiers) {
                    action = .keystroke(key: $0, keyCode: $1, modifiers: $2)
                }
            }
        }
        .textFieldStyle(.roundedBorder)
    }
}

/// An app, by name or by bundle ID (the config takes exactly one).
private struct AppFields: View {
    let name: String?
    let bundleID: String?
    let update: (_ name: String?, _ bundleID: String?) -> Void

    private var byBundleID: Bool { bundleID != nil }

    var body: some View {
        HStack {
            Picker("Identify app by", selection: Binding { byBundleID } set: { useID in
                if useID != byBundleID { useID ? update(nil, "") : update("", nil) }
            }) {
                Text("Name").tag(false)
                Text("Bundle ID").tag(true)
            }
            .labelsHidden()
            .fixedSize()
            TextField("App", text: Binding { bundleID ?? name ?? "" } set: { set($0) },
                      prompt: Text(byBundleID ? "com.apple.Safari" : "Safari"))
                .labelsHidden()
            Button("Choose…", action: choose)
        }
    }

    private func set(_ text: String) {
        byBundleID ? update(nil, text) : update(text, nil)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if byBundleID, let id = Bundle(url: url)?.bundleIdentifier {
            update(nil, id)
        } else {
            update(url.deletingPathExtension().lastPathComponent, nil)
        }
    }
}

private struct KeystrokeFields: View {
    let key: String
    let keyCode: UInt16
    let modifiers: [Modifier]
    let update: (_ key: String, _ keyCode: UInt16, _ modifiers: [Modifier]) -> Void

    var body: some View {
        HStack {
            ForEach(Modifier.allCases, id: \.self) { modifier in
                Toggle(modifier.rawValue, isOn: Binding { modifiers.contains(modifier) } set: { on in
                    let others = modifiers.filter { $0 != modifier }
                    update(key, keyCode, on ? others + [modifier] : others)
                })
                .toggleStyle(.button)
            }
            // Selecting by key code finds the menu entry for aliases such as "esc".
            Picker("Key", selection: Binding<UInt16?> { key.isEmpty ? nil : keyCode } set: { code in
                guard let code, let name = Self.names[code] else { return }
                update(name, code, modifiers)
            }) {
                if key.isEmpty { Text("Choose a key").tag(UInt16?.none) }
                ForEach(KeyCodes.menu, id: \.title) { group in
                    Section(group.title) {
                        ForEach(group.keys, id: \.self) { Text($0).tag(KeyCodes.code(for: $0)) }
                    }
                }
            }
            .labelsHidden()
        }
    }

    private static let names: [UInt16: String] = {
        let keys = KeyCodes.menu.flatMap(\.keys)
        return Dictionary(uniqueKeysWithValues: keys.compactMap { key in KeyCodes.code(for: key).map { ($0, key) } })
    }()
}
