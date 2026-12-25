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
    }
}

struct SettingsView: View {
    private static let defaults = RenderOptions()

    @AppStorage(RenderOptions.Key.expandHeaders) private var expandHeaders = defaults.expandHeaders
    @AppStorage(RenderOptions.Key.interval) private var interval = defaults.interval
    @AppStorage(RenderOptions.Key.stretch) private var stretch = defaults.stretch
    @AppStorage(RenderOptions.Key.inverted) private var inverted = defaults.inverted
    @AppStorage(RenderOptions.Key.thumbnailLabels) private var thumbnailLabels = defaults.thumbnailLabels

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("QLFits 4").font(.title2.bold())
            Text("Select a FITS file in the Finder and press space. This app only has to stay installed; it does not need to run.")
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
                Toggle("Dark objects on white", isOn: $inverted)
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
