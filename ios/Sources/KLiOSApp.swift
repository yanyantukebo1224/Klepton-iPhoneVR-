import Combine
import SwiftUI
import MetalKit
import UniformTypeIdentifiers
import ZIPFoundation

@main
struct KleptonIOSApp: App {
    var body: some Scene {
        WindowGroup {
            KLiOSRootView()
                .preferredColorScheme(.dark)
        }
    }
}

// MARK: - Imported package library

private struct KLiOSLibraryItem: Codable, Identifiable {
    var id: String
    var title: String
    var fileName: String
    var kind: String
    var detail: String
    var folderName: String
    var importedAt: Date
}

private struct KLiOSGameTarget: Identifiable {
    let id: String
    let title: String
    let engine: String
    let entry: String
    let tree: String
    let apk: String
    let obb: String
    let kind: String

    var isFolderFed: Bool { ["native", "gles3jni", "sdl2"].contains(kind) }
}

@MainActor
private final class KLiOSLibrary: ObservableObject {
    @Published private(set) var items: [KLiOSLibraryItem] = []
    private let fm = FileManager.default

    private var documents: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    private var libraryRoot: URL {
        documents.appendingPathComponent("KleptonLibrary", isDirectory: true)
    }
    private var indexURL: URL {
        libraryRoot.appendingPathComponent("library.json")
    }

