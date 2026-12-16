import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class V3TweakSelection: ObservableObject {
    struct LocalDylib: Codable, Identifiable {
        let url: URL
        var isSelected: Bool

        var id: String { url.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased() }
        var name: String { url.lastPathComponent }
    }

    private static let localDylibsKey = "v3LocalDylibs"
    @Published private(set) var localDylibs: [LocalDylib] = {
        guard let data = UserDefaults.standard.data(forKey: localDylibsKey),
              let entries = try? JSONDecoder().decode([LocalDylib].self, from: data) else { return [] }
        return entries
    }()

    var selectedLocalDylibs: [URL] { localDylibs.filter(\.isSelected).map(\.url) }

    func addLocalDylibs(_ urls: [URL]) throws {
        let additions = urls.map { LocalDylib(url: $0.standardizedFileURL, isSelected: true) }
        let names = Set(additions.map(\.id))
        guard names.count == additions.count else {
            throw V3OptionalDylibs.fail("Choose only one custom dylib for each filename.")
        }
        for entry in additions {
            try V3OptionalDylibs.validate(V3OptionalDylibs.read(entry.url).data)
        }
        let updated = localDylibs.filter { !names.contains($0.id) } + additions
        try saveLocalDylibs(updated)
    }

    func setLocalDylib(_ id: String, selected: Bool) throws {
        guard let index = localDylibs.firstIndex(where: { $0.id == id }) else { return }
        var updated = localDylibs
        updated[index].isSelected = selected
        try saveLocalDylibs(updated)
    }

    func removeLocalDylib(_ id: String) throws {
        try saveLocalDylibs(localDylibs.filter { $0.id != id })
    }

    private func saveLocalDylibs(_ entries: [LocalDylib]) throws {
        let data = try JSONEncoder().encode(entries)
        UserDefaults.standard.set(data, forKey: Self.localDylibsKey)
        localDylibs = entries
    }

    @Published private(set) var tweaks: [V3Tweak] = []
    @Published private(set) var selected = Set<String>()
    @Published private(set) var status: String?
    @Published private(set) var sourceWarning: String?
    private var overrides: [String: Bool] = [:]
    private var overridesKey: String?
    // Old preferences lack a source. Honor opt-outs without transferring consent.
    private let legacyPreferences = UserDefaults.standard.dictionary(forKey: "v3TweakOverrides") as? [String: Bool] ?? [:]
    private var catalog: V3TweakCatalog?
    private var pending = [String: Task<Void, Never>]()

    func refresh() async {
        guard !Task.isCancelled else { return }
        pending.values.forEach { $0.cancel() }
        pending.removeAll()
        let key = "v3TweakOverrides/official"
        if overridesKey != key {
            overridesKey = key
            overrides = UserDefaults.standard.dictionary(forKey: key) as? [String: Bool] ?? [:]
            tweaks = []
            selected = []
            status = "Loading catalog…"
        }
        let cache = V3TweakCatalog.defaultCacheDirectory
        let catalog = V3TweakCatalog(cacheDirectory: cache)
        self.catalog = catalog
        do {
            let snapshot = try await catalog.refresh()
            try Task.checkCancellation()
            guard self.catalog === catalog else { return }
            tweaks = snapshot.tweaks
            selected = Set(tweaks.filter {
                overrides[$0.preferenceID] ?? (legacyPreferences[$0.id] != false &&
                    $0.isSelectedByDefault)
            }.map(\.id))
            status = snapshot.isCached ? "Showing the last saved catalog." : nil
            sourceWarning = snapshot.sourceWarning
            if tweaks.isEmpty {
                status = snapshot.isCached ? "The saved catalog is empty." : "The catalog is empty."
            }
            for tweak in tweaks where selected.contains(tweak.id) {
                prefetch(tweak)
            }
        } catch is CancellationError {
        } catch {
            guard self.catalog === catalog else { return }
            tweaks = []
            selected = []
            status = error.localizedDescription
        }
    }

    func setSelected(_ enabled: Bool, tweak: V3Tweak) {
        guard let overridesKey, tweaks.contains(tweak) else { return }
        overrides[tweak.preferenceID] = enabled
        UserDefaults.standard.set(overrides, forKey: overridesKey)
        if enabled {
            selected.insert(tweak.id)
            prefetch(tweak)
        } else {
            selected.remove(tweak.id)
            pending.removeValue(forKey: tweak.id)?.cancel()
        }
    }

    struct Snapshot {
        fileprivate let overrides: [String: Bool]
        fileprivate let selected: Set<String>
        fileprivate let localDylibs: [LocalDylib]
    }

    func snapshot() -> Snapshot {
        Snapshot(overrides: overrides, selected: selected, localDylibs: localDylibs)
    }

    func restore(_ snapshot: Snapshot) {
        overrides = snapshot.overrides
        if let overridesKey {
            UserDefaults.standard.set(overrides, forKey: overridesKey)
        }
        for id in selected.subtracting(snapshot.selected) {
            pending.removeValue(forKey: id)?.cancel()
        }
        selected = snapshot.selected.intersection(Set(tweaks.map(\.id)))
        try? saveLocalDylibs(snapshot.localDylibs)
    }

    func artifacts(for selection: [V3Tweak]) async throws -> [URL] {
        guard !selection.isEmpty else { return [] }
        guard let catalog else { throw V3TweakCatalog.CatalogError.invalidResponse }
        var urls: [URL] = []
        for tweak in selection {
            urls += try await catalog.cachedArtifacts(for: tweak)
        }
        return urls
    }

    func substrate(for selection: [V3Tweak]) async throws -> [String: Data]? {
        guard selection.contains(where: { $0.requiresSubstrate == true }) else { return nil }
        guard let catalog else { throw V3TweakCatalog.CatalogError.invalidResponse }
        return try await catalog.substrateFramework()
    }

    private func prefetch(_ tweak: V3Tweak) {
        guard let catalog else { return }
        pending[tweak.id]?.cancel()
        pending[tweak.id] = Task {
            do {
                _ = try await catalog.cachedArtifacts(for: tweak)
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled, self.catalog === catalog else { return }
                status = error.localizedDescription
            }
        }
    }
}

