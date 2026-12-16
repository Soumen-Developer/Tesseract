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
            name: "LidRender",
            dependencies: ["TesseractCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "Wallpaper",
            dependencies: ["TesseractCore", "LidRender"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "Lid",
            dependencies: ["TesseractCore", "LidRender"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "Island",
            dependencies: ["TesseractCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "TesseractApp",
            dependencies: ["TesseractCore", "LidRender", "Wallpaper", "Lid", "Island"],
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
            dependencies: ["Lid", "LidRender", "TesseractCore"],
            path: "Tests/LidTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "WallpaperTests",
            dependencies: ["Wallpaper", "LidRender", "TesseractCore"],
            path: "Tests/WallpaperTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "LidRenderTests",
            dependencies: ["LidRender", "TesseractCore"],
            path: "Tests/LidRenderTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "IslandTests",
            dependencies: ["Island", "TesseractCore"],
            path: "Tests/IslandTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
