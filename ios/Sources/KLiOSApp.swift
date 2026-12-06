import Combine
import SwiftUI
import MetalKit
import QuartzCore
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
    var packageIdentifier: String? = nil
    var splitName: String? = nil
    var abis: [String]? = nil
    var nativeLibraryCount: Int? = nil
    var dexCount: Int? = nil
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
            guard ["apk", "obb", "zip", "apks", "xapk", "aab"].contains(ext) else { continue }

            let id = UUID().uuidString
            let folderName = id
            let folder = libraryRoot.appendingPathComponent(folderName, isDirectory: true)
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                let stored = folder.appendingPathComponent(source.lastPathComponent)
                try fm.copyItem(at: source, to: stored)

                var extracted = 0
                if ["apk", "zip", "apks", "xapk", "aab"].contains(ext),
                   let archive = Archive(url: stored, accessMode: .read) {
                    let payload = folder.appendingPathComponent("payload", isDirectory: true)
                    try fm.createDirectory(at: payload, withIntermediateDirectories: true)
                    for entry in archive {
                        let normalized = entry.path
                        let parts = normalized.split(separator: "/", omittingEmptySubsequences: true)
                        guard !parts.isEmpty, !parts.contains(".."),
                              !normalized.hasPrefix("/") else { continue }
                        let isAPKPayload = ext == "apk"
                            ? (normalized.hasPrefix("assets/") || normalized.hasPrefix("lib/") ||
                               normalized == "AndroidManifest.xml" || normalized == "resources.arsc" ||
                               normalized.range(of: #"^classes([0-9]*)?\.dex$"#, options: .regularExpression) != nil)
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
                let inspection = ext == "apk"
                    ? try? KLiOSAPKInspector.inspect(stored, temporaryDirectory: folder.appendingPathComponent("inspection", isDirectory: true))
                    : nil
                let kind = ext.uppercased()
                let detail: String
                if isQuestCraft {
                    detail = "QuestCraft Android launcher detected. APK indexed; iOS Java/JNI/LWJGL runtime is not integrated."
                } else if let inspection {
                    detail = "APK inspected: \(inspection.summary). Data import only; Android code is not executable on iOS."
                } else if ext == "obb" {
                    detail = "OBB data imported. It is not executable code."
                } else if ["apks", "xapk", "aab"].contains(ext) {
                    detail = "Android package bundle imported. Split APKs and metadata are retained for inspection; an iOS guest build is still required."
                } else {
                    detail = "Archive imported as data. It is not automatically executable."
                }
                let item = KLiOSLibraryItem(
                    id: id,
                    title: source.deletingPathExtension().lastPathComponent,
                    fileName: source.lastPathComponent,
                    kind: kind,
                    detail: "\(detail) Extracted files: \(extracted)",
                    folderName: folderName,
                    importedAt: Date(),
                    packageIdentifier: inspection?.packageIdentifier,
                    splitName: inspection?.splitName,
                    abis: inspection?.abis ?? [],
                    nativeLibraryCount: inspection?.nativeLibraries.count ?? 0,
                    dexCount: inspection?.dexCount ?? 0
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
            // kl_app.c resolves g_apk as <Documents>/<target.apk>, while assets
            // live under <Documents>/<target.tree>/assets. Keep those paths distinct.
            let targetAPK = documents.appendingPathComponent(target.apk)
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
    @StateObject private var questCraft = KLiOSQuestCraftHost.shared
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
        .init(id: "moss", title: "Moss", engine: "Unreal Engine 4", entry: "libUE4", tree: "moss", apk: "moss.apk", obb: "Android/obb/com.polyarc.MossGame", kind: "ue4"),
        .init(id: "cs1", title: "Counter-Strike 1.6", engine: "SDL / Xash", entry: "libxash", tree: "cs1", apk: "cs1.apk", obb: "obb", kind: "sdl2"),
        .init(id: "doom3quest", title: "Doom 3 Quest", engine: "GLES3JNI", entry: "libdoom3", tree: "doom3quest", apk: "doom3quest.apk", obb: "obb", kind: "gles3jni"),
        .init(id: "steamlink-vr", title: "Steam Link VR", engine: "Qt / OpenXR", entry: "libvrlink_scene", tree: "steamlink-vr", apk: "steamlink-vr.apk", obb: "obb", kind: "steamlink"),
        .init(id: "hl1", title: "Half-Life", engine: "SDL / GLES", entry: "libxash", tree: "hl1", apk: "hl1.apk", obb: "obb", kind: "gles3jni"),
        .init(id: "hl2", title: "Half-Life 2", engine: "SDL", entry: "liblauncher", tree: "hl2", apk: "hl2.apk", obb: "obb", kind: "sdl2"),
        .init(id: "portal", title: "Portal", engine: "SDL", entry: "liblauncher", tree: "portal", apk: "portal.apk", obb: "obb", kind: "sdl2"),
        .init(id: "vicecity", title: "Vice City", engine: "Native OpenXR", entry: "libmiamivr", tree: "vicecity", apk: "vicecity.apk", obb: "obb", kind: "native"),
        .init(id: "walkabout", title: "Walkabout Mini Golf", engine: "Unity", entry: "libmain", tree: "walkabout", apk: "walkabout.apk", obb: "obb", kind: "unity"),
        .init(id: "wrath2", title: "Asgard’s Wrath 2", engine: "Unreal Engine 4", entry: "libUE4", tree: "wrath2", apk: "wrath2.apk", obb: "Android/obb/com.Sanzaru.Wrath2", kind: "ue4"),
        .init(id: "vampire", title: "Vampire: The Masquerade", engine: "Unreal Engine 4", entry: "libUE4", tree: "vampire", apk: "vampire.apk", obb: "Android/obb/com.fasttravelgames.lollipop", kind: "ue4"),
        .init(id: "zix", title: "ZIX", engine: "Unity / IL2CPP", entry: "libmain", tree: "zix", apk: "zix.apk", obb: "obb", kind: "unity")
    ]

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationStack { homePage }.tag(0)
            NavigationStack { libraryPage }.tag(1)
            NavigationStack { trackingPage }.tag(2)
            NavigationStack { settingsPage }.tag(3)
        }
        .toolbar(.hidden, for: .tabBar)
        .safeAreaInset(edge: .bottom, spacing: 0) { customTabBar }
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

    private var customTabBar: some View {
        HStack(spacing: 7) {
            tabButton(0, title: "Home", symbol: "house.fill")
            tabButton(1, title: "Library", symbol: "square.grid.2x2.fill")
            tabButton(2, title: "Tracking", symbol: "viewfinder")
            tabButton(3, title: "System", symbol: "slider.horizontal.3")
        }
        .padding(7)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 23, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 23, style: .continuous)
                .stroke(.white.opacity(0.10), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.22), radius: 18, y: 7)
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .padding(.bottom, 5)
        .background(.clear)
    }

    private func tabButton(_ index: Int, title: String, symbol: String) -> some View {
        Button {
            withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                selectedTab = index
            }
        } label: {
            VStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .semibold))
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(selectedTab == index ? Color.cyan : Color.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .background {
                if selectedTab == index {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.cyan.opacity(0.13))
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selectedTab == index ? .isSelected : [])
    }

    private var homePage: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 720
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    if wide {
                        HStack(alignment: .top, spacing: 18) {
                            homeHeroCard
                                .frame(maxWidth: .infinity)
                            runtimeStatusCard
                                .frame(width: min(geometry.size.width * 0.38, 390))
                        }
                        .frame(minHeight: 270)
                        HStack(spacing: 14) {
                            metricCard("Head tracking", value: tracking.trackingAvailable ? "6DoF" : "Standby", icon: "gyroscope")
                            metricCard("Hands detected", value: "\(tracking.hands.filter { $0.isTracked }.count) / 2", icon: "hand.raised")
                            metricCard("Controllers", value: "\(controllers.states.filter { $0.isConnected }.count) connected", icon: "gamecontroller")
                        }
                    } else {
                        homeHeroCard
                        runtimeStatusCard
                        HStack(spacing: 10) {
                            metricCard("Head tracking", value: tracking.trackingAvailable ? "6DoF" : "Standby", icon: "gyroscope")
                            metricCard("Controllers", value: "\(controllers.states.filter { $0.isConnected }.count) connected", icon: "gamecontroller")
                        }
                    }

                    sectionTitle("Quick actions", subtitle: "Manage your game packages and input devices")
                    HStack(spacing: 12) {
                        Button { selectedTab = 1; showImporter = true } label: {
                            Label("Import game", systemImage: "plus.square.fill")
                                .frame(maxWidth: .infinity, minHeight: 52)
                        }
                        .buttonStyle(KLiOSPrimaryButton())
                        Button { selectedTab = 2 } label: {
                            Label("Tracking setup", systemImage: "viewfinder")
                                .frame(maxWidth: .infinity, minHeight: 52)
                        }
                        .buttonStyle(KLiOSSecondaryButton())
                    }

                    HStack(spacing: 14) {
                        Image(systemName: "hammer.fill")
                            .font(.title2).foregroundStyle(.cyan)
                            .frame(width: 48, height: 48)
                            .background(.cyan.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Minecraft Java + Vivecraft").font(.headline)
                            Text("The Android QuestCraft APK is not the iOS runtime. The planned path is an iOS Java/LWJGL host with Vivecraft connected to Klepton OpenXR.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(16)
                    .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 18))

                    questCraftStorageCard
                    launchGuideCard
                }
                .padding(.horizontal, wide ? 28 : 16)
                .padding(.vertical, 22)
                .frame(maxWidth: 1120)
                .frame(maxWidth: .infinity)
            }
            .background(KLiOSBackground())
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    private var questCraftStorageCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "cube.transparent")
                    .font(.title2)
                    .foregroundStyle(.cyan)
                    .frame(width: 44, height: 44)
                    .background(.cyan.opacity(0.12), in: RoundedRectangle(cornerRadius: 13))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Minecraft Java + Vivecraft").font(.headline)
                    Text("Amethyst JRE · Klepton OpenXR").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: questCraft.status == "Storage ready" ? "checkmark.circle.fill" : "externaldrive")
                    .foregroundStyle(questCraft.status == "Storage ready" ? .green : .secondary)
            }
            Text(questCraft.status)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            Text("Target path: Amethyst's iOS Java/LWJGL runtime + Minecraft Java + Vivecraft, connected to Klepton OpenXR. The QuestCraft Android APK itself is not an iOS launcher and cannot be launched directly.")
                .font(.caption).foregroundStyle(.secondary)
            Button {
                showImporter = true
                selectedTab = 1
            } label: {
                Label("Import QuestCraft / Minecraft package", systemImage: "square.and.arrow.down")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(KLiOSPrimaryButton())
            Button {
                do {
                    _ = try questCraft.prepare()
                } catch {
                    runtimeMessage = error.localizedDescription
                }
            } label: {
                Label("Prepare QuestCraft data folder", systemImage: "folder.badge.plus")
                    .frame(maxWidth: .infinity, minHeight: 42)
            }
            .buttonStyle(KLiOSSecondaryButton())
        }
        .padding(16)
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(.cyan.opacity(0.12), lineWidth: 1))
    }

    private var launchGuideCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("How to start a game", systemImage: "play.rectangle")
                .font(.headline)
            HStack(alignment: .top, spacing: 10) {
                Text("1").font(.caption.bold()).foregroundStyle(.cyan)
                    .frame(width: 24, height: 24).background(.cyan.opacity(0.14), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text("Import the package").font(.subheadline.weight(.semibold))
                    Text("Library → + → select APK, APKS, XAPK, AAB, OBB or ZIP. Imported packages are inspected and stored.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack(alignment: .top, spacing: 10) {
                Text("2").font(.caption.bold()).foregroundStyle(.cyan)
                    .frame(width: 24, height: 24).background(.cyan.opacity(0.14), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text("Check runtime compatibility").font(.subheadline.weight(.semibold))
                    Text("System → Run diagnostics. A profile alone is not enough; the matching iOS guest framework must be embedded in this app build.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack(alignment: .top, spacing: 10) {
                Text("3").font(.caption.bold()).foregroundStyle(.cyan)
                    .frame(width: 24, height: 24).background(.cyan.opacity(0.14), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text("Launch when READY").font(.subheadline.weight(.semibold))
                    Text("Home → Launch, then Exit VR to return. If diagnostics say no guest payload, the game cannot start yet.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("Important: generic APK import is supported as package inspection and data storage. It does not turn arbitrary Android apps into iOS games.")
                .font(.caption.weight(.medium)).foregroundStyle(.orange)
        }
        .padding(17)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 20))
    }

    private var homeHeroCard: some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 28)
                .fill(LinearGradient(
                    colors: [Color(red: 0.10, green: 0.30, blue: 0.48),
                             Color(red: 0.22, green: 0.14, blue: 0.42),
                             Color(red: 0.055, green: 0.075, blue: 0.14)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ))
            Circle().fill(.white.opacity(0.08))
                .frame(width: 230, height: 230)
                .blur(radius: 4)
                .offset(x: 220, y: -100)
            VStack(alignment: .leading, spacing: 12) {
                Label("KLEPTON · IPHONE XR", systemImage: "viewfinder")
                    .font(.caption.weight(.black)).tracking(1.5)
                    .foregroundStyle(.cyan)
                Text("Two eyes.\nOne iPhone.")
                    .font(.system(size: 36, weight: .bold, design: .rounded))
                    .fixedSize(horizontal: false, vertical: true)
                Text("A native XR compatibility layer with stereo output, optical tracking and controller input.")
                    .font(.subheadline).foregroundStyle(.white.opacity(0.78))
                    .frame(maxWidth: 420, alignment: .leading)
                HStack(spacing: 8) {
                    Image(systemName: "square.stack.3d.up.fill")
                    Text("\(library.items.count) packages in library")
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(.white.opacity(0.13), in: Capsule())
            }
            .padding(24)
        }
        .clipShape(RoundedRectangle(cornerRadius: 28))
    }

    private var runtimeStatusCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("RUNTIME", systemImage: "cpu")
                    .font(.caption.weight(.black)).tracking(1.4)
                    .foregroundStyle(.secondary)
                Spacer()
                Circle()
                    .fill(runtimeReady ? Color.green : Color.orange)
                    .frame(width: 9, height: 9)
                Text(runtimeReady ? "READY" : "NOT READY")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(runtimeReady ? .green : .orange)
            }
            Image(systemName: runtimeReady ? "checkmark.seal.fill" : "shippingbox")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(runtimeReady ? .green : .cyan)
            Text(runtimeReady ? "Guest payload verified" : "Game payload missing")
                .font(.title3.bold())
            Text(runtimeMessage)
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(5)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 2)
            Button { bootRuntime() } label: {
                Label("Launch \(targets.first(where: { $0.id == selectedTarget })?.title ?? "runtime")",
                      systemImage: "play.fill")
                    .frame(maxWidth: .infinity, minHeight: 48)
            }
            .buttonStyle(KLiOSPrimaryButton())
            .disabled(!runtimeReady)
            Button { checkRuntime() } label: {
                Label("Refresh diagnostics", systemImage: "arrow.clockwise")
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(KLiOSSecondaryButton())
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 24))
        .overlay(RoundedRectangle(cornerRadius: 24).stroke(.white.opacity(0.07), lineWidth: 1))
    }

    private var libraryPage: some View {
        GeometryReader { geometry in
            let columns = geometry.size.width >= 760
                ? [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]
                : [GridItem(.flexible(), spacing: 12)]
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Game Library").font(.largeTitle.bold())
                            Text("APK, split APK bundle, XAPK, OBB and ZIP imports")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button { showImporter = true } label: {
                            Image(systemName: "plus")
                                .font(.headline)
                                .frame(width: 48, height: 48)
                                .background(.cyan.opacity(0.14), in: RoundedRectangle(cornerRadius: 15))
                        }
                        .accessibilityLabel("Import packages")
                    }

                    if library.items.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Image(systemName: "square.stack.3d.up")
                                .font(.system(size: 34)).foregroundStyle(.cyan)
                            Text("Your library is empty").font(.title3.bold())
                            Text("Import a game package. Klepton will index its data and show whether a matching signed iOS guest is available.")
                                .font(.subheadline).foregroundStyle(.secondary)
                            Button { showImporter = true } label: {
                                Label("Import packages", systemImage: "plus")
                                    .frame(maxWidth: .infinity, minHeight: 48)
                            }
                            .buttonStyle(KLiOSPrimaryButton())
                        }
                        .padding(22)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 22))
                    } else {
                        LazyVGrid(columns: columns, spacing: 14) {
                            ForEach(library.items) { item in packageCard(item) }
                        }
                    }

                    sectionTitle("Runtime profiles", subtitle: "A profile is a target definition, not a promise that the game is already runnable")
                    LazyVGrid(columns: columns, spacing: 10) {
                        ForEach(targets, id: \.id) { target in
                            Button {
                                selectedTarget = target.id
                                checkRuntime()
                            } label: {
                                HStack(spacing: 11) {
                                    Image(systemName: "cube.transparent")
                                        .font(.title3).foregroundStyle(.cyan)
                                        .frame(width: 40, height: 40)
                                        .background(.cyan.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(target.title).font(.subheadline.weight(.semibold))
                                            .lineLimit(1)
                                        Text(target.engine).font(.caption2).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 2)
                                    if target.id == selectedTarget {
                                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.cyan)
                                    }
                                }
                                .padding(12)
                                .background(target.id == selectedTarget
                                    ? .cyan.opacity(0.11) : .white.opacity(0.045),
                                    in: RoundedRectangle(cornerRadius: 15))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, geometry.size.width >= 760 ? 28 : 16)
                .padding(.vertical, 22)
                .frame(maxWidth: 1120)
                .frame(maxWidth: .infinity)
            }
            .background(KLiOSBackground())
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    private var trackingPage: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 760
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Tracking & Input").font(.largeTitle.bold())
                        Text("Live pose sources and controller state")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    if wide {
                        HStack(alignment: .top, spacing: 16) {
                            trackingSensorsCard
                            controllerCard
                        }
                    } else {
                        trackingSensorsCard
                        controllerCard
                    }
                    Toggle("Enable simulated tracking controls", isOn: $simulator)
                        .padding(16)
                        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 18))
                        .onChange(of: simulator) { enabled in
                            tracking.setSimulationEnabled(enabled)
                            controllers.setSimulation(enabled)
                            updateSimulation()
                        }
                    if simulator { simulatorPanel }
                }
                .padding(.horizontal, wide ? 28 : 16)
                .padding(.vertical, 22)
                .frame(maxWidth: 1120)
                .frame(maxWidth: .infinity)
            }
            .background(KLiOSBackground())
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    private var trackingSensorsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Optical tracking", systemImage: "viewfinder")
                .font(.headline)
            HStack(spacing: 10) {
                metricCard("Head pose", value: tracking.trackingAvailable ? "Tracking" : "Unavailable", icon: "gyroscope")
                metricCard("Tracked hands", value: "\(tracking.hands.filter { $0.isTracked }.count) / 2", icon: "hand.raised")
            }
            Toggle("Hand and finger recognition", isOn: $tracking.handRecognitionEnabled)
            ForEach(0..<2, id: \.self) { hand in
                HStack {
                    Label(hand == 0 ? "Left hand" : "Right hand",
                          systemImage: hand == 0 ? "hand.point.left" : "hand.point.right")
                    Spacer()
                    Text(handSummary(hand)).foregroundStyle(.secondary)
                }
                .font(.subheadline)
                .padding(11)
                .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
            }
            Text("Hand depth is estimated by Vision from camera imagery; it is not a dedicated depth sensor.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(17)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 20))
    }

    private var controllerCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Controllers", systemImage: "gamecontroller")
                .font(.headline)
            ForEach(0..<2, id: \.self) { hand in
                let state = controllers.states[hand]
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(hand == 0 ? "LEFT CONTROLLER" : "RIGHT CONTROLLER")
                            .font(.caption.weight(.bold)).tracking(0.8)
                        Spacer()
                        Circle().fill(state.isConnected ? Color.green : Color.gray)
                            .frame(width: 7, height: 7)
                        Text(state.isConnected ? "Connected" : "Waiting")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Text(state.isConnected ? state.vendorName : "Connect a controller or Joy-Con")
                        .font(.subheadline)
                    Text(state.poseSource).font(.caption2).foregroundStyle(.secondary)
                }
                .padding(13)
                .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 14))
            }
            Toggle("Controller simulator", isOn: Binding(
                get: { controllers.simulationEnabled },
                set: { controllers.setSimulation($0) }
            ))
        }
        .padding(17)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 20))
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
                    if let package = item.packageIdentifier {
                        Text(package).font(.caption2.monospaced()).foregroundStyle(.cyan)
                    }
                    if let abis = item.abis, !abis.isEmpty {
                        Text("ABI: \(abis.joined(separator: ", ")) · \(item.nativeLibraryCount ?? 0) .so · \(item.dexCount ?? 0) DEX")
                            .font(.caption2.monospaced()).foregroundStyle(.secondary)
                    }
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
            // Mirrors visionos/Sources/kl_app.c: g_apk is at Documents root.
            let apk = documents.appendingPathComponent(target.apk)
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
    @State private var showDiagnostics = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()

            KLiOSMetalPreview(
                onRendererReady: { renderer in renderer.enableRuntimeCompositor() },
                onThreeFingerTap: { showDiagnostics.toggle() }
            )
            .ignoresSafeArea()
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                if KLiOSRuntimeHasStereoFrame() == 0 {
                    VStack(spacing: 10) {
                        ProgressView().tint(.cyan)
                        Text("WAITING FOR STEREO FRAMES")
                            .font(.caption.weight(.black)).tracking(1.2)
                        Text("The runtime is active. The game must submit both left and right eye images.")
                            .font(.caption).foregroundStyle(.white.opacity(0.7))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 300)
                    }
                    .padding(20)
                    .background(.black.opacity(0.76), in: RoundedRectangle(cornerRadius: 18))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                }
            }

            if showDiagnostics {
                VStack(alignment: .leading, spacing: 7) {
                    Text("KLEPTON LIVE DIAGNOSTICS")
                        .font(.caption.weight(.black)).tracking(1)
                    Text("Guest state: \(KLiOSRuntimeGuestState())")
                    Text(KLiOSRuntimeStatus().map { String(cString: $0) } ?? "No runtime status")
                }
                .font(.caption.monospaced())
                .padding(14)
                .frame(maxWidth: 430, alignment: .leading)
                .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.12)))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(14)
                .allowsHitTesting(false)
            }

            Button {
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
        .onDisappear { KLiOSRuntimeStopGuest() }
    }
}
// MTKView's default auto-resize can briefly report a point-sized drawable
// during the first landscape layout. The compositor consumes CAMetalLayer
// dimensions in physical pixels, so pin the drawable to bounds × display scale
// after every layout pass rather than assuming a fixed iPhone resolution.
private final class KLiOSRuntimeMTKView: MTKView {
    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = window?.screen.scale ?? traitCollection.displayScale
        guard bounds.width > 0, bounds.height > 0, scale > 0 else { return }
        contentScaleFactor = scale
        if let metalLayer = layer as? CAMetalLayer { metalLayer.contentsScale = scale }
        let pixelSize = CGSize(
            width: max(1, floor(bounds.width * scale)),
            height: max(1, floor(bounds.height * scale))
        )
        // Disable MTKView's point-based automatic resize; this view owns the
        // physical-pixel drawable size, including after orientation changes.
        if drawableSize != pixelSize { drawableSize = pixelSize }
    }
}

