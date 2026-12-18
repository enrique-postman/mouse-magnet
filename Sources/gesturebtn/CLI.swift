import Foundation
import GestureCore

let version = "0.1.0"

let usage = """
gesturebtn \(version): run actions from the Logitech MX Master gesture (thumb) button.

Usage:
  gesturebtn list [--all]                 List Logitech HID++ interfaces (--all: every Logitech HID interface)
  gesturebtn probe                        Find the mouse; print features, control table and gesture-button state
  gesturebtn monitor [--raw] [--gestures] Divert the button and print presses/releases (Ctrl-C restores it)
  gesturebtn run [--config PATH]          Daemon: divert the button and run the configured actions
  gesturebtn restore                      Undivert the gesture button and exit
  gesturebtn check-permissions [--request] Report Input Monitoring and Accessibility (--request: ask macOS)
  gesturebtn check-config [--config PATH] Validate a config file and print what it will do

Options:
  -v, --verbose   Debug logging, including every HID++ report in hex
  --raw           (monitor) Print every HID++ report in hex
  --gestures      (monitor) Divert with rawXY and classify tap/up/down/left/right on release
  --config PATH   Config file (default: ~/.config/gesturebtn/config.json)
  --request       (check-permissions) Show the macOS permission prompts
  -h, --help      Show this help
  --version       Print the version

Signals (run): SIGHUP reloads the config; SIGINT/SIGTERM restore the button and exit.
"""

struct Options {
    var command = "help"
    var verbose = false
    var raw = false
    var gestures = false
    var all = false
    var request = false
    var configPath: String?
}

@MainActor
enum CLI {
    static func main(_ args: [String]) {
        let options: Options
        do {
            options = try parse(args)
        } catch {
            FileHandle.standardError.write(Data("gesturebtn: \(error)\n\nRun 'gesturebtn --help' for usage.\n".utf8))
            exit(64)
        }
        if options.verbose {
            Log.level = .debug
            Log.traffic = true
        }

        switch options.command {
        case "help":
            print(usage)
            exit(0)
        case "version":
            print("gesturebtn \(version)")
            exit(0)
        case "list":
            exit(Commands.list(all: options.all))
        case "probe":
            runAsync { await Commands.probe() }
        case "restore":
            runAsync { await Commands.restore() }
        case "check-permissions":
            exit(Commands.checkPermissions(request: options.request))
        case "check-config":
            exit(Commands.checkConfig(path: options.configPath ?? Config.defaultPath))
        case "monitor":
            monitor(options)
        case "run":
            runDaemon(options)
        default:
            FileHandle.standardError.write(Data("gesturebtn: unknown command '\(options.command)'\n".utf8))
            exit(64)
        }
    }

    /// Runs an async command on the main actor, then exits with its status.
    static func runAsync(_ body: @escaping @MainActor () async -> Int32) {
        Task { @MainActor in
            let status = await body()
            exit(status)
        }
    }

    // MARK: monitor / run

    private static var controller: DeviceController?
    private static var signalSources: [DispatchSourceSignal] = []
    private static var terminating = false

    static func monitor(_ o: Options) {
        if o.raw { Log.traffic = true }
        let controller = DeviceController(config: Config(), actions: nil, forceGestures: o.gestures)
        self.controller = controller
        var presses = 0
        controller.onReady = { label in
            print("Ready: \(label). Press the gesture button\(o.gestures ? ", or hold it and swipe" : ""). Ctrl-C to stop.")
        }
        controller.onEdge = { edge, gesture in
            switch edge {
            case .pressed(let cid):
                presses += 1
                print("pressed  0x\(hex16(cid))  (#\(presses))")
            case .released(let cid):
                print("released 0x\(hex16(cid))" + (gesture.map { "  → \($0.rawValue)" } ?? ""))
            }
        }
        installSignalHandlers(onReload: nil)
        controller.start()
    }

    static func runDaemon(_ o: Options) {
        let path = o.configPath ?? Config.defaultPath
        let config: Config
        do {
            config = try Config.load(path: path)
        } catch ConfigError.fileNotFound(_) where o.configPath == nil {
            Log.warning("no config file at \(path); gesture button presses are logged but no actions run (start from support/config.example.json)")
            config = Config()
        } catch {
            Log.error("config: \(error)")
            exit(78) // EX_CONFIG
        }
        if !o.verbose { Log.level = config.logLevel }
        Log.info("gesturebtn \(version) starting (pid \(getpid()), config \(path))")
        for line in Commands.describe(config) { Log.info("  " + line) }
        if config.needsAccessibility && !Permissions.accessibilityTrusted(prompt: true) {
            Log.warning(Permissions.accessibilityHelp)
        }

        let controller = DeviceController(config: config, actions: ActionRunner())
        self.controller = controller
        installSignalHandlers(onReload: {
            do {
                let reloaded = try Config.load(path: path)
                if !o.verbose { Log.level = reloaded.logLevel }
                controller.apply(reloaded)
                if reloaded.needsAccessibility && !Permissions.accessibilityTrusted(prompt: false) {
                    Log.warning(Permissions.accessibilityHelp)
                }
            } catch {
                Log.error("config reload failed; keeping the previous config: \(error)")
            }
        })
        controller.start()
    }

    /// SIGINT/SIGTERM restore the button and exit; SIGHUP reloads. Restoring is
    /// capped at 2.5 s: an idle mouse can take over a second to answer.
    private static func installSignalHandlers(onReload: (@MainActor () -> Void)?) {
        var signals = [SIGINT, SIGTERM]
        if onReload != nil { signals.append(SIGHUP) }
        for sig in signals {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated {
                    if sig == SIGHUP { onReload?() } else { terminate() }
                }
            }
            source.resume()
            signalSources.append(source)
        }
    }

    private static func terminate() {
        if terminating { exit(130) } // second Ctrl-C: leave now
        terminating = true
        Log.info("shutting down")
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(2500)) { exit(0) }
        Task { @MainActor in
            await controller?.stop()
            exit(0)
        }
    }

    struct UsageError: Error, CustomStringConvertible {
        let description: String
    }

    static func parse(_ args: [String]) throws -> Options {
        var o = Options()
        var command: String?
        var i = 0
        while i < args.count {
            let a = args[i]
            switch a {
            case "-h", "--help", "help": command = "help"
            case "--version": command = "version"
            case "-v", "--verbose": o.verbose = true
            case "--raw": o.raw = true
            case "--gestures": o.gestures = true
            case "--all": o.all = true
            case "--request": o.request = true
            case "--config":
                i += 1
                guard i < args.count else { throw UsageError(description: "--config needs a path") }
                o.configPath = (args[i] as NSString).expandingTildeInPath
            default:
                if a.hasPrefix("-") { throw UsageError(description: "unknown option '\(a)'") }
                guard command == nil else { throw UsageError(description: "unexpected argument '\(a)'") }
                command = a
            }
            i += 1
        }
        o.command = command ?? "help"
        return o
    }
}
