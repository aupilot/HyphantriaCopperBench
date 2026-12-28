// swift-tools-version:6.0
import PackageDescription

// CopperBench builds with no package dependencies, so a static Linux binary needs
// only the Swift toolchain. The Hyphantria code it needs is committed under Vendor/ (see its README.md).
let vendor = "Vendor/Hyphantria"

let package = Package(
    name: "CopperBench",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "copperbench", targets: ["copperbench"]),
    ],
    targets: [
        // Copied from Hyphantria; change only through scripts/sync-hyphantria.sh and its patch.
        .target(
            name: "HyphantriaClipper",
            path: "\(vendor)/HyphantriaClipper",
            exclude: ["Clipper2/LICENSE"],
            sources: ["PCBClipper.cpp", "Clipper2/src/clipper.engine.cpp", "Clipper2/src/clipper.offset.cpp"],
            cxxSettings: [
                .headerSearchPath("Clipper2/include"),
                // Visual Studio's C++ library refuses a clang older than the one it was released with; Swift's is.
                .define("_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH", .when(platforms: [.windows])),
            ]
        ),
        .target(name: "HyphantriaCore", dependencies: ["HyphantriaClipper", "CopperHash"], path: "\(vendor)/HyphantriaCore"),
        .target(name: "HyphantriaSerialization", dependencies: ["HyphantriaCore"], path: "\(vendor)/HyphantriaSerialization"),

        // CopperBench's own code.
        .target(name: "CopperHash"),
        .target(name: "CopperJSON"),
        .target(name: "BoardModel"),
        .target(name: "ImportHyphantria", dependencies: ["BoardModel", "HyphantriaCore", "HyphantriaSerialization", "CopperHash"]),
        .target(name: "ImportKiCad", dependencies: ["BoardModel", "CopperHash", "CopperJSON"]),
        .target(name: "ImportAltium", dependencies: ["BoardModel", "CopperHash", "HyphantriaCore"]),
        .target(name: "Intent", dependencies: ["BoardModel", "CopperJSON", "CopperHash"]),
        .target(name: "Scoring", dependencies: ["BoardModel", "CopperJSON", "CopperHash", "Intent"]),
        .target(name: "Report", dependencies: ["BoardModel", "CopperHash", "CopperJSON", "Scoring", "Intent"]),
        .target(name: "Assess", dependencies: ["BoardModel", "ImportHyphantria", "ImportKiCad", "ImportAltium", "Report", "Scoring", "Intent"]),
        .executableTarget(name: "copperbench", dependencies: ["Assess", "Report", "Scoring", "CopperJSON", "Intent"]),
        .testTarget(name: "CopperBenchTests",
                    dependencies: ["CopperHash", "CopperJSON", "BoardModel", "ImportHyphantria", "ImportKiCad", "ImportAltium", "Report", "Assess", "Scoring",
                                   "Intent", "HyphantriaCore", "HyphantriaSerialization"]),
    ],
    cxxLanguageStandard: .cxx17
)
