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

> Built and tested by GitHub Actions on every push to `main`.

Install a Swift 6 toolchain from [swift.org/install/linux](https://www.swift.org/install/linux/) (for example with `swiftly`). It includes Foundation and the clang used for the bundled Clipper2 C++ code, so nothing else is needed.

```bash
swift build -c release
```

The binary is `.build/release/copperbench`. For a binary that runs on machines without Swift installed, link the Swift runtime statically:

```bash
swift build -c release --static-swift-stdlib
```

## Windows

> Built and tested by GitHub Actions on every push to `main`.

Install a Swift 6 toolchain and the Visual Studio Build Tools (with the Windows SDK) by following [swift.org/install/windows](https://www.swift.org/install/windows/). Then, in a new terminal:

```powershell
swift build -c release
```

The binary is `.build\release\copperbench.exe`. It needs the Swift runtime DLLs, which the toolchain installs. To run it on a machine without Swift, try linking the runtime statically:

```powershell
swift build -c release --static-swift-stdlib
```

To run the tests, name the older build system: in a release build, the default one of Swift 6.4 finds no tests on Windows, yet reports success.

```powershell
swift test -c release --build-system native --scratch-path .build-tests
```

If your toolchain cannot link it statically, ship `copperbench.exe` in a zip together with the runtime DLLs from the toolchain's `Runtimes\<version>\usr\bin` folder (under `%LOCALAPPDATA%\Programs\Swift`).

Colour output needs a console that understands ANSI escape codes, such as Windows Terminal or Windows 10 and later; use `--color never` otherwise.

## Running

```bash
.build/release/copperbench path/to/board.kicad_pcb
```

Every option is described in [`docs/REFERENCE.md`](docs/REFERENCE.md).
