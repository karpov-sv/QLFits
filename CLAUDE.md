# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

This repository is in transition. **QLFits 4** (`QLFits4.xcodeproj`) is the active code: a macOS 12+ app with sandboxed QuickLook preview and thumbnail extensions, in Swift. The legacy QLFits 3 plugin (`QLFits3*`, `QLFitsConfig*`, `Cartfile*`, `Scripts/`) does not load on macOS 15 and is kept only until version 4 replaces it.

# QLFits 4

## Commands

`QLFits4.xcodeproj` is generated: edit `project.yml` and run `xcodegen`, also after adding or removing files.

```sh
# Build, and install
xcodebuild -project QLFits4.xcodeproj -scheme QLFits4 -configuration Release -derivedDataPath build/DerivedData build
ditto build/DerivedData/Build/Products/Release/QLFits4.app /Applications/QLFits4.app && open /Applications/QLFits4.app

# Tests: all, or one
xcodebuild -project QLFits4.xcodeproj -scheme QLFits4 -derivedDataPath build/DerivedData test
xcodebuild -project QLFits4.xcodeproj -scheme QLFits4 -derivedDataPath build/DerivedData -only-testing:Tests/Tests/testMultispec test

# See what the extensions would show, without installing them
build/DerivedData/Build/Products/Release/fitsrender file.fits out.html   # or out.png for the thumbnail
```

Building registers the built app with LaunchServices, so QuickLook may use the copy in `build/` instead of the installed one; `pluginkit -mvA | grep -i qlfits` tells which. `qlmanage -t` hangs with the thumbnail extension; use Finder or `QLThumbnailGenerator`.

## Architecture

- `Vendor/cfitsio`: unmodified CFITSIO sources, built as a static library. Swift sees only the short function names (`ffgpxvll`, not `fits_read_pixll`), the long ones being macros. Always pass a real `anynul` pointer: CFITSIO crashes on NaN pixels without it.
- `FITSKit`: everything that matters, shared by the extensions, the app and `fitsrender`.
  - `FITSFile` reads headers and data. Images are read in strips and averaged down, so memory does not depend on their size.
  - `Plot.swift` decides whether an HDU is a spectrum, X-ray spectrum or light curve, from column names or the image axes. `SpectralAxis.swift` has the wavelength solutions (linear, log, SDSS `COEFF0`, IRAF multispec). New formats go here, with a test writing a synthetic file.
  - `Graph` lays a `Plot` out, choosing a range that ignores spikes and noisy ends but keeps emission lines, and outputs it as SVG or Core Graphics.
  - `PreviewPage` makes the HTML. It has no JavaScript; folding uses `<details>`.
- `PreviewExtension`, `ThumbnailExtension`: thin wrappers.
- `App`: the settings window, and the file type declarations.

Settings are the app's own `UserDefaults`, which the extensions read through a sandbox exception (`Extension.entitlements`) instead of an App Group, as that would need a developer team. Signing is ad hoc.

File types: extensions are declared in `App/Info.plist`, and types listed in `QLSupportedContentTypes` of both extensions. Other apps may claim FITS under types of their own (AstroImageJ does), and those have to be listed too. `.fits.gz` is seen by macOS as plain gzip unless such an app is installed.

ObjCFITSIO is GPL; do not copy its code here, to keep the project MIT.

# QLFits 3 (legacy)

QLFits 3 is a macOS QuickLook generator plugin (`.qlgenerator`, Objective-C/C) that previews and thumbnails FITS astronomy files. The README marks the project as unmaintained. It uses the legacy `QLGenerator` plugin API, which macOS 15 (Sequoia) dropped in favour of app extensions, so a successful build may still not load there.

## Build

The only dependency is the `ObjCFITSIO` framework, fetched with Carthage and linked from `Carthage/Build/Mac` (gitignored):

```sh
carthage update --platform macOS
```

A plain `xcodebuild` fails with recent Xcode (checked with the macOS 26.2 SDK). This works without source changes:

