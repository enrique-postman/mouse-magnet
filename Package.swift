// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "gesturebtn",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "gesturebtn", targets: ["gesturebtn"]),
        .executable(name: "gesturebtn-ui", targets: ["gesturebtn-ui"]),
    ],
    targets: [
        // Pure Swift: HID++ packets, session logic, 0x1B04 helpers, gesture
        // classifier and config. No IOKit/AppKit, so it can be tested anywhere.
        .target(name: "GestureCore"),

        // macOS executable: IOKit transport, device state machine, actions, CLI.
        .executableTarget(
            name: "gesturebtn",
            dependencies: ["GestureCore"],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ApplicationServices"),
            ]
        ),

        // SwiftUI editor for the config file. scripts/build-app.sh wraps it in an .app.
        .executableTarget(name: "gesturebtn-ui", dependencies: ["GestureCore"]),

        .testTarget(name: "GestureCoreTests", dependencies: ["GestureCore"]),
    ]
)
