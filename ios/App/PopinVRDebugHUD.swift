import SwiftUI
import UIKit

extension Notification.Name {
    static let popinVRToggleDebugHUD = Notification.Name("dev.popinvr.toggle-debug-hud")
}

/// A transparent three-finger tap recognizer. It deliberately does not draw
/// anything and does not cancel the Metal view's touches.
struct TripleFingerTapCatcher: UIViewRepresentable {
    let onTripleTap: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onTripleTap: onTripleTap) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = true
        let recognizer = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleTripleTap)
        )
        recognizer.numberOfTouchesRequired = 3
        recognizer.numberOfTapsRequired = 1
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        view.addGestureRecognizer(recognizer)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onTripleTap = onTripleTap
    }

    final class Coordinator: NSObject {
        var onTripleTap: () -> Void
        init(onTripleTap: @escaping () -> Void) { self.onTripleTap = onTripleTap }
        @objc func handleTripleTap() { onTripleTap() }
    }
}

/// Invisible in normal VR mode. A three-finger tap reveals diagnostics and
/// the exit control; a second three-finger tap hides the entire panel.
struct PopinVRDebugHUD: View {
    let headPose: PopinVRHeadPose?
    let handCount: Int
    let jointCount: Int
    let trackingState: String
    let onExit: () -> Void

    @State private var isVisible = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            if isVisible {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("POPINVR DEBUG")
                            .font(.system(size: 11, weight: .black, design: .monospaced))
                            .tracking(1.1)
                        Spacer()
                        Button(action: onExit) {
                            Label("Exit VR", systemImage: "xmark")
                                .font(.system(size: 11, weight: .bold))
                        }
                    }
                    Text("Tracking: \(trackingState)")
                    Text("Head pose: \(headPose == nil ? "waiting" : "live")")
                    Text("Hands: \(handCount)  ·  OpenXR joints: \(jointCount)")
                    Text("Debug HUD: three-finger tap to hide")
                        .foregroundStyle(.cyan)
                }
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.white)
                .padding(14)
                .frame(maxWidth: 300, alignment: .leading)
                .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(.cyan.opacity(0.45), lineWidth: 1))
                .padding(16)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(isVisible)
        .onReceive(NotificationCenter.default.publisher(for: .popinVRToggleDebugHUD)) { _ in
            withAnimation(.easeInOut(duration: 0.16)) { isVisible.toggle() }
        }
    }
}
