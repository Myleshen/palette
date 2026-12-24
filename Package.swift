// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Palette",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Palette", targets: ["PaletteApp"]),
        // SwiftPM output paths are case-insensitive on default macOS volumes, so
        // a product literally named `palette` collides with `Palette` (shared
        // build intermediates and binary path). Ship/alias as `palette` later.
        .executable(name: "PaletteCLI", targets: ["PaletteCLI"]),
        .executable(name: "BitwardenPlugin", targets: ["BitwardenPlugin"]),
        .executable(name: "SnippetsPlugin", targets: ["SnippetsPlugin"]),
        .executable(name: "ThemePlugin", targets: ["ThemePlugin"]),
        .executable(name: "GitHubPlugin", targets: ["GitHubPlugin"]),
        .executable(name: "FilesPlugin", targets: ["FilesPlugin"]),
        .executable(name: "CapturePlugin", targets: ["CapturePlugin"]),
        .executable(name: "UtilsPlugin", targets: ["UtilsPlugin"]),
        .executable(name: "BrowserPlugin", targets: ["BrowserPlugin"]),
        .executable(name: "PDFPlugin", targets: ["PDFPlugin"]),
        .executable(name: "ImagePlugin", targets: ["ImagePlugin"]),
        .executable(name: "ArchivePlugin", targets: ["ArchivePlugin"]),
        .executable(name: "ChecksumPlugin", targets: ["ChecksumPlugin"]),
        .executable(name: "DedupePlugin", targets: ["DedupePlugin"]),
        .executable(name: "BatchRenamePlugin", targets: ["BatchRenamePlugin"]),
    ],
    dependencies: [
        .package(url: "https://github.com/LebJe/TOMLKit.git", from: "0.5.0"),
        .package(url: "https://github.com/jpsim/Yams.git", from: "6.2.2"),
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", from: "1.99.0"),
    ],
    targets: [
        .target(
            name: "PaletteCore",
            dependencies: [
                .product(name: "TOMLKit", package: "TOMLKit"),
                .product(name: "Yams", package: "Yams"),
            ]
        ),
        .target(
            name: "PalettePathEngine",
            dependencies: ["PaletteCore"],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .target(
            name: "PalettePlatform",
            dependencies: [
                "PaletteCore", "PalettePathEngine",
                .product(name: "TOMLKit", package: "TOMLKit"),
            ],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .target(
            name: "PalettePluginSDK",
            dependencies: ["PaletteCore"]
        ),
        .target(
            name: "BitwardenPluginCore",
            dependencies: ["PaletteCore", "PalettePluginSDK"]
        ),
        .executableTarget(
            name: "BitwardenPlugin",
            dependencies: ["PaletteCore", "PalettePluginSDK", "BitwardenPluginCore"]
        ),
        .target(
            name: "SnippetsPluginCore",
            dependencies: [
                "PaletteCore", "PalettePluginSDK",
                .product(name: "TOMLKit", package: "TOMLKit"),
            ]
        ),
        .executableTarget(
            name: "SnippetsPlugin",
            dependencies: ["PaletteCore", "PalettePluginSDK", "SnippetsPluginCore"]
        ),
        .target(
            name: "ThemePluginCore",
            dependencies: ["PaletteCore", "PalettePluginSDK"]
        ),
        .executableTarget(
            name: "ThemePlugin",
            dependencies: ["PaletteCore", "PalettePluginSDK", "ThemePluginCore"]
        ),
        .target(
            name: "GitHubPluginCore",
            dependencies: [
                "PaletteCore", "PalettePluginSDK",
                .product(name: "TOMLKit", package: "TOMLKit"),
            ]
        ),
        .executableTarget(
            name: "GitHubPlugin",
            dependencies: ["PaletteCore", "PalettePluginSDK", "GitHubPluginCore"]
        ),
        .target(
            name: "FilesPluginCore",
            dependencies: ["PaletteCore", "PalettePathEngine", "PalettePluginSDK"]
        ),
        .executableTarget(
            name: "FilesPlugin",
            dependencies: ["PaletteCore", "PalettePluginSDK", "FilesPluginCore"]
        ),
        .target(
            name: "CapturePluginCore",
            dependencies: ["PaletteCore", "PalettePluginSDK"]
        ),
        .executableTarget(
            name: "CapturePlugin",
            dependencies: ["PaletteCore", "PalettePluginSDK", "CapturePluginCore"]
        ),
        .target(
            name: "UtilsPluginCore",
            dependencies: ["PaletteCore", "PalettePluginSDK"]
        ),
        .executableTarget(
            name: "UtilsPlugin",
            dependencies: ["PaletteCore", "PalettePluginSDK", "UtilsPluginCore"]
        ),
        .target(
            name: "BrowserPluginCore",
            dependencies: ["PaletteCore", "PalettePluginSDK"],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "BrowserPlugin",
            dependencies: ["PaletteCore", "PalettePluginSDK", "BrowserPluginCore"]
        ),
        .target(
            name: "FileToolsCore",
            dependencies: ["PaletteCore", "PalettePluginSDK"]
        ),
        .target(
            name: "PDFPluginCore",
            dependencies: ["PaletteCore", "PalettePluginSDK", "FileToolsCore"]
        ),
        .executableTarget(
            name: "PDFPlugin",
            dependencies: ["PaletteCore", "PalettePluginSDK", "FileToolsCore", "PDFPluginCore"]
        ),
        .target(
            name: "ImagePluginCore",
            dependencies: ["PaletteCore", "PalettePluginSDK", "FileToolsCore"]
        ),
        .executableTarget(
            name: "ImagePlugin",
            dependencies: ["PaletteCore", "PalettePluginSDK", "FileToolsCore", "ImagePluginCore"]
        ),
        .target(
            name: "ArchivePluginCore",
            dependencies: ["PaletteCore", "PalettePluginSDK", "FileToolsCore"]
        ),
        .executableTarget(
            name: "ArchivePlugin",
            dependencies: ["PaletteCore", "PalettePluginSDK", "FileToolsCore", "ArchivePluginCore"]
        ),
        .target(
            name: "ChecksumPluginCore",
            dependencies: ["PaletteCore", "PalettePluginSDK", "FileToolsCore"]
        ),
        .executableTarget(
            name: "ChecksumPlugin",
            dependencies: ["PaletteCore", "PalettePluginSDK", "FileToolsCore", "ChecksumPluginCore"]
        ),
        .target(
            name: "DedupePluginCore",
            dependencies: ["PaletteCore", "PalettePluginSDK", "FileToolsCore"]
        ),
        .executableTarget(
            name: "DedupePlugin",
            dependencies: ["PaletteCore", "PalettePluginSDK", "FileToolsCore", "DedupePluginCore"]
        ),
        .target(
            name: "BatchRenamePluginCore",
            dependencies: ["PaletteCore", "PalettePluginSDK", "FileToolsCore"]
        ),
        .executableTarget(
            name: "BatchRenamePlugin",
            dependencies: ["PaletteCore", "PalettePluginSDK", "FileToolsCore", "BatchRenamePluginCore"]
        ),
        .target(
            name: "PaletteProviders",
            dependencies: [
                "PaletteCore", "PalettePlatform", "PalettePathEngine",
                .product(name: "TOMLKit", package: "TOMLKit"),
            ]
        ),
        .target(
            name: "PaletteRuntime",
            dependencies: [
                "PaletteCore", "PalettePlatform", "PaletteProviders",
                .product(name: "TOMLKit", package: "TOMLKit"),
            ],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        // Rewrites Resources/Themes/*.toml with the same contrast repair the
        // app applies at load time. Not shipped inside the app bundle.
        .executableTarget(
            name: "ThemeRepair",
            dependencies: [
                "PaletteCore",
                .product(name: "TOMLKit", package: "TOMLKit"),
            ]
        ),
        .executableTarget(
            name: "PaletteApp",
            dependencies: [
                "PaletteCore", "PalettePlatform", "PaletteProviders", "PaletteRuntime",
                .product(name: "SwiftTerm", package: "SwiftTerm"),
            ],
            // SwiftUI's VideoPlayer fails to demangle AVPlayerView unless the
            // framework is linked explicitly.
            linkerSettings: [.linkedFramework("AVKit")]
        ),
        // Headless CLI; must not link AppKit or the provider/runtime stacks.
        .executableTarget(
            name: "PaletteCLI",
            dependencies: ["PaletteCore"]
        ),
        .testTarget(
            name: "PaletteTests",
            dependencies: [
                "PaletteApp", "PaletteCore", "PalettePlatform", "PaletteProviders", "PaletteRuntime",
                "PalettePluginSDK", "BitwardenPluginCore",
                "SnippetsPluginCore", "ThemePluginCore", "GitHubPluginCore",
                "FilesPluginCore", "CapturePluginCore", "UtilsPluginCore", "BrowserPluginCore", "PalettePathEngine",
                "FileToolsCore", "PDFPluginCore", "ImagePluginCore", "ArchivePluginCore",
                "ChecksumPluginCore", "DedupePluginCore", "BatchRenamePluginCore",
                .product(name: "SwiftTerm", package: "SwiftTerm"),
            ]
        ),
    ],
    swiftLanguageModes: [.v5]
)
