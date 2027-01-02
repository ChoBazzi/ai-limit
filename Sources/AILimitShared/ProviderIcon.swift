import AppKit
import SwiftUI
import WidgetKit

/// A service's own mark, from `ProviderMarks.xcassets` in the app and the widget extension.
/// The marks are trademarks: never tint, crop or redraw them, and show the service name nearby.
public struct ProviderIcon: View {
    /// OpenAI's file includes its clear space; scaling matches the other marks without cropping it.
    private static func scale(_ provider: ProviderID) -> CGFloat { provider == .codex ? 1.4 : 1 }
    private static func assetName(_ provider: ProviderID) -> String { "provider-\(provider.rawValue)" }

    /// The mark for the menu bar, which ignores SwiftUI sizing and follows the wallpaper rather than
    /// the app theme. Drawing on demand picks the light or dark file for wherever it is shown.
    public static func menuBarImage(_ provider: ProviderID, size: CGFloat) -> NSImage? {
        guard let mark = NSImage(named: assetName(provider)), mark.size.width > 0, mark.size.height > 0 else { return nil }
        let fit = size * scale(provider) / max(mark.size.width, mark.size.height)
        let drawn = NSSize(width: mark.size.width * fit, height: mark.size.height * fit)
        return NSImage(size: NSSize(width: size, height: size), flipped: false) { bounds in
            mark.draw(in: NSRect(x: bounds.midX - drawn.width / 2, y: bounds.midY - drawn.height / 2, width: drawn.width, height: drawn.height))
            return true
        }
    }

    private let provider: ProviderID
    private let size: CGFloat
    public init(_ provider: ProviderID, size: CGFloat) {
        self.provider = provider
        self.size = size
    }
    public var body: some View {
        mark.scaledToFit()
            .scaleEffect(Self.scale(provider))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
    @ViewBuilder private var mark: some View {
        let image = Image(Self.assetName(provider)).resizable()
        if #available(macOS 15, *) {
            // A tinted widget would otherwise flatten the marks that have a background.
            image.widgetAccentedRenderingMode(.fullColor)
        } else {
            image
        }
    }
}