    init() {
        try? fm.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: indexURL),
           let decoded = try? JSONDecoder().decode([KLiOSLibraryItem].self, from: data) {
            items = decoded.sorted { $0.importedAt > $1.importedAt }
        }
    }

    func importFiles(_ urls: [URL]) {
        for source in urls {
            let accessed = source.startAccessingSecurityScopedResource()
            defer { if accessed { source.stopAccessingSecurityScopedResource() } }
            let ext = source.pathExtension.lowercased()
            guard ["apk", "obb", "zip"].contains(ext) else { continue }

            let id = UUID().uuidString
            let folderName = id
            let folder = libraryRoot.appendingPathComponent(folderName, isDirectory: true)
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                let stored = folder.appendingPathComponent(source.lastPathComponent)
                try fm.copyItem(at: source, to: stored)

                var extracted = 0
                if ext == "apk" || ext == "zip",
                   let archive = Archive(url: stored, accessMode: .read) {
                    let payload = folder.appendingPathComponent("payload", isDirectory: true)
                    try fm.createDirectory(at: payload, withIntermediateDirectories: true)
                    for entry in archive {
                        let normalized = entry.path
                        let parts = normalized.split(separator: "/", omittingEmptySubsequences: true)
                        guard !parts.isEmpty, !parts.contains(".."),
                              !normalized.hasPrefix("/") else { continue }
                        let isAPKPayload = ext == "apk"
                            ? (normalized.hasPrefix("assets/") || normalized.hasPrefix("lib/arm64-v8a/"))
                            : true
                        guard isAPKPayload else { continue }
                        let destination = payload.appendingPathComponent(normalized).standardizedFileURL
                        let root = payload.standardizedFileURL.path + "/"
                        guard destination.path.hasPrefix(root) else { continue }
                        if entry.type == .directory {
                            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
                        } else if entry.type == .file {
                            try fm.createDirectory(at: destination.deletingLastPathComponent(),
                                                   withIntermediateDirectories: true)
                            _ = try archive.extract(entry, to: destination, skipCRC32: false)
                            extracted += 1
                        }
                    }
                } else if ext == "obb" {
                    let obb = folder.appendingPathComponent("obb", isDirectory: true)
                    try fm.createDirectory(at: obb, withIntermediateDirectories: true)
                    try fm.copyItem(at: stored, to: obb.appendingPathComponent(source.lastPathComponent))
                }

                let lower = source.lastPathComponent.lowercased()
                let isQuestCraft = lower.contains("questcraft") || lower.contains("qcxr") ||
                                   lower.contains("pojlib")
                let kind = ext.uppercased()
                let detail: String
                if isQuestCraft {
                    detail = "QuestCraft Android launcher detected. Stored safely; iOS Java/JNI port is not yet integrated."
                } else if ext == "apk" {
                    detail = "APK imported. Assets and arm64-v8a libraries indexed as data; a matching signed iOS translation is still required."
                } else if ext == "obb" {
                    detail = "OBB data imported. It is not executable code."
                } else {
                    detail = "Archive imported. Assign it to a compatible game profile before launch."
                }
                let item = KLiOSLibraryItem(
                    id: id,
                    title: source.deletingPathExtension().lastPathComponent,
                    fileName: source.lastPathComponent,
                    kind: kind,
                    detail: "\(detail) Extracted files: \(extracted)",
                    folderName: folderName,
                    importedAt: Date()
                )
                items.insert(item, at: 0)
                persist()
            } catch {
                try? fm.removeItem(at: folder)
            }
        }
    }

    func stage(_ item: KLiOSLibraryItem, for target: KLiOSGameTarget) throws -> String {
        let sourceFolder = libraryRoot.appendingPathComponent(item.folderName, isDirectory: true)
        let lower = item.fileName.lowercased()
        if lower.contains("questcraft") || lower.contains("qcxr") || lower.contains("pojlib") {
            throw NSError(domain: "KLiOSLibrary", code: 10,
                          userInfo: [NSLocalizedDescriptionKey:
                            "QuestCraft is an Android Java launcher. Its iOS JVM/JNI/LWJGL port is not available yet; this APK cannot be staged as a native guest."])
        }

        if item.kind == "APK" {
            let sourceAPK = sourceFolder.appendingPathComponent(item.fileName)
            let sourceAssets = sourceFolder.appendingPathComponent("payload/assets", isDirectory: true)
            let targetRoot = documents.appendingPathComponent(target.tree, isDirectory: true)
            let targetAPK = targetRoot.appendingPathComponent(target.apk)
            let targetAssets = targetRoot.appendingPathComponent("assets", isDirectory: true)
            try fm.createDirectory(at: targetRoot, withIntermediateDirectories: true)

            var assetsIsDirectory: ObjCBool = false
            let hasAssets = fm.fileExists(atPath: sourceAssets.path, isDirectory: &assetsIsDirectory)
                && assetsIsDirectory.boolValue
            if !hasAssets && !target.isFolderFed {
                throw NSError(domain: "KLiOSLibrary", code: 11,
                              userInfo: [NSLocalizedDescriptionKey:
                                "This APK has no assets/ directory required by the selected runtime profile."])
            }
            if fm.fileExists(atPath: targetAPK.path) { try fm.removeItem(at: targetAPK) }
            if fm.fileExists(atPath: targetAssets.path) { try fm.removeItem(at: targetAssets) }
            try fm.copyItem(at: sourceAPK, to: targetAPK)
            if hasAssets { try fm.copyItem(at: sourceAssets, to: targetAssets) }
            return "Staged \(item.fileName) into \(target.tree)/ using the runtime's expected APK/assets paths."
        }

        if item.kind == "OBB" {
            let sourceOBB = sourceFolder.appendingPathComponent(item.fileName)
            let targetOBBRoot = documents
                .appendingPathComponent("android-files", isDirectory: true)
                .appendingPathComponent(target.obb, isDirectory: true)
            try fm.createDirectory(at: targetOBBRoot, withIntermediateDirectories: true)
            let targetOBB = targetOBBRoot.appendingPathComponent(item.fileName)
            if fm.fileExists(atPath: targetOBB.path) { try fm.removeItem(at: targetOBB) }
            try fm.copyItem(at: sourceOBB, to: targetOBB)
            return "Staged OBB data into android-files/\(target.obb)/."
        }

        throw NSError(domain: "KLiOSLibrary", code: 12,
                      userInfo: [NSLocalizedDescriptionKey: "Only APK and OBB packages can be staged."])
    }

    func remove(at offsets: IndexSet) {
        let removed = offsets.map { items[$0] }
        for item in removed {
            try? fm.removeItem(at: libraryRoot.appendingPathComponent(item.folderName))
        }
        items.remove(atOffsets: offsets)
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }
}

// MARK: - App shell

