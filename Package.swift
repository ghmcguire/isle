// swift-tools-version:5.9
import PackageDescription
let package = Package(
    name: "Isle",
    platforms: [.macOS(.v14)],
    targets: [.executableTarget(name: "Isle", linkerSettings: [.linkedLibrary("sqlite3")])]
)
