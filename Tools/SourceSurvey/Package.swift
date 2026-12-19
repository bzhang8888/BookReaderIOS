// swift-tools-version: 5.9
import PackageDescription

// Offline helper, not part of the app: batch-checks real book-source files with 拾光's own
// engine (BookSourceKit) so the bundled 官方书源 only contains sources the app can actually run.
let package = Package(
    name: "SourceSurvey",
    platforms: [.macOS(.v13)],
    dependencies: [
        .package(path: "../../Packages/BookSourceKit")
    ],
    targets: [
        .executableTarget(
            name: "SourceSurvey",
            dependencies: [
                .product(name: "BookSourceModel", package: "BookSourceKit"),
                .product(name: "RuleEngine", package: "BookSourceKit"),
                .product(name: "NetworkClient", package: "BookSourceKit"),
                .product(name: "WebBookOrchestrator", package: "BookSourceKit")
            ]
        )
    ]
)