@MainActor
struct KLiOSRootView: View {
    @StateObject private var tracking = KLiOSTracking()
    @StateObject private var controllers = KLiOSControllerHub()
    @StateObject private var library = KLiOSLibrary()
    @AppStorage("klepton.runtime.target") private var selectedTarget = "beatsaber"
    @State private var selectedTab = 0
    @State private var showImporter = false
    @State private var showRuntimeDisplay = false
    @State private var runtimeMessage = "Runtime files have not been checked"
    @State private var runtimeReady = false
    @State private var simulator = false
    @State private var yaw = 0.0
    @State private var pitch = 0.0
    @State private var handX = 0.0
    @State private var handY = 0.0
    @State private var handDepth = 0.55

    private let targets: [KLiOSGameTarget] = [
        .init(id: "beatsaber", title: "Beat Saber", engine: "Unity / IL2CPP", entry: "libmain", tree: "beatsaber", apk: "beatsaber.apk", obb: "obb", kind: "unity"),
        .init(id: "bonelab", title: "BONELAB", engine: "Unity / IL2CPP", entry: "libmain", tree: "bonelab", apk: "bonelab.apk", obb: "obb", kind: "unity"),
        .init(id: "vrchat", title: "VRChat", engine: "Unity / IL2CPP", entry: "libmain", tree: "vrchat", apk: "vrchat.apk", obb: "obb", kind: "unity"),
        .init(id: "openbrush", title: "Open Brush", engine: "Unity / OpenXR", entry: "libmain", tree: "openbrush", apk: "openbrush.apk", obb: "obb", kind: "unity"),
        .init(id: "superhot", title: "SUPERHOT VR", engine: "Unity", entry: "libmain", tree: "superhot", apk: "superhot.apk", obb: "obb", kind: "unity"),
        .init(id: "re4", title: "Resident Evil 4 VR", engine: "Unreal Engine 4", entry: "libUE4", tree: "re4", apk: "re4.apk", obb: "Android/obb/com.Armature.VR4", kind: "ue4"),
        .init(id: "redmatter2", title: "Red Matter 2", engine: "Unreal Engine 4", entry: "libUE4", tree: "redmatter2", apk: "redmatter2.apk", obb: "Android/obb/com.VerticalRobot.RedMatter2", kind: "ue4"),
        .init(id: "intotheradius", title: "Into the Radius", engine: "Unreal Engine 4", entry: "libUE4", tree: "intotheradius", apk: "intotheradius.apk", obb: "Android/obb/com.CMGames.IntoTheRadius", kind: "ue4"),
        .init(id: "jkxr_ja", title: "Jedi Knight (JKA)", engine: "OpenJK", entry: "libopenjk_ja", tree: "jkxr", apk: "jkxr.apk", obb: "obb", kind: "jkxr"),
        .init(id: "jkxr_jo", title: "Jedi Knight (JO)", engine: "OpenJK", entry: "libopenjk_jo", tree: "jkxr", apk: "jkxr.apk", obb: "obb", kind: "jkxr"),
        .init(id: "cs1", title: "Counter-Strike 1.6", engine: "SDL / Xash", entry: "libxash", tree: "cs1", apk: "cs1.apk", obb: "obb", kind: "sdl2"),
        .init(id: "steamlink-vr", title: "Steam Link VR", engine: "Qt / OpenXR", entry: "libvrlink_scene", tree: "steamlink-vr", apk: "steamlink-vr.apk", obb: "obb", kind: "steamlink"),
        .init(id: "hl1", title: "Half-Life", engine: "SDL / GLES", entry: "libxash", tree: "hl1", apk: "hl1.apk", obb: "obb", kind: "gles3jni"),
        .init(id: "hl2", title: "Half-Life 2", engine: "SDL", entry: "liblauncher", tree: "hl2", apk: "hl2.apk", obb: "obb", kind: "sdl2"),
        .init(id: "portal", title: "Portal", engine: "SDL", entry: "liblauncher", tree: "portal", apk: "portal.apk", obb: "obb", kind: "sdl2"),
        .init(id: "vicecity", title: "Vice City", engine: "Native OpenXR", entry: "libmiamivr", tree: "vicecity", apk: "vicecity.apk", obb: "obb", kind: "native"),
        .init(id: "vampire", title: "Vampire: The Masquerade", engine: "Unreal Engine 4", entry: "libUE4", tree: "vampire", apk: "vampire.apk", obb: "Android/obb/com.fasttravelgames.lollipop", kind: "ue4"),
        .init(id: "zix", title: "ZIX", engine: "Unity / IL2CPP", entry: "libmain", tree: "zix", apk: "zix.apk", obb: "obb", kind: "unity")
    ]

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationStack { homePage }
                .tabItem { Label("Home", systemImage: "sparkles") }
                .tag(0)
            NavigationStack { libraryPage }
                .tabItem { Label("Library", systemImage: "square.grid.2x2.fill") }
                .tag(1)
            NavigationStack { trackingPage }
                .tabItem { Label("Tracking", systemImage: "viewfinder") }
                .tag(2)
            NavigationStack { settingsPage }
                .tabItem { Label("System", systemImage: "gearshape.fill") }
                .tag(3)
        }
        .tint(Color(red: 0.48, green: 0.76, blue: 1.0))
        // The game compositor must never reuse the 170pt diagnostic preview.
        // Give it a dedicated, edge-to-edge landscape surface.
        .fullScreenCover(isPresented: $showRuntimeDisplay) {
            KLiOSRuntimeDisplay()
                .statusBarHidden(true)
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.data],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls): library.importFiles(urls)
            case .failure(let error): runtimeMessage = "Import failed: \(error.localizedDescription)"
            }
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
            checkRuntime()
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

    private var homePage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                ZStack(alignment: .bottomLeading) {
                    RoundedRectangle(cornerRadius: 28)
                        .fill(LinearGradient(
                            colors: [Color(red: 0.12, green: 0.25, blue: 0.43),
                                     Color(red: 0.20, green: 0.12, blue: 0.34),
                                     Color(red: 0.05, green: 0.08, blue: 0.15)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        ))
                    Circle().fill(.white.opacity(0.07)).frame(width: 190).blur(radius: 2)
                        .offset(x: 210, y: -55)
                    VStack(alignment: .leading, spacing: 10) {
                        Label("IPHONE VR PLATFORM", systemImage: "visionpro")
                            .font(.caption.weight(.bold)).tracking(1.6)
                            .foregroundStyle(.cyan)
                        Text("Your games.\nA new perspective.")
                            .font(.system(size: 30, weight: .bold, design: .rounded))
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Klepton brings native XR runtime experiments, optical tracking and controller input together.")
                            .font(.subheadline).foregroundStyle(.white.opacity(0.76))
                        HStack(spacing: 8) {
                            Image(systemName: "cube.transparent")
                            Text("\(library.items.count) imported packages")
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(.white.opacity(0.12), in: Capsule())
                    }
                    .padding(22)
                }
                .frame(minHeight: 225)

                sectionTitle("Runtime status", subtitle: "Check the embedded guest before launching")
                HStack(spacing: 12) {
                    Image(systemName: runtimeReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.title2)
                        .foregroundStyle(runtimeReady ? .green : .orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(runtimeReady ? "Guest runtime available" : "Guest runtime not provisioned")
                            .font(.headline)
                        Text(runtimeMessage)
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(3)
                    }
                    Spacer(minLength: 0)
                }
                .padding(16)
                .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 18))
                HStack(spacing: 10) {
                    Button { checkRuntime() } label: {
                        Label("Check again", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(KLiOSSecondaryButton())
                    Button { bootRuntime() } label: {
                        Label("Start runtime", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(KLiOSPrimaryButton())
                    .disabled(!runtimeReady)
                }

                sectionTitle("Continue building", subtitle: "QuestCraft is being ported as a separate Java/JNI target")
                HStack(spacing: 14) {
                    Image(systemName: "gamecontroller.fill")
                        .font(.title).foregroundStyle(.cyan)
                        .frame(width: 54, height: 54)
                        .background(.cyan.opacity(0.12), in: RoundedRectangle(cornerRadius: 15))
                    VStack(alignment: .leading, spacing: 5) {
                        Text("QuestCraft for iPhone").font(.headline)
                        Text("Android APK import is only data intake. The iOS Java runtime, Pojlib host and LWJGL bridge are still required.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(15)
                .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 18))

                sectionTitle("Quick access", subtitle: "Your platform at a glance")
                HStack(spacing: 10) {
                    metricCard("Head tracking", value: tracking.trackingAvailable ? "6DoF" : "Standby", icon: "gyroscope")
                    metricCard("Controllers", value: "\(controllers.states.filter { $0.isConnected }.count) connected", icon: "gamecontroller")
                }
                Button { selectedTab = 1; showImporter = true } label: {
                    Label("Import a game package", systemImage: "plus.app.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(KLiOSPrimaryButton())
            }
            .padding(18)
        }
        .background(KLiOSBackground())
        .toolbar(.hidden, for: .navigationBar)
    }

    private var libraryPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Game Library").font(.largeTitle.bold())
                        Text("APK · OBB · ZIP packages").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { showImporter = true } label: {
                        Image(systemName: "plus").font(.headline)
                            .frame(width: 44, height: 44)
                            .background(.white.opacity(0.1), in: Circle())
                    }
                    .accessibilityLabel("Import packages")
                }
                if library.items.isEmpty {
                    VStack(spacing: 14) {
                        Image(systemName: "square.stack.3d.up")
                            .font(.system(size: 42)).foregroundStyle(.cyan)
                        Text("Your library is empty").font(.title3.bold())
                        Text("Import APK, OBB or ZIP files. Packages are stored separately; importing an APK does not automatically make its Android code runnable on iOS.")
                            .font(.subheadline).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button { showImporter = true } label: {
                            Label("Import files", systemImage: "plus")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(KLiOSPrimaryButton())
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity)
                    .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 22))
                } else {
                    ForEach(library.items) { item in
                        packageCard(item)
                    }
                    .onDelete(perform: library.remove)
                }
                Text("Runtime profile catalog")
                    .font(.headline).padding(.top, 8)
                ForEach(targets, id: \.id) { target in
                    HStack(spacing: 12) {
                        Image(systemName: "cube.fill").foregroundStyle(.cyan)
                            .frame(width: 36, height: 36)
                            .background(.cyan.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(target.title).font(.subheadline.weight(.semibold))
                            Text(target.engine).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(target.id == selectedTarget ? "Selected" : "Profile")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(target.id == selectedTarget ? .cyan : .secondary)
                    }
                    .padding(12)
                    .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 14))
                    .contentShape(Rectangle())
                    .onTapGesture { selectedTarget = target.id; checkRuntime() }
                }
            }
            .padding(18)
        }
        .background(KLiOSBackground())
        .toolbar(.hidden, for: .navigationBar)
    }

    private var trackingPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Tracking & Input").font(.largeTitle.bold())
                Text("Optical tracking and physical controllers stay independent input sources.")
                    .font(.subheadline).foregroundStyle(.secondary)
                KLiOSMetalPreview()
                    .frame(height: 170)
                    .clipShape(RoundedRectangle(cornerRadius: 20))
                    .overlay(alignment: .bottomLeading) {
                        Text("STEREO PREVIEW · runtime eye textures pending")
                            .font(.caption2.monospaced())
                            .padding(10)
                    }
                HStack(spacing: 10) {
                    metricCard("Head pose", value: tracking.trackingAvailable ? "Tracking" : "Unavailable", icon: "gyroscope")
                    metricCard("Vision hands", value: "\(tracking.hands.filter { $0.isTracked }.count) / 2", icon: "hand.raised")
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text("Optical hand tracking").font(.headline)
                    Toggle("Finger / hand recognition", isOn: $tracking.handRecognitionEnabled)
                    ForEach(0..<2, id: \.self) { hand in
                        HStack {
                            Text(hand == 0 ? "Left hand" : "Right hand")
                            Spacer()
                            Text(handSummary(hand)).foregroundStyle(.secondary)
                        }
                        .font(.subheadline)
                    }
                    Text("Vision estimates hand depth from apparent palm size. It is not a hardware depth sensor.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(16).background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 18))

                VStack(alignment: .leading, spacing: 12) {
                    Text("Game controllers").font(.headline)
                    ForEach(0..<2, id: \.self) { hand in
                        let state = controllers.states[hand]
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(hand == 0 ? "LEFT" : "RIGHT").font(.caption.bold())
                                Spacer()
                                Text(state.isConnected ? "Connected" : "Not connected")
                                    .font(.caption).foregroundStyle(state.isConnected ? .green : .secondary)
                            }
                            Text(state.isConnected ? state.vendorName : "Connect a controller or Joy-Con")
                                .font(.subheadline)
                            Text(state.poseSource).font(.caption2).foregroundStyle(.secondary)
                        }
                        .padding(10)
                        .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
                    }
                    Toggle("Controller simulator", isOn: Binding(
                        get: { controllers.simulationEnabled },
                        set: { controllers.setSimulation($0) }
                    ))
                }
                .padding(16).background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 18))

                Toggle("Enable simulated tracking controls", isOn: $simulator)
                    .onChange(of: simulator) { enabled in
                        tracking.setSimulationEnabled(enabled)
                        controllers.setSimulation(enabled)
                        updateSimulation()
                    }
                if simulator { simulatorPanel }
            }
            .padding(18)
        }
        .background(KLiOSBackground())
        .toolbar(.hidden, for: .navigationBar)
    }

    private var settingsPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("System").font(.largeTitle.bold())
                Text("Runtime configuration and diagnostics").font(.subheadline).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 10) {
                    Text("Guest profile").font(.headline)
                    Picker("Guest profile", selection: $selectedTarget) {
                        ForEach(targets, id: \.id) { target in
                            Text(target.title).tag(target.id)
                        }
                    }
                    .pickerStyle(.menu)
                    Text("The selected profile must have its matching translated guest framework embedded in this app build.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(16).background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 18))

                VStack(alignment: .leading, spacing: 10) {
                    Label("Guest bundle check", systemImage: "shippingbox")
                        .font(.headline)
                    Text(runtimeMessage)
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                    Button { checkRuntime() } label: {
                        Label("Run diagnostics", systemImage: "stethoscope")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(KLiOSSecondaryButton())
                    Button { bootRuntime() } label: {
                        Label("Boot selected runtime", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(KLiOSPrimaryButton())
                    .disabled(!runtimeReady)
                }
                .padding(16).background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 18))

                VStack(alignment: .leading, spacing: 8) {
                    Text("About compatibility").font(.headline)
                    Text("APK files contain Android-specific code. Klepton cannot execute arbitrary APKs directly on iOS. A compatible target needs a matching arm64 guest translation, embedded and signed in the app bundle, plus the correct engine bridge.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("QuestCraft is a separate Java Edition port: its Android launcher, JVM, Pojlib services and LWJGL native layer need iOS replacements. The QCXR APK is currently stored as an imported package, not treated as an iOS executable.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(16).background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 18))
            }
            .padding(18)
        }
        .background(KLiOSBackground())
        .toolbar(.hidden, for: .navigationBar)
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("KLEPTON").font(.caption.weight(.black)).tracking(2.8).foregroundStyle(.cyan)
                Text("Welcome back").font(.largeTitle.bold())
            }
            Spacer()
            Image(systemName: "visionpro")
                .font(.title2.weight(.medium))
                .frame(width: 48, height: 48)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 15))
        }
    }

    private func packageCard(_ item: KLiOSLibraryItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 13) {
                Image(systemName: item.kind == "APK" ? "app.badge" : (item.kind == "OBB" ? "externaldrive.fill" : "doc.zipper"))
                    .font(.title2).foregroundStyle(.cyan)
                    .frame(width: 48, height: 48)
                    .background(.cyan.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(item.title).font(.headline).lineLimit(1)
                        Spacer()
                        Text(item.kind).font(.caption2.bold()).foregroundStyle(.cyan)
                    }
                    Text(item.fileName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Text(item.detail).font(.caption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if item.kind == "APK" || item.kind == "OBB" {
                Button {
                    do {
                        let target = targets.first(where: { $0.id == selectedTarget }) ?? targets[0]
                        let stagedMessage = try library.stage(item, for: target)
                        checkRuntime()
                        runtimeMessage = "\(stagedMessage)\n\(runtimeMessage)"
                    } catch {
                        runtimeMessage = error.localizedDescription
                    }
                } label: {
                    Label(item.kind == "APK" ? "Stage for \(selectedTarget)" : "Stage OBB data",
                          systemImage: "arrow.down.to.line")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(14)
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 18))
        .contextMenu {
            Button(role: .destructive) {
                if let index = library.items.firstIndex(where: { $0.id == item.id }) {
                    library.remove(at: IndexSet(integer: index))
                }
            } label: { Label("Remove package", systemImage: "trash") }
        }
    }

    private func sectionTitle(_ title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.title3.bold())
            Text(subtitle).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func metricCard(_ title: String, value: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: icon).font(.title3).foregroundStyle(.cyan)
            Text(value).font(.headline)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 17))
    }

    private var simulatorPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Simulation controls").font(.headline)
            slider("Head yaw", value: $yaw, range: -180...180, suffix: "°")
            slider("Head pitch", value: $pitch, range: -80...80, suffix: "°")
            slider("Hand X", value: $handX, range: -0.35...0.35, suffix: "m")
            slider("Hand Y", value: $handY, range: -0.25...0.25, suffix: "m")
            slider("Hand depth", value: $handDepth, range: 0.2...1.2, suffix: "m")
            HStack {
                Button("Left X") { controllers.setSimulationButton(hand: 0, bit: 0x100, pressed: true) }
                Button("Right A") { controllers.setSimulationButton(hand: 1, bit: 0x1, pressed: true) }
                Button("Release") {
                    controllers.setSimulationButton(hand: 0, bit: 0xffff_ffff, pressed: false)
                    controllers.setSimulationButton(hand: 1, bit: 0xffff_ffff, pressed: false)
                }
            }
            .buttonStyle(.bordered)
        }
        .padding(15)
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 18))
    }

    private func slider(_ title: String, value: Binding<Double>,
                        range: ClosedRange<Double>, suffix: String) -> some View {
        HStack(spacing: 8) {
            Text(title).frame(width: 88, alignment: .leading)
            Slider(value: value, in: range)
            Text(String(format: "%.2f%@", value.wrappedValue, suffix))
                .monospacedDigit().frame(width: 58, alignment: .trailing)
        }
        .font(.caption)
    }

    private func checkRuntime() {
        let bundle = Bundle.main.bundleURL
        let frameworkRoot = bundle.appendingPathComponent("Frameworks", isDirectory: true)
        let target = targets.first(where: { $0.id == selectedTarget }) ?? targets[0]
        let translated = frameworkRoot
            .appendingPathComponent("\(target.entry).framework", isDirectory: true)
            .appendingPathComponent(target.entry)
        let elfTree = bundle.appendingPathComponent("guest/lib/arm64-v8a", isDirectory: true)
        var isDirectory: ObjCBool = false
        let hasTranslation = FileManager.default.fileExists(atPath: translated.path)
        let hasELFTree = FileManager.default.fileExists(atPath: elfTree.path, isDirectory: &isDirectory) && isDirectory.boolValue

        var manifestTarget: String?
        var manifestHasEntry = false
        if let manifestURL = Bundle.main.url(forResource: "GuestRuntimeManifest", withExtension: "json"),
           let data = try? Data(contentsOf: manifestURL),
           let manifest = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            manifestTarget = manifest["target"] as? String
            let libraries = manifest["libraries"] as? [[String: Any]] ?? []
            manifestHasEntry = libraries.contains {
                ($0["elf"] as? String) == "\(target.entry).so"
            }
        }

        let targetMatches = manifestTarget == selectedTarget
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let packageDataReady: Bool
        if target.isFolderFed {
            packageDataReady = true
        } else {
            let tree = documents.appendingPathComponent(target.tree, isDirectory: true)
            let assets = tree.appendingPathComponent("assets", isDirectory: true)
            let apk = tree.appendingPathComponent(target.apk)
            var assetsIsDirectory: ObjCBool = false
            packageDataReady = FileManager.default.fileExists(atPath: assets.path, isDirectory: &assetsIsDirectory)
                && assetsIsDirectory.boolValue
                && FileManager.default.fileExists(atPath: apk.path)
        }
        runtimeReady = hasTranslation && targetMatches && manifestHasEntry && packageDataReady
        if runtimeReady {
            runtimeMessage = "\(selectedTarget): signed iOS translation, entry library and staged game data verified."
        } else if let manifestTarget, !targetMatches {
            runtimeMessage = "This build contains '\(manifestTarget)' guest libraries, not '\(selectedTarget)'. Rebuild with KLEPTON_TARGET=\(selectedTarget)."
        } else if hasELFTree && !hasTranslation {
            runtimeMessage = "Android ELF files were found, but raw ELF is not an iOS executable. Translate and embed the full dependency set at build time."
        } else if hasTranslation && manifestHasEntry && !packageDataReady {
            runtimeMessage = "Guest code is embedded, but game data is missing. Import the matching APK and tap 'Stage for \(selectedTarget)' in Library."
        } else if hasTranslation && !manifestHasEntry {
            runtimeMessage = "The entry framework exists, but the build manifest does not contain \(target.entry).so or is incomplete."
        } else {
            runtimeMessage = "No matching signed guest payload for \(selectedTarget). Build with KLEPTON_APK or KLEPTON_GUEST_DIR to generate and embed its iOS frameworks."
        }
    }

    private func bootRuntime() {
        guard runtimeReady else { checkRuntime(); return }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let envFile = docs.appendingPathComponent("klepton-env.txt")
        do {
            try "KL_TARGET=\(selectedTarget)\n".write(to: envFile, atomically: true, encoding: .utf8)
        } catch {
            runtimeMessage = "Could not write runtime profile: \(error.localizedDescription)"
            return
        }
        let result = KLiOSRuntimeBoot(Bundle.main.bundlePath, docs.path)
        if result == 0 {
            runtimeMessage = "Guest thread started. State: \(KLiOSRuntimeGuestState())"
            showRuntimeDisplay = true
        } else {
            runtimeMessage = KLiOSRuntimeStatus().map { String(cString: $0) } ?? "Runtime boot failed (\(result))"
            runtimeReady = false
        }
    }

    private func updateSimulation() {
        guard simulator else { return }
        tracking.setSimulatedPose(
            yawDegrees: Float(yaw), pitchDegrees: Float(pitch),
            handOffset: SIMD2<Float>(Float(handX), Float(handY)),
            depth: Float(handDepth)
        )
    }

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

