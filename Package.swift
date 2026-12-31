// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Cupkeeper",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "Cupkeeper", targets: ["Cupkeeper"])],
    targets: [.executableTarget(name: "Cupkeeper", path: "Sources/Cupkeeper")]
)
