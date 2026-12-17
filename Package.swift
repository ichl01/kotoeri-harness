// swift-tools-version: 6.0
import PackageDescription

var coreDependencies: [Target.Dependency] = []
var targets: [Target] = []

#if !os(macOS)
targets.append(
    .systemLibrary(
        name: "CSQLite",
        path: "Sources/CSQLite",
        pkgConfig: "sqlite3",
        providers: [
            .apt(["libsqlite3-dev"])
        ]
    )
)
coreDependencies.append("CSQLite")
#endif

targets.append(contentsOf: [
    .target(
        name: "IMEHarnessCore",
        dependencies: coreDependencies,
        path: "Sources/IMEHarnessCore"
    ),
    .executableTarget(
        name: "kotoeri-harness",
        dependencies: ["IMEHarnessCore"],
        path: "Sources/kotoeri-harness"
    ),
    .testTarget(
        name: "IMEHarnessCoreTests",
        dependencies: ["IMEHarnessCore"],
        path: "Tests/IMEHarnessCoreTests"
    )
])

let package = Package(
    name: "kotoeri-harness",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "IMEHarnessCore", targets: ["IMEHarnessCore"]),
        .executable(name: "kotoeri-harness", targets: ["kotoeri-harness"])
    ],
    targets: targets,
    swiftLanguageModes: [.v5]
)
