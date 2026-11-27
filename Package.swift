// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "MeetingIsland",
    platforms: [
        .macOS(.v15)
    ],
    targets: [
        .executableTarget(
            name: "MeetingIsland",
            path: "Sources/MeetingIsland"
        ),
        .testTarget(
            name: "MeetingIslandTests",
            dependencies: ["MeetingIsland"],
            path: "Tests/MeetingIslandTests"
        )
    ]
)
