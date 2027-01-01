// swift-tools-version: 6.4

import PackageDescription

let safeSettings: [SwiftSetting] = [
    .enableExperimentalFeature("Lifetimes"),
    .swiftLanguageMode(.v6),
    .strictMemorySafety(),
]

let package = Package(
    name: "SwiftFont",
    platforms: [
        .macOS("27.0"),
    ],
    products: [
        .library(name: "FontCore", targets: ["FontCore"]),
        .library(name: "FontUnicode", targets: ["FontUnicode"]),
        .library(name: "FontParser", targets: ["FontParser"]),
        .library(name: "FontShaper", targets: ["FontShaper"]),
        .library(name: "FontPhrases", targets: ["FontPhrases"]),
        .library(name: "FontLayout", targets: ["FontLayout"]),
        .library(name: "FontRules", targets: ["FontRules"]),
        .library(name: "FontSystem", targets: ["FontSystem"]),
        .library(name: "FontHinting", targets: ["FontHinting"]),
        .library(name: "FontGraphics", targets: ["FontGraphics"]),
        .library(name: "FontDrawing", targets: ["FontDrawing"]),
        .library(name: "FontText", targets: ["FontText"]),
        .library(name: "FontCoreText", targets: ["FontCoreText"]),
        .library(name: "FontGPU", targets: ["FontGPU"]),
        .library(name: "FontSubsetter", targets: ["FontSubsetter"]),
        .library(name: "FontBuilding", targets: ["FontBuilding"]),
        .library(name: "FontCABI", targets: ["FontCABI"]),
        .executable(name: "swift-shape", targets: ["FontShapeTool"]),
        .library(name: "SwiftFont", targets: ["SwiftFont"]),
    ],
    dependencies: [
        .package(url: "https://github.com/414141x0/swift-simd.git", from: "0.2.0"),
        .package(url: "https://github.com/414141x0/swift-gpu.git", .upToNextMinor(from: "0.8.0")),
        .package(url: "https://github.com/414141x0/swift-shaders.git", .upToNextMinor(from: "0.2.0")),
        .package(url: "https://github.com/414141x0/swift-cg.git", from: "0.4.0"),
        .package(url: "https://github.com/414141x0/swift-sync.git", .upToNextMinor(from: "0.2.1")),
        .package(url: "https://github.com/414141x0/swift-parallel.git", .upToNextMinor(from: "0.2.1")),
        .package(url: "https://github.com/414141x0/swift-executors.git", .upToNextMinor(from: "0.2.2")),
    ],
    targets: [
        // MARK: - Pure Embedded Swift, Strictly Memory-Safe Targets (Zero `unsafe`)
        .target(
            name: "FontCore",
            dependencies: [.product(name: "Raster", package: "swift-cg")],
            swiftSettings: safeSettings
        ),
        .target(
            name: "FontUnicode",
            dependencies: ["FontCore", .product(name: "SIMDKit", package: "swift-simd")],
            swiftSettings: safeSettings
        ),
        .target(
            name: "FontParser",
            dependencies: ["FontCore", "FontUnicode", .product(name: "ByteCodecs", package: "swift-cg")],
            swiftSettings: safeSettings
        ),
        .target(
            name: "FontShaper",
            dependencies: ["FontCore", "FontUnicode", "FontParser", .product(name: "SIMDKit", package: "swift-simd"), .product(name: "Sync", package: "swift-sync")],
            swiftSettings: safeSettings
        ),
        .target(
            name: "FontPhrases",
            dependencies: ["FontUnicode"],
            swiftSettings: safeSettings
        ),
        .target(
            name: "FontLayout",
            dependencies: ["FontCore", "FontUnicode", "FontPhrases", "FontParser", "FontShaper", .product(name: "SIMDKit", package: "swift-simd"), .product(name: "Sync", package: "swift-sync"), .product(name: "Parallel", package: "swift-parallel")],
            swiftSettings: safeSettings
        ),
        .target(
            name: "FontRules",
            dependencies: ["FontCore", "FontUnicode", "FontParser", "FontShaper", "FontLayout"],
            swiftSettings: safeSettings
        ),
        .target(
            name: "FontHinting",
            dependencies: ["FontCore", "FontParser", "FontUnicode"],
            swiftSettings: safeSettings
        ),
        .target(
            name: "FontGraphics",
            dependencies: ["FontCore", "FontParser", "FontHinting", .product(name: "ByteCodecs", package: "swift-cg"), .product(name: "ImageCodecs", package: "swift-cg"), .product(name: "Raster", package: "swift-cg"), .product(name: "SIMDKit", package: "swift-simd")],
            swiftSettings: safeSettings
        ),
        .target(
            name: "FontDrawing",
            dependencies: ["FontCore", "FontUnicode", "FontParser", "FontShaper", "FontLayout", "FontGraphics", .product(name: "CG", package: "swift-cg"), .product(name: "SIMDKit", package: "swift-simd")],
            swiftSettings: safeSettings
        ),
        .target(
            name: "FontText",
            dependencies: ["FontCore", "FontUnicode", "FontParser", "FontShaper", "FontPhrases", "FontLayout", "FontGraphics", "FontDrawing", .product(name: "CG", package: "swift-cg"), .product(name: "Sync", package: "swift-sync")],
            swiftSettings: safeSettings
        ),
        .target(
            name: "FontCoreText",
            dependencies: [.product(name: "CG", package: "swift-cg"), .product(name: "Sync", package: "swift-sync"), "FontCore", "FontUnicode", "FontParser", "FontShaper", "FontLayout", "FontGraphics", "FontDrawing", "FontText", "FontSystem"],
            swiftSettings: safeSettings
        ),
        .target(
            name: "FontGPU",
            dependencies: ["FontCore", "FontParser", "FontGraphics", "FontLayout", "FontDrawing", .product(name: "GPU", package: "swift-gpu"), .product(name: "Shaders", package: "swift-shaders"), .product(name: "ShaderDialect", package: "swift-shaders")],
            swiftSettings: safeSettings
        ),
        .target(
            name: "FontSubsetter",
            dependencies: ["FontCore", "FontUnicode", "FontParser", "FontShaper", .product(name: "ByteCodecs", package: "swift-cg")],
            swiftSettings: safeSettings
        ),
        .target(
            name: "FontBuilding",
            dependencies: ["FontCore", "FontUnicode", "FontParser", "FontGraphics", "FontSubsetter"],
            swiftSettings: safeSettings
        ),

        // MARK: - Platform Backend & C/C++ Interop Glue
        .target(
            name: "FontSystem",
            dependencies: ["FontCore", "FontUnicode", "FontParser", "FontShaper", "FontLayout", "FontText", "FontRules", .product(name: "Sync", package: "swift-sync"), .product(name: "Events", package: "swift-executors")],
            swiftSettings: safeSettings
        ),
        .target(
            name: "SwiftFont",
            dependencies: ["FontCore", "FontUnicode", "FontParser", "FontShaper", "FontPhrases", "FontLayout", "FontHinting", "FontGraphics", "FontDrawing", "FontText", "FontRules", "FontSystem", "FontSubsetter", "FontBuilding", .product(name: "ByteCodecs", package: "swift-cg"), .product(name: "ImageCodecs", package: "swift-cg")],
            swiftSettings: safeSettings
        ),
        .target(name: "CFontABI"),
        .target(
            name: "FontCABI",
            dependencies: ["CFontABI", "FontCore", "FontUnicode", "FontParser", "FontShaper", .product(name: "Sync", package: "swift-sync")],
            swiftSettings: safeSettings + [.enableExperimentalFeature("SafeInteropWrappers")]
        ),

        // MARK: - Benchmark, Corpus Conformance & Live Metal-vs-CPU Pixel-Diff CLI
        .executableTarget(
            name: "FontBench",
            dependencies: [
                "FontCore",
                "FontUnicode",
                "FontParser",
                "FontShaper",
                "FontPhrases",
                "FontLayout",
                "FontDrawing",
                "FontRules",
                "FontSystem",
                "FontHinting",
                "FontGraphics",
                .product(name: "ByteCodecs", package: "swift-cg"),
                .product(name: "ImageCodecs", package: "swift-cg"),
                .product(name: "GPU", package: "swift-gpu"),
                "FontGPU",
                "FontSubsetter",
                "FontBuilding",
                .product(name: "GPUMetal", package: "swift-gpu"),
            ],
            swiftSettings: safeSettings
        ),

        // MARK: - Command Line Tool
        .executableTarget(
            name: "FontShapeTool",
            dependencies: ["FontCore", "FontUnicode", "FontParser", "FontShaper"],
            swiftSettings: safeSettings
        ),

        // MARK: - Tests
        .target(name: "CCaller", dependencies: ["CFontABI"], path: "Tests/CCaller"),
        .testTarget(
            name: "SwiftFontTests",
            dependencies: [
                "FontCore",
                "FontUnicode",
                "FontParser",
                "FontShaper",
                "FontPhrases",
                "FontLayout",
                "FontDrawing",
                "FontText",
                "FontCoreText",
                .product(name: "CG", package: "swift-cg"),
                "FontRules",
                "FontSystem",
                "FontHinting",
                "FontGraphics",
                .product(name: "ByteCodecs", package: "swift-cg"),
                .product(name: "ImageCodecs", package: "swift-cg"),
                .product(name: "GPU", package: "swift-gpu"),
                "FontGPU",
                "FontSubsetter",
                "FontBuilding",
                .product(name: "GPUMetal", package: "swift-gpu"),
                "FontCABI",
                "CCaller",
                "SwiftFont",
            ],
            swiftSettings: safeSettings
        ),
    ]
)
