// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "newip",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "newip", targets: ["newip"])],
    targets: [
        .target(name: "RouterKit"),
        .executableTarget(name: "newip", dependencies: ["RouterKit"]),
        .executableTarget(name: "newip-tests", dependencies: ["RouterKit"]),
    ]
)
