import Foundation
import GestureCore

setvbuf(stdout, nil, _IOLBF, 0)

MainActor.assumeIsolated {
    CLI.main(Array(CommandLine.arguments.dropFirst()))
}
// Async commands schedule work on the main actor and call exit() when done.
CFRunLoopRun()
