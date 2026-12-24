import AppKit

/// Whether a display shows an app in full screen, in a Space of its own: a video, a game or a
/// browser. Read from the window list, which needs no permission.
enum FullScreenSpace {
    struct Window {
        var layer: Int
        /// In the window server's coordinates, down from the main display's top.
        var bounds: CGRect
    }

    @MainActor
    static func isShown(on display: CGRect) -> Bool {
        guard let main = NSScreen.screens.first,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return false }
        let windows = list.compactMap { info -> Window? in
            guard let layer = info[kCGWindowLayer as String] as? Int,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return Window(layer: layer, bounds: rect)
        }
        let flipped = CGRect(x: display.minX, y: main.frame.maxY - display.maxY, width: display.width, height: display.height)
        return isShown(on: flipped, windows: windows)
    }

    /// An app's window reaches from the display's top to its bottom, where neither the menu bar nor
    /// the desktop is. With the menu bar set to hide, an ordinary window can be that tall too, but
    /// has the desktop behind it. Two apps side by side count as well.
    static func isShown(on display: CGRect, windows: [Window]) -> Bool {
        let here = windows.filter { display.intersects($0.bounds) }
        let ordinary = [CGWindowLevelForKey(.mainMenuWindow), CGWindowLevelForKey(.desktopIconWindow)].map(Int.init)
        return !here.contains { ordinary.contains($0.layer) }
            && here.contains { $0.layer == 0 && $0.bounds.minY == display.minY && $0.bounds.height == display.height }
    }
}
