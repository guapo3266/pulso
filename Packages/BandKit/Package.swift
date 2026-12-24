// swift-tools-version:5.9
// Everything that needs neither the band nor a screen. The app compiles these same files (project.yml); the package
// exists so that "swift test" can run them on a Mac without a simulator.
import PackageDescription

let package = Package(
    name: "BandKit",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "BandKit", targets: ["BandKit"])],
    targets: [
        .target(name: "BandKit"),
        .testTarget(name: "BandKitTests", dependencies: ["BandKit"]),
    ]
)
