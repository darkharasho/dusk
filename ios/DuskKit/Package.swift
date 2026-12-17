// swift-tools-version: 6.0
import PackageDescription

// DuskKit — the Swift side of Dusk on Apple platforms.
//
// Two targets: `CDuskFFI` carries nothing but the C header and a module map,
// and `DuskKit` is the Swift over it plus the Bonjour discovery that has no
// Rust side at all.
//
// # Linking
//
// For `swift build` / `swift test` on this Mac, the macOS static library is
// linked with `unsafeFlags` below. That is deliberately local-only: a package
// using `unsafeFlags` cannot be depended on as a versioned product, which is
// the right constraint here because this is how the round-trip is *tested*,
// not how an app ships.
//
// An actual iOS app links `ffi/build/DuskFFI.xcframework` as a framework in
// its Xcode target instead, and drops `CDuskFFI` for the XCFramework's own
// module. Build it with `src-tauri/ffi/build-xcframework.sh`.
//
// Before building: `cargo build -p dusk-ffi --release` from `src-tauri`.

let package = Package(
    name: "DuskKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "DuskKit", targets: ["DuskKit"])
    ],
    targets: [
        .target(name: "CDuskFFI"),
        .target(
            name: "DuskKit",
            dependencies: ["CDuskFFI"],
            linkerSettings: [
                .unsafeFlags([
                    "-L../../src-tauri/target/release",
                    "-ldusk_ffi",
                ])
            ]
        ),
        .testTarget(name: "DuskKitTests", dependencies: ["DuskKit"]),
    ]
)
