// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Huantai",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "ht", targets: ["ht"]),
        .executable(name: "HuantaiApp", targets: ["HuantaiApp"]),
    ],
    targets: [
        .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3"),
        .target(name: "HuantaiCore", dependencies: []),
        .target(name: "HuantaiBuiltinPlugins", dependencies: ["HuantaiCore", "CSQLite"]),
        .target(name: "HuantaiWeb", dependencies: ["HuantaiCore"]),
        .target(name: "HuantaiFeishu", dependencies: ["HuantaiCore"]),
        .executableTarget(
            name: "ht", dependencies: ["HuantaiCore", "HuantaiBuiltinPlugins", "HuantaiFeishu"]),
        .executableTarget(
            name: "HuantaiApp",
            dependencies: ["HuantaiCore", "HuantaiBuiltinPlugins", "HuantaiWeb", "HuantaiFeishu"],
            exclude: ["Resources"]),
        .testTarget(
            name: "HuantaiFeishuTests",
            dependencies: ["HuantaiFeishu", "HuantaiCore", "HuantaiBuiltinPlugins"]),
        .testTarget(
            name: "HuantaiCoreTests",
            dependencies: ["HuantaiCore", "HuantaiBuiltinPlugins", "CSQLite"]),
        .testTarget(
            name: "HuantaiWebTests",
            dependencies: ["HuantaiWeb", "HuantaiCore", "HuantaiBuiltinPlugins"]),
        .testTarget(
            name: "HuantaiAppTests",
            dependencies: ["HuantaiApp", "HuantaiCore", "HuantaiBuiltinPlugins", "HuantaiFeishu"]),
    ],
    swiftLanguageModes: [.v5]
)
