import SwiftUI

/// Region management: the remote catalog (download + install with progress),
/// installed regions, and manual .wayfinderpack import.
struct RegionsScreen: View {
    @EnvironmentObject private var regions: RegionStore
    @EnvironmentObject private var catalog: RegionCatalog
    @StateObject private var installer = RegionInstaller()

    @State private var showImporter = false
    @State private var isImporting = false
    @State private var importError: String?

    var body: some View {
        NavigationStack {
            List {
                catalogSection
                installedSection
                importSection
            }
            .navigationTitle("Regions")
            .task {
                if catalog.offers.isEmpty, catalog.lastError == nil {
                    await catalog.load()
                }
            }
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: [.wayfinderPack]) { result in
                if case .success(let url) = result { importPack(url) }
            }
            .alert("Import failed",
                   isPresented: Binding(get: { importError != nil },
                                        set: { if !$0 { importError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(importError ?? "")
            }
        }
    }

    // MARK: - Catalog

    private var catalogSection: some View {
        Section("Available for download") {
            if catalog.isLoading && catalog.offers.isEmpty {
                HStack { ProgressView(); Text("Loading catalog…") }
            }
            if let error = catalog.lastError {
                Text(error).font(.footnote).foregroundStyle(.secondary)
            }
            Button {
                Task { await catalog.load() }
            } label: {
                Label("Refresh catalog", systemImage: "arrow.clockwise")
            }
            .disabled(catalog.isLoading)

            ForEach(catalog.offers) { offer in
                offerRow(offer)
            }
            if catalog.offers.isEmpty && !catalog.isLoading {
                Text("The catalog is empty — publish packs and list them in regions.json.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func offerRow(_ offer: RegionOffer) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(offer.name)
                HStack(spacing: 6) {
                    Text(ByteCountFormatter.string(fromByteCount: offer.bytes,
                                                   countStyle: .file))
                    if let date = offer.osmDataTimestamp {
                        Text(date, style: .date)
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()

            if let active = installer.active, active.id == offer.id {
                if let error = active.error {
                    Button("Retry") { Task { await installer.dismissError(); await installer.install(offer) } }
                        .foregroundStyle(.red)
                } else {
                    ProgressView(value: active.fraction)
                        .frame(width: 90)
                    Text("\(Int(active.fraction * 100))%")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            } else if regions.regions.contains(where: { $0.id == offer.id }) {
                Button("Update") { Task { await installer.install(offer) } }
                    .disabled(installer.active != nil)
            } else {
                Button("Install") { Task { await installer.install(offer) } }
                    .disabled(installer.active != nil)
            }
        }
    }

    // MARK: - Installed

    private var installedSection: some View {
        Section("Installed") {
            ForEach(regions.regions) { region in
                HStack {
                    VStack(alignment: .leading) {
                        Text(region.manifest.name)
                        HStack(spacing: 6) {
                            Text(ByteCountFormatter.string(fromByteCount: region.totalBytes,
                                                           countStyle: .file))
                            Text(region.manifest.osmDataTimestamp, style: .date)
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Remove") { try? regions.remove(region) }
                        .foregroundStyle(.red)
                }
            }
            if regions.regions.isEmpty {
                Text("No regions installed").foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Import

    private var importSection: some View {
        Section {
            Button {
                showImporter = true
            } label: {
                HStack {
                    if isImporting {
                        ProgressView().padding(.trailing, 4)
                    } else {
                        Image(systemName: "square.and.arrow.down").padding(.trailing, 4)
                    }
                    Text(isImporting ? "Importing…" : "Import region pack…")
                }
            }
            .disabled(isImporting)
        } header: {
            Text("From a file")
        } footer: {
            Text("A .wayfinderpack received via AirDrop, Files, or the Files picker.")
        }
    }

    /// Installs off the main thread (packs can be gigabytes); the security-scoped
    /// resource stays open for the whole copy.
    private func importPack(_ url: URL) {
        guard !isImporting else { return }
        isImporting = true
        let store = regions
        Task.detached(priority: .userInitiated) {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            do {
                let region = try store.install(packURL: url)
                await MainActor.run { try? ReviewStore.shared.importSnapshot(from: region) }
            } catch {
                await MainActor.run { self.importError = error.localizedDescription }
            }
            await MainActor.run { self.isImporting = false }
        }
    }
}
