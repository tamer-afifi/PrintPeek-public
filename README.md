# PrintPeek

A free, source-available macOS Quick Look utility for browsing 3D printing files without opening a slicer.

**v0.1.0 — free local source build.** No prebuilt app, Developer ID signing or notarization is provided. You do not need a paid Apple developer membership to build and run the source locally on your own Mac. Keep macOS security protections enabled. The instructions use the v0.1.0 tag and are usable once that tag is published.

- Preview common 3MF projects, sliced `.gcode.3mf`, STL and conventional G-code.
- Browse embedded plate images, rotate supported 3D models, and inspect approximate toolpaths and embedded print estimates.
- Local, read-only processing; no network client, telemetry, printer communication or execution of G-code. Preview is not print validation.

[Manual installation](#manual-installation-on-your-mac) · [Using PrintPeek](#using-printpeek) · [Troubleshooting](#troubleshooting) · [Uninstall](#uninstall) · [Supported formats and limitations](#supported-formats-and-limitations)

## Manual installation on your Mac

![Illustrated installation sequence: obtain source, build and verify locally, then install in your user Applications folder.](docs/images/local-install.png)

*Illustration, not a screenshot. Follow the actual commands below.*

### 1. Install the free prerequisites

- A Mac with macOS 14 or later (the deployment target). Building requires a compatible full Xcode 16 or later; Xcode 16 itself requires macOS 14.5 or later. See [Apple's Xcode requirements](https://developer.apple.com/xcode/system-requirements/) and [Xcode downloads](https://developer.apple.com/xcode/). Mac hardware/OS combinations vary. The current source has been physically tested on Apple Silicon Macs; Intel and macOS 14 installation still need verification.
- Install Xcode from Apple, open it once, accept its license and let it finish setting up the macOS development components. Command Line Tools alone are insufficient for the app and extensions.
- Open Terminal (Applications → Utilities → Terminal). Run these checks:

```sh
xcodebuild -version
xcode-select -p
git --version
python3 --version
```

If Xcode reports that only Command Line Tools are selected, open Xcode → Settings → Locations and select your installed Xcode under Command Line Tools. Resolve missing tools before continuing. No Homebrew, paid services, or Apple distribution credentials are needed.

### 2. Get the reviewed source

Once the v0.1.0 tag is published, the repository must be accessible to you. For a fresh installation, paste the following into Terminal; do not overwrite an existing folder:

```sh
(
  set -e
  test ! -e "$HOME/PrintPeek" && test ! -L "$HOME/PrintPeek" || {
    echo "Source folder already exists; do not overwrite it."
    exit 1
  }
  git clone https://github.com/tamer-afifi/PrintPeek-public.git "$HOME/PrintPeek"
  cd "$HOME/PrintPeek"
  git checkout --detach refs/tags/v0.1.0
  git rev-parse HEAD
  git status --short
)
```

Compare the printed revision with the commit SHA in the release notes. The status command should print no changes. If any command fails, stop and resolve the error.

### 3. Build and verify

Paste this entire block into Terminal. It downloads the same pinned XcodeGen release used by CI, checks its SHA-256 before opening or running it, verifies vendored dependencies, runs the test suite, generates the Xcode project, builds a locally ad-hoc-signed Release app and verifies the actual signatures and sandbox settings. The subshell stops on any failed check.

```sh
(
  set -euo pipefail
  cd "$HOME/PrintPeek"
  test "$(git rev-parse HEAD)" = "$(git rev-parse 'refs/tags/v0.1.0^{commit}')"
  test -z "$(git status --porcelain)"

  python3 scripts/verify_vendor.py
  swift test

  export RUNNER_TEMP="$HOME/PrintPeek-local-build"
  mkdir -p "$RUNNER_TEMP"
  tool_dir="$(mktemp -d "$RUNNER_TEMP/xcodegen.XXXXXX")"
  trap 'rm -rf "$tool_dir"' EXIT

  curl --fail --location --silent --show-error --retry 2 \
    --proto '=https' --proto-redir '=https' \
    'https://github.com/yonaskolb/XcodeGen/releases/download/2.49.1/xcodegen.zip' \
    --output "$tool_dir/xcodegen.zip"

  printf '%s  %s\n' \
    '85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b' \
    "$tool_dir/xcodegen.zip" | shasum -a 256 --check

  ditto -x -k "$tool_dir/xcodegen.zip" "$tool_dir"
  xcodegen="$tool_dir/xcodegen/bin/xcodegen"
  "$xcodegen" --version | grep -Fx 'Version: 2.49.1'
  "$xcodegen" generate

  python3 scripts/verify_signing.py settings

  xcodebuild -project PrintPeek.xcodeproj -scheme PrintPeek \
    -configuration Release \
    -derivedDataPath "$RUNNER_TEMP/printpeek-build" \
    build CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual \
    DEVELOPMENT_TEAM= CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=YES

  python3 scripts/verify_signing.py artifacts
  printf '\nLocal build and verification complete.\n'
)
```

Expected results for this pinned code: 120 tests with zero failures, `BUILD SUCCEEDED`, and verified project-signed exact entitlements/runtime flags for the host and both extensions. Do not continue if the final success message is absent. Ad-hoc signing is for your own locally built copy; it is not distribution signing or notarization.

### 4. Install in your user Applications folder

Only proceed after Step 3 succeeds. This installs one locally built copy without overwriting another copy. Paste the entire block:

```sh
(
  set -euo pipefail
  cd "$HOME/PrintPeek"
  test "$(git rev-parse HEAD)" = "$(git rev-parse 'refs/tags/v0.1.0^{commit}')"
  test -z "$(git status --porcelain)"
  export RUNNER_TEMP="$HOME/PrintPeek-local-build"
  python3 scripts/verify_signing.py artifacts

  built="$RUNNER_TEMP/printpeek-build/Build/Products/Release/PrintPeek.app"
  installed="$HOME/Applications/PrintPeek.app"
  mkdir -p "$HOME/Applications"

  if [ -e "$installed" ] || [ -L "$installed" ] || \
     [ -e /Applications/PrintPeek.app ]; then
    echo "An installed PrintPeek already exists. See Updating below."
    exit 1
  fi

  ditto "$built" "$installed"
  diff -qr "$built" "$installed"
  codesign --verify --deep --strict "$installed"
  open "$installed"
)
```

Open the host app once so macOS can discover its two bundled Quick Look extensions. Do not copy or sign other people's app bundles, remove quarantine attributes, turn off Gatekeeper, or weaken the sandbox. If macOS blocks your local build, stop and check the build/signature and OS compatibility; do not bypass the warning.

### 5. Enable Quick Look extensions

Open System Settings → General → Login Items & Extensions → Quick Look (on newer macOS versions). Click the information button if shown, then enable the PrintPeek preview and thumbnail extensions if listed. On older versions, search System Settings for “Extensions” or “Quick Look.” Exact layout and labels may vary. See [Apple's extension settings guide](https://support.apple.com/guide/mac-help/mtusr003/mac).

![Illustration of the System Settings navigation path to Quick Look, followed by Finder file selection and the Space key.](docs/images/quick-look-setup.png)

*Illustration of the navigation and action, not a screenshot of System Settings.*

**Actual macOS settings:** both PrintPeek extensions enabled on the owner's test Mac.

![System Settings showing PrintPeekPreview and PrintPeekThumbnail enabled.](docs/images/extension-settings.webp)

Verify discovery by running:

```sh
pluginkit -m -vv -i com.tamerafifi.printpeek.preview
pluginkit -m -vv -i com.tamerafifi.printpeek.thumbnail
```

Each should list one extension under your own `~/Applications/PrintPeek.app/Contents/PlugIns/`. Registration alone does not guarantee Finder uses PrintPeek: confirm a real preview next.

## Using PrintPeek

1. Open Finder and select a supported file. Press **Space** to open Quick Look.
2. If an embedded plate preview is present, it appears with available slicer information. Files without one may show a generated approximate model.
3. Select another plate if available. Use **View 3D project** or **View selected plate in 3D** where supported. Rotate, zoom, and use **Fit / Reset** to return to the default view.
4. For sliced files or supported G-code, use **View toolpath** where available. Move the layer slider, toggle **Show previous layers**, and zoom or reset.
5. Press Space again to close Quick Look. Open your slicer if you need print validation, editing or printer control.

### Real Quick Look examples

The following captures are from the owner's existing reviewed Apple Silicon installation, not a fresh-install test.

**Finder thumbnails:** the two neutral demo files show their actual model icons.

![Finder displaying thumbnails for Demo-wedge.3mf and Demo-wedge.stl.](docs/images/finder-demo.webp)

**Generated preview:** this standard 3MF contains no embedded thumbnail.

![Quick Look displaying an approximate teal wedge and the View 3D project button.](docs/images/generated-preview.webp)

**Interactive model:** the 3D view reports 40 × 24 × 18 mm and 12 triangles, with zoom and reset controls.

![Interactive Quick Look 3D wedge with dimensions, triangle count and zoom controls.](docs/images/interactive-3d.webp)

**Sliced toolpaths:** supported sliced files can show approximate deposited paths, layer selection and available embedded filament colors. Try the neutral demo below with your own slicer.

Use the [neutral demo and local acceptance checklist](docs/LOCAL_INSTALL_ACCEPTANCE.md) to try the viewer without sharing your own print files.

## Troubleshooting

- Generic green/file icons can be normal: missing or unsupported embedded images, file complexity/limits, Finder provider selection and cache state can prevent thumbnail generation. Try Space to see if the actual preview works.
- If Quick Look is using a previous provider or old cached icon, verify the extension registration paths above, make sure the extensions are enabled, then optionally run:
```sh
qlmanage -r
qlmanage -r cache
```
  These reset Quick Look and its cache for the current Mac, and can temporarily invalidate previews from other apps. Close and reopen the Finder window, then try again.
- If there are multiple registered copies, quit PrintPeek and close Quick Look. Check the listed paths; move only obsolete PrintPeek copies out of their Applications folders, and open the intended copy again. Do not remove other applications or change default file associations merely to force a thumbnail.
- If the build or signature checks fail, do not install. Report the macOS/Xcode versions, revision and failing step privately per [SECURITY.md](SECURITY.md); never upload private models, signing credentials or printer configuration.
- The preview may not show all source colors, geometry or toolpath commands. PrintPeek does not determine whether a print is safe or printable.

## Updating

No automatic updater is included. When a new revision has been approved and made available, follow its instructions to fetch and build that exact revision; verify it before replacing your old app. For v0.1.0 use the pinned commands above. Quit PrintPeek and close Quick Look, then select the currently installed app in Finder using:

```sh
open -R "$HOME/Applications/PrintPeek.app"
```

Move the old app to the Trash (do not empty it until the replacement works) or a backup directory outside Applications. Repeat Steps 4–5 with the verified new build. Never overwrite a running app or leave multiple active copies installed. To roll back, remove the new app and restore the previous trusted local build, then open it.

## Uninstall

1. Close all PrintPeek Quick Look windows and quit the host app. Disable its extensions in System Settings if listed.
2. Reveal your installed copy in Finder:

```sh
open -R "$HOME/Applications/PrintPeek.app"
```

3. Confirm it is PrintPeek and press Command–Delete to move only that app to the Trash. If you installed it elsewhere, use the registration paths to find your copy. Do not delete your 3D printing files.
4. Source and build folders (`~/PrintPeek` and `~/PrintPeek-local-build`) are optional to keep; use Finder to remove only those specific folders if you no longer need them. Verify no personal files are inside before deleting. The app does not require these folders after successful installation.

## Supported formats and limitations

### First milestone
- Bambu Studio / OrcaSlicer project `.3mf` and sliced `.gcode.3mf`: embedded PNG plate previews, ordered by numeric plate ID.
- Finder thumbnail and Space-bar Quick Look extensions.
- Bounded, read-only archive processing. No file extraction, printer communication, telemetry, networking or execution of G-code.
- Standard 3MF packages with an embedded `Metadata/thumbnail.png` preview.

### Second milestone: interactive 3D
- Opt-in “View 3D project” in Quick Look: orbit, pan, zoom; model dimensions in mm and triangle count.
- Core 3MF mesh, build transforms and internal production component references in standard Bambu Studio model packages.
- Approximate Bambu per-object/per-part filament colors from bounded project and model settings. Whole-project 3D is available; selected-plate 3D requires an unambiguous Bambu object/instance mapping. Known non-normal parts are omitted; boolean subtraction, painting, standard 3MF material extensions and exact slicer rendering are not implemented.
- Embedded images remain available independently, including sliced projects without geometry. Sliced toolpaths are now available on explicit request.
- Current parser intentionally supports only common internal model paths, matching units, UTF-8 XML and bounded project complexity. Nonstandard or oversized models may fail gracefully. Never treat a preview as print validation.

### Third milestone: STL and print estimates
- Binary and ASCII STL interactive previews; STL units are not defined, so dimensions are explicitly labeled assumed millimeters.
- Finder STL thumbnails use a bounded CPU-only orthographic render for up to 25,000 triangles; larger files fall back to the generic icon while interactive previews allow up to 133,333 triangles.
- Sliced Bambu Studio/OrcaSlicer archives: per-plate estimated print time, filament grams/meters by slot and printer model when present in slice metadata. No estimation is fabricated for unsliced files; optional metadata failure is isolated from image loading.
- Estimates are embedded slicer data, not verification of printability or a prediction of actual printer behavior.

### Fourth milestone: toolpaths
- Standalone .gcode and internal Metadata/plate_N.gcode in sliced Bambu/Orca archives. Select a plate then View toolpath.
- Top-down deposition paths by Z height, layer slider, optional previous-layer display, zoom/pan and embedded filament colors when present, otherwise illustrative colors. No travel lines, firmware simulation, print control or execution.
- Supports conventional linear absolute/relative moves, extrusion modes and reset, retraction tracking, millimeter/inch input and I/J XY arcs within policy limits. Radius-format arcs, firmware macros, unmodeled coordinate changes and other planes may be omitted; display is explicitly approximate.
- Standalone G-code Quick Look is registered under an imported UTI; Bounded Finder G-code thumbnails are provided where registration and complexity permit. Real-Mac association and slicer compatibility still need verification.

### Preview fallbacks
- Finder prefers embedded previews (conservative whitespace trimming), then bounded geometry thumbnails if no supported embedded preview exists. Quick Look can generate a bounded geometry preview when an embedded image is missing, with explicit whole-project or plate scope. Unsupported files retain a generic icon or explanatory status.
- Explicit zoom and fit/reset controls are available for 3D and toolpaths. No new entitlements or dependencies.


## Testing and compatibility

Two Apple Silicon Macs have been used for acceptance: the owner's original installation exercised embedded/generated previews, 3D controls, red/white sliced toolpaths, multi-plate and selected-plate views with no reported lag or crashes. On December 31, 2026, the owner reported a successful clean installation on another Apple Silicon Mac using the guide. The second Mac's macOS/Xcode versions and individual command results were not recorded.

The reviewed source passed 120 automated tests in hosted macOS CI and on the owner's Mac. Not all Finder thumbnail fallbacks succeed; black/dark filament contrast, standalone G-code/STL provider attribution, older macOS, Intel hardware, accessibility and formal mixed-workload measurements remain unverified or incomplete. This is an initial source preview, not broad platform qualification.

See [SECURITY.md](SECURITY.md), [threat model](docs/THREAT_MODEL.md), [local acceptance checklist](docs/LOCAL_INSTALL_ACCEPTANCE.md) and [release notes](docs/RELEASE_NOTES.md). Project code and documentation are under the [PrintPeek Free Redistribution License](LICENSE): use and modification are free, including for professional work, but selling PrintPeek or redistributing it for payment is prohibited. This is a source-available license, not an OSI-approved open-source license. Vendored ZIPFoundation retains its [original MIT license](Vendor/ZIPFoundation/LICENSE).
