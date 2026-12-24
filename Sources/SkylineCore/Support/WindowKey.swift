import Foundation

/// What a key pressed in the main window does before the focused view gets it. Space has played the radar from
/// anywhere in the window since L10; ← and → step it the same way, ⌘+ and ⌘− zoom its map, and ↑ and ↓ walk the
/// city search results.
///
/// The app's key monitor only reads the event and the window into `Press` and `Context`. The rules are here, so
/// the one that matters most is tested: a key is left alone wherever it already means something.
public enum WindowKey: Equatable, Sendable {
    case toggleRadarPlay
    /// One frame back (−1) or forward (+1).
    case stepRadar(Int)
    /// The factor for the map's `zoom(by:)`: below 1 zooms in.
    case zoomRadar(Double)
    /// One search result up (−1) or down (+1).
    case moveSearchHighlight(Int)

    public static let zoomInFactor = 0.5
    public static let zoomOutFactor = 2.0

    /// Virtual key codes. They name the key's place on the keyboard, so they hold on every layout.
    public enum Code {
        public static let space: UInt16 = 49
        public static let leftArrow: UInt16 = 123
        public static let rightArrow: UInt16 = 124
        public static let downArrow: UInt16 = 125
        public static let upArrow: UInt16 = 126
    }

    public struct Press: Equatable, Sendable {
        public var keyCode: UInt16
        /// What the key types with Shift alone applied ("=", or "+" with Shift held).
        public var characters: String
        public var command: Bool
        public var option: Bool
        public var control: Bool
        public var shift: Bool
        public var isRepeat: Bool

        public init(keyCode: UInt16, characters: String = "", command: Bool = false, option: Bool = false,
                    control: Bool = false, shift: Bool = false, isRepeat: Bool = false) {
            self.keyCode = keyCode; self.characters = characters; self.command = command; self.option = option
            self.control = control; self.shift = shift; self.isRepeat = isRepeat
        }
    }

    public struct Context: Equatable, Sendable {
        /// A city is selected.
        public var hasSelection: Bool
        /// A text field or text view has the keyboard.
        public var isEditingText: Bool
        /// That field is the city search.
        public var isEditingSearch: Bool
        /// A control that takes Space and the arrows itself has the keyboard: a slider, a segmented control or a
        /// button reached with keyboard navigation.
        public var controlHasFocus: Bool
        /// A chart is being scrubbed with ← and →.
        public var chartHasFocus: Bool
        /// The big radar map and its timeline are on screen.
        public var radarOnScreen: Bool
        public var radarFrames: Int
        public var searchResults: Int

        public init(hasSelection: Bool = true, isEditingText: Bool = false, isEditingSearch: Bool = false,
                    controlHasFocus: Bool = false, chartHasFocus: Bool = false, radarOnScreen: Bool = false,
                    radarFrames: Int = 0, searchResults: Int = 0) {
            self.hasSelection = hasSelection; self.isEditingText = isEditingText
            self.isEditingSearch = isEditingSearch; self.controlHasFocus = controlHasFocus
            self.chartHasFocus = chartHasFocus; self.radarOnScreen = radarOnScreen
            self.radarFrames = radarFrames; self.searchResults = searchResults
        }
    }

    /// Nil leaves the key to whatever has the keyboard.
    public static func action(for press: Press, in context: Context) -> WindowKey? {
        let plain = !press.command && !press.option && !press.control && !press.shift
        // Typing, and a focused control, keep Space and the arrows.
        let free = !context.isEditingText && !context.controlHasFocus
        switch press.keyCode {
        case Code.space where plain:
            // Not on repeat: a held Space would start and stop the loop many times a second.
            return free && !press.isRepeat && context.hasSelection ? .toggleRadarPlay : nil
        case Code.leftArrow where plain, Code.rightArrow where plain:
            // Only with the timeline on screen and something to step through. A held arrow keeps stepping.
            guard free, !context.chartHasFocus, context.radarOnScreen, context.radarFrames > 1 else { return nil }
            return .stepRadar(press.keyCode == Code.leftArrow ? -1 : 1)
        case Code.upArrow where plain, Code.downArrow where plain:
            // In the search field with results under it. Anywhere else ↑ and ↓ move between cities, or the cursor.
            guard context.isEditingSearch, context.searchResults > 0 else { return nil }
            return .moveSearchHighlight(press.keyCode == Code.upArrow ? -1 : 1)
        default:
            // ⌘+ is ⌘⇧= on a US keyboard, so ⌘= counts as well, as it does in Safari and Maps.
            guard press.command, !press.option, !press.control, context.radarOnScreen else { return nil }
            switch press.characters {
            case "+", "=": return .zoomRadar(zoomInFactor)
            case "-": return .zoomRadar(zoomOutFactor)
            default: return nil
            }
        }
    }
}
