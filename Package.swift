// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Tesseract",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "Tesseract", targets: ["TesseractApp"]),
    ],
    targets: [
        .target(
            name: "TesseractCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "Wallpaper",
            dependencies: ["TesseractCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "Lid",
            dependencies: ["TesseractCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "TesseractApp",
            dependencies: ["TesseractCore", "Wallpaper", "Lid"],
            path: "Sources/TesseractApp",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "TesseractCoreTests",
            dependencies: ["TesseractCore"],
            path: "Tests/TesseractCoreTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "LidTests",
            dependencies: ["Lid", "TesseractCore"],
            path: "Tests/LidTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
