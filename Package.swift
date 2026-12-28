// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Waft",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Waft", targets: ["Waft"]),
        .executable(name: "WaftHelper", targets: ["WaftHelper"]),
    ],
    targets: [
        // Memory layout of the System Management Controller interface.
        .target(name: "CSMC"),
        // Sensors, Mac identity and fan curves. No windows, no root.
        .target(name: "WaftCore", dependencies: ["CSMC"]),
        // The rules for changing fans. Linked into the helper only.
        .target(name: "FanControl", dependencies: ["WaftCore"]),
        // The only code that runs as root.
        .executableTarget(name: "WaftHelper", dependencies: ["FanControl", "WaftCore"], linkerSettings: [
            // A program without a folder of its own carries its version inside, where the signature covers it.
            .unsafeFlags(["-sectcreate", "__TEXT", "__info_plist", "\(Context.packageDirectory)/Support/Helper.plist"].flatMap { ["-Xlinker", $0] }),
        ]),
        // The 3D Mac. Bodies are described in JSON, one file each.
        .target(name: "WaftStage", dependencies: ["WaftCore"], resources: [.copy("Resources/Macs")]),
        .executableTarget(name: "Waft", dependencies: ["WaftCore", "WaftStage"]),
        // Developer tool: renders every Mac to images, so changes can be checked without owning one.
        .executableTarget(name: "WaftRender", dependencies: ["WaftStage"]),
        // Fans and sensors that only exist in memory, for the tests.
        .target(name: "PretendHardware", dependencies: ["FanControl", "WaftCore"], path: "Tests/PretendHardware"),
        .testTarget(name: "WaftCoreTests", dependencies: ["WaftCore"]),
        .testTarget(name: "WaftStageTests", dependencies: ["WaftStage"]),
        .testTarget(name: "WaftTests", dependencies: ["Waft", "FanControl", "PretendHardware"]),
        .testTarget(name: "FanControlTests", dependencies: ["FanControl", "WaftCore", "PretendHardware"]),
    ]
)
