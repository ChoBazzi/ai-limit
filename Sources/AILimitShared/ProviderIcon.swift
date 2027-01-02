import SwiftUI
import WidgetKit

/// A service's own mark, from `ProviderMarks.xcassets` in the app and the widget extension.
/// The marks are trademarks: never tint, crop or redraw them, and show the service name nearby.
public struct ProviderIcon: View {
    /// OpenAI's file includes its clear space; scaling matches the other marks without cropping it.
    private static func scale(_ provider: ProviderID) -> CGFloat { provider == .codex ? 1.4 : 1 }
    private static func assetName(_ provider: ProviderID) -> String { "provider-\(provider.rawValue)" }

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
