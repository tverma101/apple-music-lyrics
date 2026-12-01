// swift-tools-version: 5.9
import Foundation
import PackageDescription

let backendArchive = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent(".build/rust/liblyrics_backend.a").path

let package = Package(
    name: "AppleMusicLyrics",
    platforms: [
        .macOS(.v13)
    ],
    targets: [
        .systemLibrary(name: "CRustBackend"),
        .executableTarget(
            name: "AppleMusicLyrics",
            dependencies: ["CRustBackend"],
            path: "Sources/AppleMusicLyrics",
            linkerSettings: [.unsafeFlags([backendArchive])]
        ),
        .executableTarget(
            name: "AppleMusicLyricsPlaybackHelper",
            path: "Sources/PlaybackHelper"
        ),
        .testTarget(
            name: "AppleMusicLyricsTests",
            dependencies: ["AppleMusicLyrics"],
            path: "Tests/AppleMusicLyricsTests"
        )
    ]
)
