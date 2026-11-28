// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "FileOps",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "FileOps", targets: ["FileOpsApp"]),
        .executable(name: "fileops-cli", targets: ["fileops-cli"]),
        .executable(name: "UpdateCheck", targets: ["UpdateCheckService"]),
        .executable(name: "Updater", targets: ["UpdaterService"]),
        .library(name: "FileOpsCore", targets: ["FileOpsCore"]),
    ],
    targets: [
        .target(
            name: "CArchive",
            path: "Sources/CArchive",
            linkerSettings: [.linkedLibrary("archive")]
        ),
        .target(
            name: "FileOpsCore",
            dependencies: ["CArchive"],
            path: "Sources/FileOpsCore"
        ),
        .executableTarget(
            name: "FileOpsApp",
            dependencies: ["FileOpsCore"],
            path: "Sources/FileOpsApp"
        ),
        // XPC service: sandboxed, network only, looks up the latest versions. No dependencies on purpose.
        .executableTarget(
            name: "UpdateCheckService",
            path: "Sources/UpdateCheckService"
        ),
        // XPC service: unsandboxed, runs scripts/check_updates.sh for an upgrade chosen in the app.
        .executableTarget(
            name: "UpdaterService",
            path: "Sources/UpdaterService"
        ),
        .executableTarget(
            name: "fileops-cli",
            dependencies: ["FileOpsCore"],
            path: "Sources/fileops-cli"
        ),
    ]
)