struct V3TweakSelectionView: View {
    @ObservedObject var model: V3TweakSelection
    let method: V3InstallMethod?
    var updateInstalledTweaks: (() -> Void)?
    @State private var refreshRequest = 0
    @State private var confirmation: V3Tweak?
    @State private var describedTweakID: String?
    @State private var localDylibError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Tweaks").font(.headline)
                Spacer()
                if let updateInstalledTweaks {
                    Button("Update Tweaks", action: updateInstalledTweaks)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(model.tweaks.isEmpty)
                }
                Button {
                    refreshRequest += 1
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
            }
            if let status = model.status {
                Text(status).foregroundStyle(.secondary)
            }
            if !model.tweaks.isEmpty {
                VStack(spacing: 0) {
                    ForEach(model.tweaks) { tweak in
                        if tweak.id != model.tweaks.first?.id {
                            Divider().padding(.leading, 58)
                        }
                        tweakRow(tweak)
                    }
                }
                .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
                .overlay {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(.primary.opacity(0.08))
                        .allowsHitTesting(false)
                }
            }
            if method == .directInstall {
                localDylibControls
            }
        }
        .task(id: refreshRequest) {
            repeat {
                await model.refresh()
                try? await Task.sleep(for: .seconds(7200))
            } while !Task.isCancelled
        }
        .alert(item: $confirmation) { tweak in
            let removing = model.selected.contains(tweak.id)
            return Alert(
                title: Text(removing ? "Disable \(tweak.name)?" : "Enable Binary Patch?"),
                message: Text(removing ? (tweak.disableWarning ?? "") : "This tweak can execute downloaded Python code with your user permissions and modify the game. Enable it only if you trust its publisher."),
                primaryButton: .default(Text(removing ? "Disable" : "Enable")) {
                    model.setSelected(!removing, tweak: tweak)
                },
                secondaryButton: .cancel()
            )
        }
    }

    private var localDylibControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(model.localDylibs) { entry in
                HStack(spacing: 12) {
                    Image(systemName: "doc.badge.gearshape")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(entry.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Toggle(isOn: Binding(
                        get: { entry.isSelected },
                        set: { enabled in
                            do {
                                try model.setLocalDylib(entry.id, selected: enabled)
                                localDylibError = nil
                            } catch {
                                localDylibError = error.localizedDescription
                            }
                        }
                    )) {
                        Text(entry.name)
                    }
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    Button(role: .destructive) {
                        do {
                            try model.removeLocalDylib(entry.id)
                            localDylibError = nil
                        } catch {
                            localDylibError = error.localizedDescription
                        }
                    } label: {
                        Label("Remove \(entry.name)", systemImage: "minus.circle")
                            .labelStyle(.iconOnly)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .help(updateInstalledTweaks == nil
                          ? "Remove this custom dylib from the list."
                          : "Remove from the list, then click Update Tweaks to apply.")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
                .help(entry.url.path)
            }
            Button(action: chooseLocalDylibs) {
                Label("Add Custom Dylibs…", systemImage: "plus")
            }
            .controlSize(.small)
            if let localDylibError {
                Text(localDylibError).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func chooseLocalDylibs() {
        let panel = NSOpenPanel()
        panel.title = "Choose Custom Dylibs"
        panel.allowedContentTypes = [UTType(filenameExtension: "dylib") ?? .data]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        do {
            try model.addLocalDylibs(panel.urls)
            localDylibError = nil
        } catch {
            localDylibError = error.localizedDescription
        }
    }

    private func tweakRow(_ tweak: V3Tweak) -> some View {
        let kind = tweak.kind == .both ? "Dylib + Python" : tweak.kind == .dylib ? "Dylib" : "Binary patch"
        return HStack(spacing: 12) {
            Image(systemName: tweak.kind.runsScript ? "chevron.left.forwardslash.chevron.right" : "puzzlepiece.extension")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 32, height: 32)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(tweak.name)
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    if let description = tweak.description?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !description.isEmpty {
                        descriptionButton(for: tweak, description: description)
                    }
                }
                if let authors = tweak.authors, !authors.isEmpty {
                    Text(authors.formatted(.list(type: .and)))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 3) {
                Text(tweak.version ?? tweak.revision ?? "").font(.caption.monospacedDigit())
                Text(kind).font(.caption2).foregroundStyle(.secondary)
            }
            .fixedSize()
            Toggle(isOn: Binding(
                get: { model.selected.contains(tweak.id) },
                set: { enabled in
                    if (enabled && tweak.kind != .dylib) || (!enabled && tweak.disableWarning != nil) {
                        confirmation = tweak
                    } else {
                        model.setSelected(enabled, tweak: tweak)
                    }
                }
            )) {
                Text(tweak.name)
            }
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func descriptionButton(for tweak: V3Tweak, description: String) -> some View {
        Button {
            describedTweakID = describedTweakID == tweak.id ? nil : tweak.id
        } label: {
            Image(systemName: "info.circle")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("About \(tweak.name)")
        .help("Show tweak description")
        .popover(isPresented: Binding(
            get: { describedTweakID == tweak.id },
            set: { if !$0 && describedTweakID == tweak.id { describedTweakID = nil } }
        ), arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                Text(tweak.name).font(.headline)
                Text(description)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 250, alignment: .leading)
            .padding(14)
        }
    }
}

struct V3PostInstallTweaksSheet: View {
    @ObservedObject var model: V3TweakSelection
    let method: V3InstallMethod?
    let canApplyToInstalledGame: Bool
    let apply: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var initial: V3TweakSelection.Snapshot?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Choose Tweaks").font(.title2.weight(.semibold))
                Text(canApplyToInstalledGame
                     ? "Fortnite is installed. Pick the tweaks to use, then apply them to the installed game. You can change them later in the Dashboard."
                     : "Fortnite is installed. Pick the tweaks to use. Changes take effect the next time you install with \(method?.title ?? "this method").")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)

            Divider()

            ScrollView {
                V3TweakSelectionView(model: model, method: method)
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider()

            HStack {
                Spacer()
                Button("Skip") {
                    if let initial { model.restore(initial) }
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Apply") {
                    apply()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.tweaks.isEmpty && model.localDylibs.isEmpty)
            }
            .padding(16)
        }
        .frame(minWidth: 420, idealWidth: 560, maxWidth: 760, minHeight: 360, idealHeight: 560, maxHeight: 820)
        .onAppear {
            if initial == nil { initial = model.snapshot() }
        }
    }
}
