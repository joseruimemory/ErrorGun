<p align="center"><img src="docs/icon.png" width="128" alt="Error Ray icon"></p>

# Error Ray

An artistic, extensible native macOS ray gun that injects realistic camera-pipeline and buffer-collision faults into photographs — inspired by genuine iPhone ISP/sensor glitches rather than synthetic RGB-neon filters.

Shoot one or two images directly on the Desktop or in any Finder view (`⌥⌘E`), or drop photos into the window. Every shot writes a new image beside the original and never overwrites your source files.

Built with pure Apple frameworks (SwiftUI, AppKit, Core Image, Core Graphics, Core Animation, AVAudioEngine). Zero external dependencies, zero network access, zero telemetry.

> **Status:** `v0.3.2` (active development). Part of the **Arsenal Ray Guns** family of native macOS micro-apps alongside [AutoMatte](https://github.com/joseruimemory/AutoMatte) and [ShrinkRay](https://github.com/joseruimemory/ShrinkRay).

## Error Modes

- **`01 · Tile Fault`** — Single-image ISP/tile-buffer corruption: stochastic macro-tile offsets, DMA row skew, directional focal-plane smears, frosted/blurred micro-tiles, and subtle natural luminance shifts without neon/vaporwave artifacts.
- **`02 · Dual Merge`** — Two-image buffer collision: randomly selects from four photographic collision archetypes (interleaved skewed bands, tile mosaic collision, torn horizon with displaced islands, and YCbCr luminance/chroma cross-bleed). In Desktop/Finder Ray Gun mode (`⌥⌘E`), press `Tab` or `M` to switch to Dual Merge, shoot photo **A** to lock it (amber anchor + live dashed link line), then shoot photo **B** to collide both buffers into a new photograph.

## Features

- **Ray Gun on the Desktop & in Finder (`⌥⌘E`):** works across Desktop and all four Finder views (Icons, List, Columns, and Gallery preview). Keys `1`/`2`/`3` switch intensity (`Leve`, `Falha`, `Colapso`), `Tab`/`M` toggles `01 · Tile Fault` vs. `02 · Dual Merge`, `Backspace` clears anchor `A`, and `Esc` or right-click holsters the gun.
- **Deterministic seeds + instant re-roll:** every shot uses an explicit seed so tests are reproducible, while every new trigger roll produces a fresh, unpredictable photographic fault.
- **Modular DIN A6 instrument deck (`340 × 480 pt`):** pixel-aligned 4-column (`C1–C4`) layout shared across the Arsenal Ray Guns family, with **Dev › Mostrar Grelha (`⌥⌘G`)**, paste from clipboard (`⌘V`), and synthesized ray sound (`AVAudioEngine`) plus optional custom audio drop-in.

## Building

Requires macOS 14 or later, Xcode 16+, and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
swift Scripts/make-icon.swift   # optional: regenerates the public fallback icon
xcodegen generate               # generates ErrorGun.xcodeproj
./Scripts/build-app.sh          # builds "build/Error Ray.app"
```

To run the unit tests:

```sh
xcodegen generate
xcodebuild -project ErrorGun.xcodeproj -scheme ErrorGun test
```

> **Accessibility permission:** The Finder/Desktop ray gun uses macOS Accessibility to identify the file under the cursor. Signing with a consistent Developer ID certificate (set `ERRORGUN_SIGN_IDENTITY` or keep a Developer ID in your keychain) preserves the permission across builds.

## Roadmap

- Additional photographic fault modes (`03` and beyond) keeping pure analog/sensor aesthetics.
- Bilingual English / European Portuguese UI localization.

## License

MIT. See [LICENSE](LICENSE).
