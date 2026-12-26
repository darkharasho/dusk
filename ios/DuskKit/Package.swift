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
// The `DuskKit` target does NOT link the Rust library, on purpose. Whoever
// embeds it does:
//
// - `swift test` here links the macOS static library, through the test
//   target's `unsafeFlags` below. Build it first with
//   `cargo build -p dusk-ffi --release` from `src-tauri`.
// - The iOS app links `ffi/build/DuskFFI.xcframework`, built by
//   `src-tauri/ffi/build-xcframework.sh`.
//
// Keeping the flags off the library target is what lets the iOS app depend
// on this package at all: a target carrying `-L../../src-tauri/target/release`
// would send an iOS build looking for a macOS library that is not there, and
// `unsafeFlags` on a product bars it from being depended on as a versioned
// one. The symbols are undefined at this layer and resolved at link time,
// which is exactly what a C ABI is for.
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
        .target(name: "DuskKit", dependencies: ["CDuskFFI"]),
        .testTarget(
            name: "DuskKitTests",
            dependencies: ["DuskKit"],
            linkerSettings: [
                .unsafeFlags([
                    "-L../../src-tauri/target/release",
                    "-ldusk_ffi",
                ])
            ]
        ),
    ]
)
