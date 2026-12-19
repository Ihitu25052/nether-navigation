import ReplayKit
import SwiftUI

/// Apple's button that starts the screen broadcast into our extension (iOS shows its own confirmation).
/// Its own icon is dark and vanishes on the dark bar, so it gets a red record symbol.
struct BroadcastPicker: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let v = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        v.preferredExtension = (Bundle.main.bundleIdentifier ?? "local.nethernav.app") + ".broadcast"
        v.showsMicrophoneButton = false
        style(v)
        return v
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) { style(uiView) }

    private func style(_ v: RPSystemBroadcastPickerView) {
        let icon = UIImage(systemName: "record.circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 30))?
            .withTintColor(.systemRed, renderingMode: .alwaysOriginal)
        for case let b as UIButton in v.subviews {
            b.setImage(icon, for: .normal)
            b.accessibilityLabel = "Phát màn hình cho Nether Nav"
        }
    }
}
