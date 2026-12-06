// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Seatwatch",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Seatwatch", path: "Sources/Seatwatch"),
        .testTarget(name: "SeatwatchTests", dependencies: ["Seatwatch"], path: "Tests/SeatwatchTests"),
    ]
)
