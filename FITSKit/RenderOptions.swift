import Foundation

/// What dragging over an image or a graph does.
public enum DragMode: String, CaseIterable {
    case zoom, pan
}

/// What goes down the page in tables: the columns, each with its first values, or the rows.
public enum TableLayout: String, CaseIterable {
    case columns, rows
}

/// What the user can change in the app; the extensions read it from the app's preferences.
public struct RenderOptions {
    public enum Key {
        public static let expandHeaders = "expandHeaders"
        public static let interval = "interval"
        public static let stretch = "stretch"
        public static let inverted = "inverted"
        public static let colours = "colours"
        public static let localCuts = "localCuts"
        public static let pixelGrid = "pixelGrid"
        public static let skyGrid = "skyGrid"
        public static let compass = "compass"
        public static let drag = "drag"
        public static let dates = "dates"
        public static let tables = "tables"
        public static let thumbnailLabels = "thumbnailLabels"
    }

    /// Show all headers open, and not only those of HDUs with nothing else to show.
    public var expandHeaders = false
    public var interval = DisplayInterval.zscale
    public var stretch = DisplayStretch.linear
    public var inverted = false
    public var colours = Colormap.grey
    /// The rest is only how the controls are at first.
    public var localCuts = false
    public var pixelGrid = false
    public var skyGrid = false
    public var compass = false
    public var drag = DragMode.zoom
    public var dates = false
    public var tables = TableLayout.columns
    public var thumbnailLabels = true

    /// Neither the page nor the wait should grow without limit for files of hundreds of extensions.
    public var maxHDUs = 50
    public var maxImages = 12
    public var imageSize = 1200
    /// The first images come with their pixels, to change their look in the page, and larger.
    public var interactiveImageSize = 2048
    public var interactivePixels = 4_000_000
    /// Of all the tables together, past the few first rows that each of them has.
    public var tableCells = 10_000

    public init() {}

    public init(defaults: UserDefaults?) {
        self.init()
        guard let defaults = defaults else { return }
        if defaults.object(forKey: Key.expandHeaders) != nil { expandHeaders = defaults.bool(forKey: Key.expandHeaders) }
        if defaults.object(forKey: Key.thumbnailLabels) != nil { thumbnailLabels = defaults.bool(forKey: Key.thumbnailLabels) }
        inverted = defaults.bool(forKey: Key.inverted)
        localCuts = defaults.bool(forKey: Key.localCuts)
        pixelGrid = defaults.bool(forKey: Key.pixelGrid)
        skyGrid = defaults.bool(forKey: Key.skyGrid)
        compass = defaults.bool(forKey: Key.compass)
        dates = defaults.bool(forKey: Key.dates)
        tables = defaults.string(forKey: Key.tables).flatMap(TableLayout.init) ?? tables
        colours = defaults.string(forKey: Key.colours).flatMap(Colormap.init) ?? colours
        drag = defaults.string(forKey: Key.drag).flatMap(DragMode.init) ?? drag
        interval = defaults.string(forKey: Key.interval).flatMap(DisplayInterval.init) ?? interval
        stretch = defaults.string(forKey: Key.stretch).flatMap(DisplayStretch.init) ?? stretch
    }

    /// The options set in the app, as seen from one of its extensions.
    public static func fromApp() -> RenderOptions {
        let id = Bundle.main.object(forInfoDictionaryKey: "AppBundleID") as? String
        return RenderOptions(defaults: id.flatMap(UserDefaults.init(suiteName:)))
    }
}
