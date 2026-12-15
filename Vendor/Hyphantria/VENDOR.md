# Hyphantria code copied into CopperBench

CopperBench reads Hyphantria projects with Hyphantria's own code, copied here rather than shared as a package.

- **Source:** Hyphantria git repository, commit `01cfd7342679dda6a92b3ed29ec6c93d32597e7f` (2026-12-11).
- **Licence:** these files are published with CopperBench under its licence (GNU AGPL v3.0, see `LICENSE`) by their copyright holder, Kirill Makukhin. Clipper2 keeps its own licence (`HyphantriaClipper/Clipper2/LICENSE`, Boost Software License 1.0).
- **Committed, and trimmed to what CopperBench uses.** A clone builds without Hyphantria. Only a maintainer moving to a newer Hyphantria commit needs the sync script below.
- **Do not edit these files by hand.** Change them through `scripts/sync-hyphantria.sh` and `copperbench.patch`. Otherwise the next sync silently drops the change.

## What is copied

| Target | From Hyphantria |
| --- | --- |
| `HyphantriaCore` | the files in `HyphantriaCore/` except `SilkText.swift`, trimmed |
| `HyphantriaSerialization` | `YAML.swift`, `YAMLCodable.swift`, `ProjectCodec.swift`, `LibraryCodec.swift`, trimmed |
| `HyphantriaClipper` | `HyphantriaCore/GeometryC/PCBClipper.{h,cpp}` and `Vendor/Clipper2` (sources, headers except `clipper.export.h`, licence), not trimmed |

**Trimming.** After copying and patching, the sync script builds CopperBench with an index store and deletes every Swift declaration that CopperBench's sources and tests cannot reach, along with any file left empty (`scripts/prune-vendor`). A declaration is reached through references, calls, inheritance and extensions. A kept type also keeps what the compiler uses implicitly: stored properties, enum cases, `CodingKeys` and protocol witnesses. `YAMLCodable.swift` is not trimmed, because the index does not see its inactive `#if` branches. The copy went from 2.1 MB in 65 files to 0.8 MB in 52, under a third of it Clipper2. Board reports were byte-identical before and after on 28 Hyphantria, KiCad and Altium boards.

Not copied, because CopperBench reads projects but never writes them: `ProjectPackage`, `ProjectFileStore` (they use Apple-only `FileWrapper`) and `ModelArchive` (3D models, Apple's `Compression`). Hyphantria's KiCad and Altium importers are not copied either. CopperBench's own `ImportHyphantria` target reads the `.pcbd` folder. Its own `ImportKiCad` target reads KiCad boards without any vendored code. Its s-expression reader is adapted from Hyphantria's `SExpression.swift` and lives in CopperBench's own sources.

CopperBench's own `ImportAltium` target reads Altium boards. Parts of it are taken from Hyphantria but live in CopperBench's own sources, not in this folder, so the sync script does not touch them:
- `CompoundFile.swift` is copied from Hyphantria's `CompoundFile.swift`, made internal;
- `AltiumRecords.swift` is adapted from `AltiumRecords.swift` and `AltiumPCBPrimitives.swift`, keeping only what CopperBench scores.

It also uses the vendored `PCBPolygonGeometry` (HyphantriaCore, on Clipper2) to draw internal planes.

## What `copperbench.patch` changes, and why

It builds on Linux with no Apple frameworks and no package dependencies.

1. `PCBBoardFeatures.swift`: silk and copper text no longer builds glyph outlines (CoreGraphics and CoreText; `SilkText.swift` is left out). Copper text therefore has no copper geometry in CopperBench.
2. `ElectricalRuleChecker.swift`, `PCBDesignRuleCheck.swift`: `import CryptoKit` becomes `import CopperHash`, CopperBench's own SHA-256, which gives the same digests.
3. `YAMLCodable.swift`: the CoreFoundation boolean check runs only on Apple platforms. That code path writes YAML, which CopperBench never does.

## Updating to a newer Hyphantria

```bash
scripts/sync-hyphantria.sh ../Hyphantria <commit>
```

Then run `swift build` and `swift test -c release`, and update the commit above. Run it again with the same commit when CopperBench starts using Hyphantria code it did not use before, since the trimmed copy lacks it. `--check` confirms the copy equals that commit, patched and trimmed.

If the patch no longer applies: make an untrimmed copy with `--unpruned` (the patch is applied before trimming), fix it by hand, run `--make-patch`, review the new patch, then sync again.
