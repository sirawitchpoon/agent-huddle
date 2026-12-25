// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "AgentHuddle",
  platforms: [.macOS(.v15)],
  products: [
    .library(name: "HuddleCore", targets: ["HuddleCore"]),
    .library(name: "HuddleBroker", targets: ["HuddleBroker"]),
    .executable(name: "huddle-hook", targets: ["huddle-hook"]),
    .executable(name: "huddlectl", targets: ["huddlectl"]),
    .executable(name: "AgentHuddleApp", targets: ["AgentHuddleApp"]),
  ],
  targets: [
    .target(name: "HuddleCore"),
    .target(name: "HuddleBroker", dependencies: ["HuddleCore"]),
    .executableTarget(name: "huddle-hook"),
    .executableTarget(name: "huddlectl", dependencies: ["HuddleBroker"]),
    .executableTarget(name: "AgentHuddleApp", dependencies: ["HuddleCore", "HuddleBroker"]),
    .testTarget(name: "HuddleCoreTests", dependencies: ["HuddleCore"], resources: [.copy("Fixtures")]),
    .testTarget(name: "HuddleBrokerTests", dependencies: ["HuddleBroker", "huddle-hook"]),
    .testTarget(name: "AgentHuddleAppTests", dependencies: ["AgentHuddleApp"]),
  ]
)
