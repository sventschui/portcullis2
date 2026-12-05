// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "PortcullisKit",
  defaultLocalization: "en",
  platforms: [.iOS(.v18), .macOS(.v15)],
  products: [
    .library(name: "PortcullisDevice", targets: ["PortcullisDevice"]),
    .library(name: "PortcullisAPI", targets: ["PortcullisAPI"]),
    .library(name: "PortcullisCore", targets: ["PortcullisCore"]),
    .library(name: "PortcullisMedia", targets: ["PortcullisMedia"]),
    .executable(name: "opaque-interop", targets: ["OpaqueInterop"]),
  ],
  dependencies: [
    .package(url: "https://github.com/apple/swift-openapi-generator", exact: "1.14.4"),
    .package(url: "https://github.com/apple/swift-openapi-runtime", exact: "1.13.4"),
    .package(url: "https://github.com/apple/swift-http-types", exact: "1.8.0"),
    .package(url: "https://github.com/pointfreeco/swift-dependencies", exact: "1.17.2"),
    .package(url: "https://github.com/kean/Nuke", exact: "13.2.3"),
    .package(url: "https://github.com/pointfreeco/swift-clocks", from: "1.0.0"),
    .package(url: "https://github.com/pointfreeco/swift-concurrency-extras", from: "1.0.0"),
    .package(url: "https://github.com/SimplyDanny/SwiftLintPlugins", exact: "0.65.1"),
  ],
  targets: [
    // libsodium for libopaque: a static xcframework from swift-sodium (see Sources/COpaque/opaque/PROVENANCE.md).
    .binaryTarget(name: "Clibsodium", path: "Vendor/Clibsodium.xcframework"),
    .target(
      name: "COpaque",
      dependencies: ["Clibsodium"],
      exclude: ["opaque/LICENSE.libopaque", "opaque/LICENSE.liboprf", "opaque/PROVENANCE.md"],
      cSettings: [
        .headerSearchPath("opaque"),
        // The headers are the same in every slice; the macOS slice is just a stable path.
        .headerSearchPath("../../Vendor/Clibsodium.xcframework/macos-arm64_arm64e_x86_64/Headers/Clibsodium"),
        .define("HAVE_SODIUM_HKDF", to: "1"),
        // The vendored sources stay unmodified (see ASSETS.md): silence the two upstream idioms
        // clang flags, `__bounds` (`__element_count__`) and `const size_t` array lengths.
        .unsafeFlags(["-Wno-unknown-attributes", "-Wno-gnu-folding-constant"]),
      ]
    ),
    // BLE setup, the Noise channel, Keychain trust, pinned-CA sessions, the media proxy and OPAQUE.
    // Ported from the Expo module (`app/modules/portcullis-device/ios`) without the JS bridge.
    .target(
      name: "PortcullisDevice",
      dependencies: ["COpaque"],
      exclude: ["Vendor/Noise/LICENSE.md"],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .target(
      name: "PortcullisAPI",
      dependencies: [.product(name: "OpenAPIRuntime", package: "swift-openapi-runtime")],
      plugins: [.plugin(name: "OpenAPIGenerator", package: "swift-openapi-generator")]
    ),
    .target(
      name: "PortcullisCore",
      dependencies: [
        "PortcullisAPI",
        "PortcullisDevice",
        .product(name: "Dependencies", package: "swift-dependencies"),
        .product(name: "HTTPTypes", package: "swift-http-types"),
        .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
      ]
    ),
    // Images through Nuke with a pinned-trust data loader, AVPlayer sources and the live video stream.
    .target(
      name: "PortcullisMedia",
      dependencies: [
        "PortcullisCore",
        .product(name: "Nuke", package: "Nuke"),
        .product(name: "NukeUI", package: "Nuke"),
      ]
    ),
    .executableTarget(
      name: "OpaqueInterop",
      dependencies: ["PortcullisDevice"],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .testTarget(
      name: "PortcullisDeviceTests",
      dependencies: ["PortcullisDevice"],
      exclude: ["Fixtures"],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .testTarget(
      name: "PortcullisMediaTests",
      dependencies: [
        "PortcullisMedia",
        .product(name: "Clocks", package: "swift-clocks"),
      ],
      exclude: ["Fixtures"]
    ),
    .testTarget(
      name: "PortcullisCoreTests",
      dependencies: [
        "PortcullisCore",
        "PortcullisAPI",
        .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
        .product(name: "Clocks", package: "swift-clocks"),
        .product(name: "ConcurrencyExtras", package: "swift-concurrency-extras"),
      ]
    ),
  ]
)
