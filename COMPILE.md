# Compiling CopperBench

CopperBench is a Swift package with no package dependencies and nothing to fetch. It needs Swift 6 or later. The Hyphantria code it uses is committed under `Vendor/Hyphantria`.

## macOS

Requires macOS 15 or later with Xcode 26, or a [swift.org toolchain](https://www.swift.org/install/macos/).

```bash
swift build -c release
```

The binary is `.build/release/copperbench`. To run the tests:

```bash
swift test -c release
```

You can also open `Package.swift` in Xcode and build the `copperbench` scheme.

## Linux

> Linux builds have not been run yet. The code avoids Apple-only APIs, so they are expected to work; please report any failure.

Install a Swift 6 toolchain from [swift.org/install/linux](https://www.swift.org/install/linux/) (for example with `swiftly`). It includes Foundation and the clang used for the bundled Clipper2 C++ code, so nothing else is needed.

```bash
swift build -c release
```

The binary is `.build/release/copperbench`. For a binary that runs on machines without Swift installed, link the Swift runtime statically:

```bash
swift build -c release --static-swift-stdlib
```

## Running

```bash
.build/release/copperbench path/to/board.kicad_pcb
```

Every option is described in [`docs/REFERENCE.md`](docs/REFERENCE.md).
