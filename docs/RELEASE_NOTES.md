# Release notes — PrintPeek v0.1.0

**First free source-build preview.** No prebuilt download.

PrintPeek is a local macOS Quick Look utility for 3D printing files. Select a file in Finder and press Space to inspect it without opening a slicer.

## Highlights

- Embedded 3MF plate previews and available slicer estimates.
- Generated geometry previews for supported models, including files without embedded thumbnails.
- Interactive 3D orbit, zoom and fit/reset; whole-project and unambiguous selected-plate views.
- ASCII/binary STL support and bounded Finder thumbnails.
- Approximate layer-by-layer G-code toolpaths, embedded filament colors where available, and cumulative layer display.
- Local, read-only processing; no printer connection, G-code execution, telemetry, or automatic updater.

## Installation approach

Free local source build using Xcode and the pinned tooling in the README. No paid developer membership or prebuilt download; no Developer ID signing or notarization is claimed. Leave macOS security controls enabled. The README uses the v0.1.0 tag; compare the checked-out commit with the published release commit.

## Evidence and known limitations

The reviewed source passed 120 automated tests in hosted macOS CI and on the owner's local Mac. Both builds and ad-hoc verification passed. The owner reported smooth preview use without crashes or lag; real sliced and multi-plate examples rendered and the controls were exercised.

A successful clean installation on a second Apple Silicon Mac was reported on December 31, 2026. macOS/Xcode versions and individual check results were not provided. This is installation evidence, not full platform qualification.

Some Finder icons remain generic even when Quick Look works. Generated colors and toolpaths are approximate; dark filament can be hard to see. Unsupported or complex input may not preview. This is not a slicer or print validation utility. Intel, macOS 14, detailed second-machine configuration and checks, provider attribution, accessibility and formal resource measurements remain incomplete. Do not claim support on untested configurations.

## License

PrintPeek Free Redistribution License: free use (including professional use), modification and free redistribution; no selling, paid access or paid bundles. Source-available, not OSI-approved open source. ZIPFoundation retains its upstream MIT license.
