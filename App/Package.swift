// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Seatwatch",
    platforms: [.macOS(.v14)],
    // 실행 파일 이름을 seatwatch-dev 로: 번들 없이 돌리면(swift run, 스냅샷) 실행 파일 이름이 설정 도메인이 되는데,
    // "Seatwatch" 면 설치된 앱(seatwatch)과 대소문자만 달라 같은 설정 파일을 써 버린다 (맥 디스크는 대소문자를 안 가림)
    products: [.executable(name: "seatwatch-dev", targets: ["Seatwatch"])],
    targets: [
        .executableTarget(name: "Seatwatch", path: "Sources/Seatwatch"),
        .testTarget(name: "SeatwatchTests", dependencies: ["Seatwatch"], path: "Tests/SeatwatchTests"),
    ]
)
