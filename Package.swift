// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "piper-objc",
    platforms: [
        .iOS(.v13),
        .macOS(.v10_15)
    ],
    products: [
        .library(
            name: "piper-objc",
            targets: [
                "piper-objc"
            ]),
        .library(name: "piper-player",
                 targets: [
                    "piper-player"
                 ]),
        .executable(name: "piper-cli", targets: ["piper-cli"])
    ],
    dependencies: [
        // Upper bound is 0.1.27-exclusive: 0.1.24 removed `openjtalk_dict_dir`
        // from `piper_create_options`, which piper-objc still uses; 0.1.25
        // restored it (it includes the OHF-Voice/piper1-gpl#352 merge).
        // 0.1.26 only re-hosts the onnxruntime binary as our own release
        // asset (URL + checksum); piper1-gpl is unchanged at 304d5dac.
        .package(url: "https://github.com/piper-tts-apps/piper1-gpl-spm.git",
                 "0.1.22"..<"0.1.27"),
        .package(url: "https://github.com/piper-tts-apps/espeak-ng-spm.git",
                 from: "2026.09.11")
    ],
    targets: [
        .target(
            name: "piper-objc",
            dependencies: [
                .product(name: "piper1-gpl", package: "piper1-gpl-spm"),
                .product(name: "espeak-ng-data", package: "espeak-ng-spm"),
                .target(name: "piper-utils")
            ],
            path: "Sources/piper-objc",
            cxxSettings: [
                .headerSearchPath("utils"),
                .unsafeFlags(["-fmodules", "-fcxx-modules"])
            ]
        ),
        .target(name: "piper-utils"),
        .target(
            name: "piper-player",
            dependencies: [
                .target(name: "piper-objc")
            ]
        ),
        .executableTarget(
            name: "piper-cli",
            dependencies: [
                .target(name: "piper-objc")
            ],
            path: "Sources/piper-cli"
        ),
        .testTarget(
            name: "piper-objc-tests",
            dependencies: [
                .target(name: "piper-utils"),
                .target(name: "piper-objc")
            ]
        )
    ],
    cxxLanguageStandard: .cxx17
)
