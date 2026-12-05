import Combine
import SwiftUI
import MetalKit
import UniformTypeIdentifiers
import ZIPFoundation

@main
struct KleptonIOSApp: App {
    var body: some Scene {
        WindowGroup {
            KLiOSRootView().preferredColorScheme(.dark)
        }
    }
}

struct KLiOSRootView: View {
    @StateObject private var tracking = KLiOSTracking()
    @StateObject private var controllers = KLiOSControllerHub()
    @State private var simulator = false
    @State private var yaw = 0.0
    @State private var pitch = 0.0
    @State private var handX = 0.0
    @State private var handY = 0.0
    @State private var handDepth = 0.55
    @State private var runtimeMessage = "Runtime is ready to configure"
    @State private var showPackageImporter = false
    @State private var packageMessage = "No Beat Saber APK imported"

    var body: some View {
        ScrollView {
        VStack(spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Klepton iOS").font(.title2.bold())
                    Text(tracking.status).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Label(simulator ? "SIMULATOR" : "SENSORS",
                      systemImage: simulator ? "slider.horizontal.3" : "sensor")
                    .font(.caption.bold()).padding(8)
                    .background(.white.opacity(0.08), in: Capsule())
            }

            KLiOSMetalPreview()
                .frame(maxWidth: .infinity)
                .frame(height: 260)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(alignment: .bottom) {
                    Text("SBS TEST PATTERN — guest eye textures not connected")
                        .font(.caption2.monospaced()).padding(7)
                        .background(.black.opacity(0.65), in: Capsule()).padding(10)
                }

            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Tracking").font(.headline)
                    Text("Head: \(tracking.trackingAvailable ? "6DoF active" : "simulated / unavailable")")
                    Text("Left hand: \(handSummary(0))")
                    Text("Right hand: \(handSummary(1))")
                    Toggle("Finger recognition", isOn: $tracking.handRecognitionEnabled)
                    Text("Vision depth is estimated; no Scene Depth dependency")
                        .font(.caption2).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Controllers").font(.headline)
                    ForEach(0..<2, id: \.self) { hand in
                        let state = controllers.states[hand]
                        VStack(alignment: .leading, spacing: 2) {
                            Text(hand == 0 ? "LEFT" : "RIGHT").font(.caption.bold())
                            Text(state.isConnected ? state.vendorName : "Not connected")
                            Text(state.hasIMU ? "IMU: yes" : "IMU: no — buttons/stick remain active")
                                .font(.caption2).foregroundStyle(.secondary)
                            Text(state.poseSource).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    Toggle("Controller simulator", isOn: Binding(
                        get: { controllers.simulationEnabled },
                        set: { controllers.setSimulation($0) }))
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.font(.caption)

            if simulator { simulatorPanel }

            HStack {
                Button("Import Beat Saber APK") { showPackageImporter = true }
                    .buttonStyle(.bordered)
                Toggle("Simulation controls", isOn: $simulator)
                    .onChange(of: simulator) { enabled in
                        tracking.setSimulationEnabled(enabled)
                        controllers.setSimulation(enabled)
                        updateSimulation()
                    }
                Spacer()
                Button("Boot C runtime") {
                    let resources = Bundle.main.bundlePath
                    let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].path
                    let result = KLiOSRuntimeBoot(resources, docs)
                    if result == 0 {
                        runtimeMessage = "Guest thread started (state: \(KLiOSRuntimeGuestState()))"
                        KLiOSSBSRenderer.current?.enableRuntimeCompositor()
                    } else {
                        runtimeMessage = KLiOSRuntimeStatus().map { String(cString: $0) } ?? "runtime unavailable"
                    }
                }.buttonStyle(.borderedProminent)
            }
            Text(packageMessage).font(.caption2).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(runtimeMessage).font(.caption2.monospaced()).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        }
        .background(Color.black)
        .fileImporter(isPresented: $showPackageImporter, allowedContentTypes: [UTType(filenameExtension: "apk") ?? .data], allowsMultipleSelection: false) { result in
            importBeatSaberAPK(result)
        }
        .onAppear {
            #if targetEnvironment(simulator)
            simulator = true
            tracking.setSimulationEnabled(true)
            controllers.setSimulation(true)
            updateSimulation()
            #else
            if !tracking.isSupported {
                simulator = true
                tracking.setSimulationEnabled(true)
                controllers.setSimulation(true)
                updateSimulation()
            } else {
                tracking.start()
            }
            #endif
            routeInputs()
        }
        .onReceive(tracking.$hands) { _ in routeInputs() }
        .onReceive(controllers.$states) { _ in routeInputs() }
        .onChange(of: yaw) { _ in updateSimulation() }
        .onChange(of: pitch) { _ in updateSimulation() }
        .onChange(of: handX) { _ in updateSimulation() }
        .onChange(of: handY) { _ in updateSimulation() }
        .onChange(of: handDepth) { _ in updateSimulation() }
    }


    /// Import an APK as a user-selected ZIP package. Keep the original APK for
    /// Android package queries and extract only its assets/ payload into the
    /// path expected by kl_app_configure. Native guest code is never loaded
    /// from Documents; translated Mach-O frameworks must be embedded at build time.
    private func importBeatSaberAPK(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            packageMessage = "Import failed: \(error.localizedDescription)"
        case .success(let urls):
            guard let source = urls.first else {
                packageMessage = "No package selected"
                return
            }
            let accessed = source.startAccessingSecurityScopedResource()
            defer { if accessed { source.stopAccessingSecurityScopedResource() } }
            let fm = FileManager.default
            let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let staging = docs.appendingPathComponent("beatsaber-import", isDirectory: true)
            let stagingAPK = staging.appendingPathComponent("beatsaber.apk")
            let stagingAssets = staging.appendingPathComponent("assets", isDirectory: true)
            do {
                if fm.fileExists(atPath: staging.path) { try fm.removeItem(at: staging) }
                try fm.createDirectory(at: stagingAssets, withIntermediateDirectories: true)
                try fm.copyItem(at: source, to: stagingAPK)
                guard let archive = Archive(url: stagingAPK, accessMode: .read) else {
                    throw NSError(domain: "KleptonImport", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "The selected file is not a readable APK/ZIP archive."])
                }
                var extracted = 0
                for entry in archive {
                    let parts = entry.path.split(separator: "/", omittingEmptySubsequences: true)
                    guard parts.first == "assets", !parts.contains("..") else { continue }
                    let relative = parts.dropFirst().joined(separator: "/")
                    if relative.isEmpty { continue }
                    let destination = stagingAssets.appendingPathComponent(
                        relative, isDirectory: entry.type == .directory
                    ).standardizedFileURL
                    let rootPath = stagingAssets.standardizedFileURL.path + "/"
                    guard destination.path.hasPrefix(rootPath) else { continue }
                    if entry.type == .directory {
                        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
                    } else if entry.type == .file {
                        try fm.createDirectory(at: destination.deletingLastPathComponent(),
                                               withIntermediateDirectories: true)
                        try archive.extract(entry, to: destination, skipCRC32: false)
                        extracted += 1
                    }
                }
                guard extracted > 0 else {
                    throw NSError(domain: "KleptonImport", code: 2,
                                  userInfo: [NSLocalizedDescriptionKey: "No assets/ files were found in this APK."])
                }
                let finalAssets = docs.appendingPathComponent("beatsaber/assets", isDirectory: true)
                let finalDirectory = finalAssets.deletingLastPathComponent()
                try fm.createDirectory(at: finalDirectory, withIntermediateDirectories: true)
                if fm.fileExists(atPath: finalDirectory.path) {
                    let oldAssets = finalDirectory.appendingPathComponent("assets", isDirectory: true)
                    if fm.fileExists(atPath: oldAssets.path) { try fm.removeItem(at: oldAssets) }
                }
                try fm.copyItem(at: stagingAssets, to: finalAssets)
                let finalAPK = docs.appendingPathComponent("beatsaber.apk")
                if fm.fileExists(atPath: finalAPK.path) { try fm.removeItem(at: finalAPK) }
                try fm.copyItem(at: stagingAPK, to: finalAPK)
                try? fm.removeItem(at: staging)
                packageMessage = "APK imported: \(source.lastPathComponent) — extracted \(extracted) assets files. Import OBB separately if this game build requires one."
            } catch {
                try? fm.removeItem(at: staging)
                packageMessage = "Import failed: \(error.localizedDescription)"
            }
        }
    }

    private var simulatorPanel: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Simulator input").font(.headline)
                Spacer()
                Text("No sensor / IMU required").font(.caption2).foregroundStyle(.secondary)
            }
            slider("Head yaw", value: $yaw, range: -180...180, suffix: "°")
            slider("Head pitch", value: $pitch, range: -80...80, suffix: "°")
            slider("Hand X", value: $handX, range: -0.35...0.35, suffix: "m")
            slider("Hand Y", value: $handY, range: -0.25...0.25, suffix: "m")
            slider("Hand depth prior", value: $handDepth, range: 0.2...1.2, suffix: "m")
            HStack {
                Button("Left X") { controllers.setSimulationButton(hand: 0, bit: 0x100, pressed: true) }
                Button("Right A") { controllers.setSimulationButton(hand: 1, bit: 0x1, pressed: true) }
                Button("Release all") {
                    controllers.setSimulationButton(hand: 0, bit: 0xffff_ffff, pressed: false)
                    controllers.setSimulationButton(hand: 1, bit: 0xffff_ffff, pressed: false)
                }
            }.buttonStyle(.bordered)
        }
        .font(.caption).padding(10)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    private func slider(_ title: String, value: Binding<Double>,
                        range: ClosedRange<Double>, suffix: String) -> some View {
        HStack(spacing: 8) {
            Text(title).frame(width: 112, alignment: .leading)
            Slider(value: value, in: range)
            Text(String(format: "%.2f%@", value.wrappedValue, suffix))
                .monospacedDigit().frame(width: 62, alignment: .trailing)
        }
    }

    private func updateSimulation() {
        guard simulator else { return }
        tracking.setSimulatedPose(yawDegrees: Float(yaw), pitchDegrees: Float(pitch),
                                  handOffset: SIMD2<Float>(Float(handX), Float(handY)),
                                  depth: Float(handDepth))
    }

    /// Hand tracking supplies position/skeleton; controller IMU, when present,
    /// overrides only orientation. Without an IMU, optical palm orientation is
    /// used. Controller buttons remain an independent stream in either case.
    private func routeInputs() {
        for hand in 0..<2 {
            let optical = tracking.hands[hand].wristPose
            let controller = controllers.states[hand]
            if let optical {
                let orientation = controller.hasIMU
                    ? (controller.orientation ?? optical.orientation)
                    : optical.orientation
                let p = optical.position
                let pose = KLiOSPose7(px: p.x, py: p.y, pz: p.z,
                                      qx: orientation.imag.x, qy: orientation.imag.y,
                                      qz: orientation.imag.z, qw: orientation.real)
                KLiOSRuntimeSetControllerPose(Int32(hand), pose)
            }
            KLiOSRuntimeSetControllerInput(Int32(hand), controller.buttons,
                                           controller.touches, controller.indexTrigger,
                                           controller.handTrigger, controller.stick.x,
                                           controller.stick.y)
        }
    }

    private func handSummary(_ index: Int) -> String {
        let hand = tracking.hands[index]
        return hand.isTracked ? "\(hand.joints.count) joints" : "not detected"
    }
}

private struct KLiOSMetalPreview: UIViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.backgroundColor = .black
        context.coordinator.renderer = KLiOSSBSRenderer(view: view)
        return view
    }
    func updateUIView(_ uiView: MTKView, context: Context) {}
    final class Coordinator { var renderer: KLiOSSBSRenderer? }
}