```sh
xcodebuild -project QLFits3.xcodeproj -scheme QLFits3 -configuration Debug \
  -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO \
  ARCHS=x86_64 \
  OTHER_CFLAGS=-Wno-incompatible-function-pointer-types build
```

- `OTHER_CFLAGS`: the K&R-style `qsort` comparator in `cdlzscale.c` is now a hard error.
- `ARCHS`: must match the architectures in the Carthage-built framework (check with `lipo -info Carthage/Build/Mac/ObjCFITSIO.framework/ObjCFITSIO`). The project itself builds universal, so an x86_64-only framework fails at link time.

## Test

`QLFitsConfigTests` contains only Xcode's template tests; nothing covers the plugin. To run a single test (drop `-only-testing` for all):

```sh
xcodebuild -project QLFits3.xcodeproj -scheme QLFitsConfig \
  -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO MACOSX_DEPLOYMENT_TARGET=11.0 \
  -only-testing:QLFitsConfigTests/QLFitsConfigTests/testExample test
```

Without the explicit `MACOSX_DEPLOYMENT_TARGET`, `xcodebuild test` takes the SDK version as the test target's deployment target and refuses to run on an older macOS.

Real verification is manual: copy `QLFits3.qlgenerator` to `/Library/QuickLook`, then

```sh
qlmanage -r                    # reset the QuickLook daemon
qlmanage -m plugins            # check the plugin is registered
qlmanage -p path/to/file.fits  # preview; add -t for a thumbnail
```

The README says building installs the plugin automatically, but the project no longer has such a build phase. `Scripts/install.sh` downloads a published release (hardcoded version); it does not install a local build.

## Architecture

**Plugin (`QLFits3/`)**: `main.c` is the standard CFPlugIn boilerplate, dispatching to two entry points. All FITS parsing and image scaling is done by `ObjCFITSIO` (`FITSFile` → `FITSHDU` → `FITSHeader`/`FITSImage`/`FITSSpectrum`).
- `GeneratePreviewForURL.m` builds an HTML page: for each HDU (at most `MAX_HDU_COUNT`) it renders the image or spectrum to a base64 TIFF `<img>` plus a header table. It then replaces `__Key__` tokens in `template.html` (or `template_error.html`) with the entries of `synthesizedInfo`; a new token needs both sides. Resources are found by the bundle identifier `com.onekiloparsec.QLFits3`.
- `GenerateThumbnailForURL.m` draws directly into a CGContext, using the first HDU, or the second if the first is empty.
- `Common.m` holds the drawing shared by both. `DrawHDUSummary` is entirely commented out, so `showSummaryInThumbnails` currently has no effect.
- `cdlzscale.c` (IRAF zscale) is compiled in but not called.

**Settings helper (`QLFitsConfig/`)**: a small app embedded in the plugin at `Contents/Helpers/QLFitsConfig.app`, which exists because the preview's HTML cannot write preferences itself. The data flow is:
1. `saveConfig()` in `template.html` opens `qlfitsconfig://save/<key>=<0|1>/...`.
2. The preview generator registers the helper with LaunchServices, so macOS routes that URL to it.
3. `AppDelegate.m` writes each pair, as strings, to the defaults suite `com.onekiloparsec.qlfitsconfig.user-defaults-suite`.
4. Both generators read that suite on the next request.

An option therefore touches `defaultOptions.plist`, `saveConfig()`, the `optionStringForKey` call in the preview generator, and the code reading it. The suite name is duplicated in all three `.m` files, and the generators hardcode their own fallback defaults instead of reading the plist.

## File type recognition

Supported types live in `QLFits3/Info.plist`: filename extensions (both `CFBundleTypeExtensions` and `UTImportedTypeDeclarations`) and UTIs, including `dyn.*` dynamic types, in `LSItemContentTypes`. To support an unrecognised file, get its type with `mdls <file> | grep kMDItemContentType` and add it there. The README repeats both lists.

The version is set by `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in the QLFits3 target (both configurations).
