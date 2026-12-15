// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MyCamUSB",
    platforms: [.iOS(.v17)],
    products: [.library(name: "MyCamUSB", targets: ["MyCamUSB"])],
    targets: [.target(name: "MyCamUSB")],
    swiftLanguageModes: [.v5]
)
