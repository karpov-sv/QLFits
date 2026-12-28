import FITSKit
import SwiftUI

@main
struct QLFitsApp: App {
    var body: some Scene {
        WindowGroup {
            SettingsView()
        }
        .windowStyle(.hiddenTitleBar)
        .commands { CommandGroup(replacing: .newItem) {} }
        .fittingContent()
    }
}

private extension Scene {
    /// Keeps the window at the size of what is in it, where the system can.
    func fittingContent() -> some Scene {
        if #available(macOS 13, *) {
            return windowResizability(.contentSize)
        } else {
            return self
        }
    }
}

struct SettingsView: View {
    private static let defaults = RenderOptions()

    @AppStorage(RenderOptions.Key.expandHeaders) private var expandHeaders = defaults.expandHeaders
    @AppStorage(RenderOptions.Key.interval) private var interval = defaults.interval
    @AppStorage(RenderOptions.Key.stretch) private var stretch = defaults.stretch
    @AppStorage(RenderOptions.Key.inverted) private var inverted = defaults.inverted
    @AppStorage(RenderOptions.Key.colours) private var colours = defaults.colours
    @AppStorage(RenderOptions.Key.localCuts) private var localCuts = defaults.localCuts
    @AppStorage(RenderOptions.Key.pixelGrid) private var pixelGrid = defaults.pixelGrid
    @AppStorage(RenderOptions.Key.skyGrid) private var skyGrid = defaults.skyGrid
    @AppStorage(RenderOptions.Key.compass) private var compass = defaults.compass
    @AppStorage(RenderOptions.Key.drag) private var drag = defaults.drag
    @AppStorage(RenderOptions.Key.dates) private var dates = defaults.dates
    @AppStorage(RenderOptions.Key.tables) private var tables = defaults.tables
    @AppStorage(RenderOptions.Key.thumbnailLabels) private var thumbnailLabels = defaults.thumbnailLabels

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("QLFits 4").font(.title2.bold())
            Text("Select a FITS, VOTable, Parquet or Avro file in the Finder and press space. This app only has to stay installed; it does not need to run.")
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Form {
                Toggle("Show all headers expanded", isOn: $expandHeaders)
                Toggle("Show object names on thumbnails", isOn: $thumbnailLabels)
                Picker("Image range:", selection: $interval) {
                    Text("zscale").tag(DisplayInterval.zscale)
                    Text("99%").tag(DisplayInterval.percentile)
                    Text("Full").tag(DisplayInterval.minmax)
                }
                Picker("Image stretch:", selection: $stretch) {
                    Text("Linear").tag(DisplayStretch.linear)
                    Text("Square root").tag(DisplayStretch.sqrt)
                    Text("Asinh").tag(DisplayStretch.asinh)
                    Text("Log").tag(DisplayStretch.log)
                }
                Picker("Image colours:", selection: $colours) {
                    ForEach(Colormap.allCases, id: \.self) { Text($0.rawValue) }
                }
                Toggle("Invert the colours", isOn: $inverted)
            }
            Divider()
            Text("When a preview opens").font(.headline)
            Form {
                Picker("Dragging:", selection: $drag) {
                    Text("Zooms").tag(DragMode.zoom)
                    Text("Pans").tag(DragMode.pan)
                }
                Picker("Tables:", selection: $tables) {
                    Text("By column").tag(TableLayout.columns)
                    Text("By row").tag(TableLayout.rows)
                }
                Toggle("Local cuts when zoomed in", isOn: $localCuts)
                Toggle("Sky grid", isOn: $skyGrid)
                Toggle("Arrows to the north and the east", isOn: $compass)
                Toggle("Pixel grid", isOn: $pixelGrid)
                Toggle("Dates on light curves", isOn: $dates)
            }
            VStack(alignment: .leading, spacing: 4) {
                Button("Refresh Icons") { IconCache.refresh() }
                Text("Existing icons keep their old look until refreshed. This restarts the Finder.")
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            Text("If nothing happens, enable both QLFits 4 extensions in System Settings, and disable other FITS previewers there.")
                .font(.callout)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        .frame(width: 420)
    }
}
