# QLFits 4

QuickLook previews and thumbnails of FITS files, and of tables in VOTable, Parquet and Avro files, for macOS 12 and later: select a file in the Finder and press space.

This is a rewrite of [QLFits](https://github.com/onekiloparsec/QLFits) by Cédric Foellmi, whose QuickLook plugin no longer loads on current versions of macOS.

<img src="Resources/spectrum.png" width="49%" alt="Preview of an SDSS spectrum with markers of spectral lines"> <img src="Resources/image.jpg" width="49%" alt="Preview of an image of M51 with a grid of sky coordinates and arrows to the north and the east">

<sub>Data: SDSS DR17; Digitized Sky Survey, STScI.</sub>

## What it shows

- The full header of every HDU
- Images, including compressed ones, and cubes
- Spectra, with their wavelength axes:
  - 1D images with a linear or logarithmic axis, also in the old SDSS style
  - IRAF multispec, with linear, logarithmic, Chebyshev and Legendre dispersion functions
  - tables with wavelength and flux columns, either a value or a whole array per cell
  - two-dimensional spectra, shown as images
- X-ray (PHA) spectra, and light curves, with a colour for each filter
- Columns and first rows of tables, by column, with the format, unit and description of each, or by row, as tables usually are
- VOTable, Parquet and Avro files, with the descriptions of their columns, and the same spectra and light curves
- Target pixel files of Kepler and TESS, and cutouts of TESScut: the light curve of the star, in the pixels chosen by the pipeline or found around it, and the images
- Alerts of ZTF and Rubin, with their light curves, including the forced photometry and the limits, and their cutouts

Graphs show the values under the cursor. Drag to zoom, sideways for a range in wavelength or diagonally for a box, or pinch, and double-click to return. To move around, switch dragging to **Pan**, or hold Shift. Buttons above toggle the grid and the markers of common spectral lines, by groups or all at once, which may be shifted by a velocity or a redshift. Their wavelengths are those in vacuum if the file is known to use it, as SDSS does, and in air otherwise.

Spectra break where values are undefined. **Dates** shows the times of light curves as dates of the calendar, if it is known what they are counted from. They are not converted to UTC.

Images have controls above them:

- **Cuts and stretch**: drag the edges of the range on the histogram to change the contrast, or its middle for the brightness. **Local** makes the automatic cuts follow the part of the image in sight, and turning it off keeps them. Pixels out of the `DATASEC` of the header are not taken into account for the automatic cuts.
- **Colours**: grey, heat, and Viridis, Inferno, Magma, Plasma, Cividis, Cool, Blues and Coolwarm of matplotlib, any of them also inverted.
- **Zoom and pan**: drag or pinch over the image to zoom, and double-click to return. To move around, switch dragging to **Pan**, or hold Shift. Pinching outside of images and graphs zooms the whole page.
- **Coordinates**: the position, the value and the sky coordinates of the pixel under the cursor, pixel and sky grids, and arrows to the north and the east.
- **Two-dimensional spectra**: the wavelength under the cursor, and the same markers of spectral lines as for graphs, if the header has the wavelengths.
- **Cubes**: a slider for the planes, up to 200 evenly spread ones if there are more.

Large images are reduced by averaging, and in files of many only the first ones have the controls.

Of large tables only the first rows are read: 64 MB of a VOTable, or about three million values of a Parquet or Avro file. VOTables that keep their data in another file or in FITS, Avro files without their schema, and Parquet files compressed by LZO cannot be shown.

Extensions: fits, fit, fts, ft, fz, mt, imfits, imfit, uvfits, uvfit, pha, rmf, arf, rsp, pi, lc, evt, att, orb, and vot, votable, parquet, parq, pq, avro. Gzipped files (`.fits.gz`) are usually not recognised, as macOS takes them for plain gzip archives.

## Installation

Download `QLFits-….zip` from [Releases](https://github.com/karpov-sv/QLFits/releases), unpack it and move the app into `/Applications`. It is for both Apple silicon and Intel.

The app is not notarised by Apple, as that needs a paid developer account, so macOS does not open it, nor its previews, when it is downloaded. In Terminal, remove the mark that it was downloaded, and open the app once. macOS does not check the app then, so do this only with one from the page above:

```sh
xattr -dr com.apple.quarantine /Applications/QLFits4.app
open /Applications/QLFits4.app
```

Or try to open it, close the message, then go to **System Settings → Privacy & Security**, scroll down to **Security**, click **Open Anyway** and confirm. Either has to be done once for each version downloaded.

Building it takes Xcode and no account at all:

```sh
xcodebuild -project QLFits4.xcodeproj -scheme QLFits4 -configuration Release -derivedDataPath build/DerivedData build
ditto build/DerivedData/Build/Products/Release/QLFits4.app /Applications/QLFits4.app
open /Applications/QLFits4.app
```

The app has the settings, and does not need to keep running. They are the cuts, stretch and colours of images, inverted or not, which are also for thumbnails; object names on thumbnails; and whether previews open with all the headers expanded, local cuts, the grids, the arrows, dates on light curves, tables by row, or dragging set to pan. If previews do not appear, check that its extensions are enabled in System Settings, and that no other FITS previewer is.

## Updating the icons

macOS caches thumbnails, so existing files keep their old icons after installing the app or changing its settings. To regenerate them, press "Refresh Icons" in the app, or run the same commands by hand:

```sh
qlmanage -r cache
qlmanage -r
killall Finder
```

If files of some type still get no icons, the system process making the thumbnails may remember its choice from before the app was installed. It has to be restarted, followed by the commands above:

```sh
killall -9 com.apple.quicklook.ThumbnailsAgent
```

If some icons still do not change, check that "Show icon preview" is on in the view options of the folder (⌘J), and that `pluginkit -mvA | grep -i qlfits` lists both extensions. If it does not, open the app once.

## Releases

To make a release, set `MARKETING_VERSION` in `project.yml`, run `xcodegen`, commit and push, and then push a tag with the same version:

```sh
git tag v4.0.0 && git push origin v4.0.0
```

GitHub runs the tests, builds the app and makes a draft of the release, to be checked and published by hand.

## License

MIT, see [LICENSE](LICENSE). [CFITSIO](https://heasarc.gsfc.nasa.gov/fitsio/), included in `Vendor/cfitsio`, with one bug fixed in `getkey.c`, has [its own](Vendor/cfitsio/License.txt) permissive license.
