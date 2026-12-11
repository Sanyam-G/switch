import AppKit
import SwiftUI

/// The picker's background: the Background setting's material with the theme's tint over it.
struct PickerBackdrop: View {
    let blur: SwitchPreferences.BackgroundBlur
    /// The panel blurs the desktop behind its window; the preview in Settings blurs what's inside its own.
    var behindWindow = true
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ZStack {
            material
            Theme.pickerTint.opacity(Theme.pickerTintOpacity(blur, increasedContrast: contrast == .increased))
        }
    }

    @ViewBuilder
    private var material: some View {
        #if DEBUG
        if behindWindow && DebugSnapshot.isRendering {
            Color.clear // offscreen it draws flat grey; DebugSnapshot draws a stand-in under the panel
        } else {
            systemMaterial
        }
        #else
        systemMaterial
        #endif
    }

    @ViewBuilder
    private var systemMaterial: some View {
        // SwiftUI materials don't sample behind the panel pre-Tahoe (#81).
        if #available(macOS 26.0, *) {
            Rectangle().fill(blur.material)
        } else if behindWindow {
            VisualEffectBackdrop(material: blur.nsMaterial, blendingMode: .behindWindow)
        } else {
            Rectangle().fill(blur.material)
        }
    }
}

struct VisualEffectBackdrop: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = blendingMode
        v.state = .active
        v.isEmphasized = true
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}
