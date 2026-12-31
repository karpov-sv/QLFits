# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

QLFits 4 is a macOS 12+ app with sandboxed QuickLook preview and thumbnail extensions for FITS, VOTable, Parquet and Avro files, in Swift. It replaces the QLFits 3 `.qlgenerator` plugin, which is in the git history up to `df6cf8b`.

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

Releases are made by `.github/workflows/release.yml` from a pushed tag, `v` and the `MARKETING_VERSION`, as drafts, signed ad hoc. The tests run on GitHub only then, and the version of Xcode is pinned there. Tags without the `v` are of QLFits 3.

The screenshots of the README are of `M51.fits` and `spec-0266-51602-0155.fits`, kept in `Samples`, which is not in git as the first is copyrighted. To get them again:

```sh
curl -fL -o Samples/M51.fits "https://archive.stsci.edu/cgi-bin/dss_search?v=poss2ukstu_red&r=13:29:52.7&d=%2B47:11:43&e=J2000&h=14&w=18&f=fits&c=none"
curl -fL -o Samples/spec-0266-51602-0155.fits "https://data.sdss.org/sas/dr17/sdss/spectro/redux/26/spectra/lite/0266/spec-0266-51602-0155.fits"
```

## Architecture

- `Vendor/cfitsio`: CFITSIO sources, built as a static library. The only change is in `ffgttb` of `getkey.c`, where three errors were compared and not assigned (`return(*status == BAD_NAXES)`): to be made again after an update, unless it has it. Swift sees only the short function names (`ffgpxvll`, not `fits_read_pixll`), the long ones being macros. Always pass a real `anynul` pointer: CFITSIO crashes on NaN pixels without it.
- `FITSKit`: everything that matters, shared by the extensions, the app and `fitsrender`.
  - `FITSFile` reads headers and data. Images are read in strips and averaged down, so memory does not depend on their size.
  - `OtherFormats.swift` reads VOTables, Parquet and Avro (`VOTable.swift`, `Parquet.swift`, `Avro.swift`, `Decompression.swift`) into `NewTable`s, which become a FITS file in the memory of CFITSIO (`NewTable.swift`), so the rest works as for any other. `FITSFile.isConverted` tells it, for the page to hide the made-up HDUs and headers; names, types and units come from the original. The readers are from the companion project `../FView`, with changes: only the first rows of large files are read (`isCut`), more checks against malformed files, no folders of files, and no macOS 13 calls. A new format only has to fill `NewColumn`s. Nothing read from a file may be trusted there: a wrong count is a crash in Swift.
  - `Plot.swift` decides whether an HDU is a spectrum, X-ray spectrum or light curve, from column names or the image axes. `SpectralAxis.swift` has the wavelength solutions (linear, log, SDSS `COEFF0`, IRAF multispec). New formats go here, with a test writing a synthetic file.
  - `Bands.swift` splits light curves by their filters, found by the name of the column, and has their colours. The rules for the columns are the same as in FView.
  - `PixelFile.swift` is for target pixel files and TESScut cutouts: the pixels of the star, the background as a plane in each image, and the light curve of these, as FView does. The page has the images as the planes of a cube.
  - `Alerts.swift` finds light curves in the lists of a cell, by the names of the columns, and the FITS files in the cells, as alerts have them; the first row stands for a table of many. From FView's `Lists.swift`. Points have marks (`Plot.Mark`), drawn by `Graph.shape` in the script too.
  - `DateAxis.swift` tells what the times of a light curve are as dates, by the name of their column or the header, as in FView; its script makes the ticks and the readout.
  - `Graph` lays a `Plot` out, choosing a range that ignores spikes and noisy ends but keeps emission lines, and outputs it as SVG or Core Graphics.
  - `PreviewPage` makes the HTML. It has to be complete without JavaScript: folding uses `<details>`, graphs are ready-made SVG.
  - `PreviewScript` adds cursor readout, zoom, grid and line markers to the graphs, from the `GraphData` embedded in the page. Scripts run in the preview panel (checked on macOS 15.8). It redraws graphs the way `Graph` does, so keep the two in step.
  - `ImageScript` does the cuts, zoom, readout, grids and spectral lines of images (the buttons for the lines are `lineControls` of `PreviewScript`, as for graphs), from `ImageData`: 16 bit codes of the reduced pixels, up to `interactivePixels` in a page, shared by the planes of a cube. Its `cutsScript` computes local cuts as `FITSPlane.limits` does, and a test compares the two. The colour maps are in `Colormap.swift`, and the script gets them from there. `SkyCoordinates` only parses the WCS, the projections are in the script. ATLAS files have the same distortion as SIP and TPV both; only the one named in CTYPE is to be applied, while astropy applies the two.
- `PreviewExtension`, `ThumbnailExtension`: thin wrappers.
- `App`: the settings window, and the file type declarations. The icon is drawn by `Scripts/make-icon.swift`.

Settings are the app's own `UserDefaults`, which the extensions read through a sandbox exception (`Extension.entitlements`) instead of an App Group, as that would need a developer team. Signing is ad hoc.

File types: extensions are declared in `App/Info.plist`, and types listed in `QLSupportedContentTypes` of both extensions. Other apps may claim FITS under types of their own (AstroImageJ does), and those have to be listed too. FITS is deliberately not declared as `public.image`, which Apple's own thumbnailer claims without being able to read FITS. `ThumbnailsAgent` caches which extension serves a type, so kill it (`-9`) after changing types. `.fits.gz` is seen by macOS as plain gzip unless such an app is installed.

ObjCFITSIO is GPL; do not copy its code here, to keep the project MIT.