private struct KLiOSMetalPreview: UIViewRepresentable {
    var onRendererReady: ((KLiOSSBSRenderer) -> Void)? = nil
    var onThreeFingerTap: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MTKView {
        let view = KLiOSRuntimeMTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.backgroundColor = .black
        view.autoResizeDrawable = false
        view.contentMode = .scaleToFill
        view.framebufferOnly = true
        let threeFingerTap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleThreeFingerTap(_:))
        )
        threeFingerTap.numberOfTouchesRequired = 3
        threeFingerTap.numberOfTapsRequired = 1
        threeFingerTap.cancelsTouchesInView = false
        view.addGestureRecognizer(threeFingerTap)
        context.coordinator.onThreeFingerTap = onThreeFingerTap
        if let renderer = KLiOSSBSRenderer(view: view) {
            context.coordinator.renderer = renderer
            if let onRendererReady {
                DispatchQueue.main.async { onRendererReady(renderer) }
            }
        }
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.onThreeFingerTap = onThreeFingerTap
        // MTKView owns drawable resizing; the compositor reads drawableSize in
        // physical pixels rather than assuming points or a fixed phone ratio.
    }

    static func dismantleUIView(_ uiView: MTKView, coordinator: Coordinator) {
        coordinator.renderer?.stopRuntimeCompositor()
        coordinator.renderer = nil
    }

    final class Coordinator: NSObject {
        var renderer: KLiOSSBSRenderer?
        var onThreeFingerTap: (() -> Void)?

        @objc func handleThreeFingerTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended else { return }
            onThreeFingerTap?()
        }
    }
}
