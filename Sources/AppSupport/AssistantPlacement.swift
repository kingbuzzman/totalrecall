package import CoreGraphics
import Foundation

/// Where the assistant's window opens, with each recording, as set in Settings › Assistant: in a corner, or the middle
/// of the top or bottom edge, of a display, a little in from its edges, inside its visible area, below the menu bar and
/// clear of the Dock. From there it is dragged wherever the user likes.
package struct AssistantPlacement: Equatable, Sendable, Codable {
    package enum Anchor: String, CaseIterable, Sendable, Codable {
        case topRight
        case topCenter
        case topLeft
        case bottomRight
        case bottomCenter
        case bottomLeft

        package var title: String {
            switch self {
            case .topRight: "Top Right"
            case .topCenter: "Top Center"
            case .topLeft: "Top Left"
            case .bottomRight: "Bottom Right"
            case .bottomCenter: "Bottom Center"
            case .bottomLeft: "Bottom Left"
            }
        }

        var isTop: Bool { self == .topRight || self == .topCenter || self == .topLeft }
    }

    package var anchor = Anchor.topRight
    /// The display's name, as macOS gives it; "" for the main one, which has the menu bar.
    package var display = ""

    /// How far in from the display's edges it opens.
    package static let margin: CGFloat = 16

    package init() {}

    /// Where a window `size` big opens on a display whose visible area is `screen`.
    package func frame(of size: CGSize, in screen: CGRect) -> CGRect {
        let left: CGFloat =
            switch anchor {
            case .topLeft, .bottomLeft: screen.minX + Self.margin
            case .topCenter, .bottomCenter: screen.midX - size.width / 2
            case .topRight, .bottomRight: screen.maxX - Self.margin - size.width
            }
        let bottom = anchor.isTop ? screen.maxY - Self.margin - size.height : screen.minY + Self.margin
        return Self.kept(CGRect(origin: CGPoint(x: left, y: bottom), size: size), on: screen)
    }

    /// `frame`, as it is now, wherever it was dragged, `change` taller, or shorter: down from its top when it opens at
    /// the top, up from its bottom when at the bottom; kept on the display.
    package func resizing(_ frame: CGRect, by change: CGFloat, on screen: CGRect) -> CGRect {
        var resized = frame
        resized.size.height = max(0, frame.height + change)
        if anchor.isTop { resized.origin.y -= resized.height - frame.height }
        return Self.kept(resized, on: screen)
    }

    /// `frame` moved onto `screen`, as much of it as fits.
    private static func kept(_ frame: CGRect, on screen: CGRect) -> CGRect {
        var kept = frame
        kept.size.width = min(frame.width, screen.width)
        kept.size.height = min(frame.height, screen.height)
        kept.origin.x = min(max(frame.minX, screen.minX), screen.maxX - kept.width)
        kept.origin.y = min(max(frame.minY, screen.minY), screen.maxY - kept.height)
        return kept
    }

    /// From how `plist` saves it; the defaults for anything missing.
    package init(plist saved: Any?) {
        guard let saved, PropertyListSerialization.propertyList(saved, isValidFor: .binary),
            let data = try? PropertyListSerialization.data(fromPropertyList: saved, format: .binary, options: 0),
            let placement = try? PropertyListDecoder().decode(Self.self, from: data)
        else {
            self.init()
            return
        }
        self = placement
    }

    /// As a dictionary, which the settings file shows as it is, to be read there.
    package var plist: [String: Any] {
        guard let data = try? PropertyListEncoder().encode(self),
            let saved = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return [:] }
        return saved
    }

    package init(from decoder: any Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        anchor = try values.decodeIfPresent(Anchor.self, forKey: .anchor) ?? anchor
        display = try values.decodeIfPresent(String.self, forKey: .display) ?? display
    }
}
