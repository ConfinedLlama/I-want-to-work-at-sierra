// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "VoiceCode",
  platforms: [.macOS(.v14)],
  products: [.executable(name: "VoiceCode", targets: ["VoiceCode"])],
  targets: [
    .target(name: "VoiceCore"),
    .executableTarget(
      name: "VoiceCode", dependencies: ["VoiceCore"],
      resources: [.copy("Resources/neovim.lua"), .copy("Resources/check_python.py")]),
    .testTarget(name: "VoiceCoreTests", dependencies: ["VoiceCore", "VoiceCode"]),
  ]
)
