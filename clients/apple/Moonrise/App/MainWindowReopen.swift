import Foundation

/// Getting the Mac's main window back: the Window menu's item for it (⌘0) and a click on the
/// Dock icon. Closing the main window leaves the app running with no window, and both must bring
/// it back, as the one window it was (never a second one beside it). Plain rules here, so the
/// unit tests check them on any platform; MacWindow (MacSupport.swift) carries them out.
enum MainWindowReopen: Equatable {
    /// The window was closed: make a new one.
    case openNew
    /// It is in the Dock: put it back on screen.
    case unminimize
    /// It is open: bring it to the front.
    case bringToFront
    /// Leave it to the system (a Dock click while windows show).
    case nothing

    /// The main window's scene id (MoonriseApp's WindowGroup), what the Mac opens again.
    static let sceneID = "main"

    /// The main window as it is now; nil once it has been closed.
    struct Window: Equatable {
        var minimized: Bool
    }

    /// The Window menu's item for the main window.
    static func menuItem(main: Window?) -> MainWindowReopen {
        guard let main else { return .openNew }
        return main.minimized ? .unminimize : .bringToFront
    }

    /// A click on the Dock icon. A closed main window comes back even while another window (Settings)
    /// shows; with the main window on screen the system does what it always does.
    static func dockClick(main: Window?, hasVisibleWindows: Bool) -> MainWindowReopen {
        guard let main else { return .openNew }
        if hasVisibleWindows { return .nothing }
        return main.minimized ? .unminimize : .bringToFront
    }
}