// MARK: - Visual style

private struct KLiOSBackground: View {
    var body: some View {
        LinearGradient(
            colors: [Color(red: 0.035, green: 0.045, blue: 0.075),
                     Color(red: 0.065, green: 0.055, blue: 0.11),
                     Color(red: 0.025, green: 0.035, blue: 0.06)],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
        .ignoresSafeArea()
    }
}

private struct KLiOSPrimaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.bold))
            .foregroundStyle(.white)
            .padding(.vertical, 13)
            .padding(.horizontal, 14)
            .background(
                LinearGradient(colors: [Color(red: 0.20, green: 0.53, blue: 0.88),
                                        Color(red: 0.35, green: 0.35, blue: 0.78)],
                               startPoint: .leading, endPoint: .trailing),
                in: RoundedRectangle(cornerRadius: 14)
            )
            .opacity(configuration.isPressed ? 0.78 : 1)
    }
}

private struct KLiOSSecondaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.vertical, 13)
            .padding(.horizontal, 14)
            .background(.white.opacity(configuration.isPressed ? 0.12 : 0.07),
                        in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct KLiOSRuntimeDisplay: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            KLiOSMetalPreview { renderer in
                renderer.enableRuntimeCompositor()
            }
            .ignoresSafeArea()
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Button {
                KLiOSRuntimeStopGuest()
                dismiss()
            } label: {
                Label("Exit VR", systemImage: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            .padding(.top, 12)
            .padding(.trailing, 14)
        }
        .background(.black)
        .persistentSystemOverlays(.hidden)
    }
}

private struct KLiOSMetalPreview: UIViewRepresentable {
    var onRendererReady: ((KLiOSSBSRenderer) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.backgroundColor = .black
        view.autoResizeDrawable = true
        view.framebufferOnly = true
        if let renderer = KLiOSSBSRenderer(view: view) {
            context.coordinator.renderer = renderer
            if let onRendererReady {
                DispatchQueue.main.async { onRendererReady(renderer) }
            }
        }
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        // MTKView owns drawable resizing; the compositor reads drawableSize in
        // physical pixels rather than assuming points or a fixed phone ratio.
    }

    static func dismantleUIView(_ uiView: MTKView, coordinator: Coordinator) {
        coordinator.renderer?.stopRuntimeCompositor()
        coordinator.renderer = nil
    }

    final class Coordinator {
        var renderer: KLiOSSBSRenderer?
    }
}
