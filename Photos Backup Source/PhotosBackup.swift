import AppKit
import Photos
import SwiftUI

private let fm = FileManager.default

struct ExportItem {
    let resource: PHAssetResource
    let cacheKey: String?
    let timestamp: String
    let legacyCandidates: [String]
}

final class BackupModel: ObservableObject {
    @Published var running = false
    @Published var progressPercent: Int?
    private var indexRun: UUID?
    private var lastIndexUpdate = 0
    @Published private(set) var destination = BackupDestination.load()
    var configured: Bool { destination != nil }
    @Published var message = UserDefaults.standard.string(forKey: "lastResultEnglish") ?? "Choose a backup folder."
    @Published var pendingConfirmation = false
    @Published var pendingLegacyConfirmation = false

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = destination.map { URL(fileURLWithPath: $0.path, isDirectory: true) } ?? BackupDestination.initialFolder
        panel.prompt = "Choose Backup Folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let bookmark = try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
            let selected = try BackupDestination(bookmark: bookmark, folder: url)
            try selected.save()
            destination = selected
            message = "Backup folder changed. Run a preview first."
        } catch {
            message = error.localizedDescription
        }
    }

    @MainActor
    func run(preview: Bool, automatic: Bool = false, renameLegacy: Bool = false) {
        guard !running else { return }
        running = true
        message = preview ? "Reading the Photos library…" : "Checking the backup…"
        Task {
            do {
                message = try await performExport(preview: preview, automatic: automatic, renameLegacy: renameLegacy)
            } catch {
                message = error.localizedDescription
            }
            UserDefaults.standard.set(message, forKey: "lastResultEnglish")
            indexRun = nil
            progressPercent = nil
            running = false
        }
    }

    @MainActor
    private func performExport(preview: Bool, automatic: Bool, renameLegacy: Bool) async throws -> String {
        guard let selected = destination else {
            throw BackupError("Choose a backup folder in Photos Backup first.")
        }
        var stale = false
        let folder: URL
        do {
            folder = try URL(resolvingBookmarkData: selected.bookmark, options: [.withSecurityScope, .withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale)
        } catch {
            throw BackupError("Backup folder unavailable. Reconnect the drive or choose the folder again.")
        }
        guard folder.startAccessingSecurityScopedResource() else {
            throw BackupError("Could not access the backup folder. Choose it again.")
        }
        defer { folder.stopAccessingSecurityScopedResource() }
        try selected.validate(folder)
        if stale {
            let refreshed = try folder.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
            let updated = selected.refreshed(bookmark: refreshed)
            try updated.save()
            destination = updated
        }

        var authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if authorization == .notDetermined && !automatic {
            authorization = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        guard authorization == .authorized else {
            throw BackupError("Click Preview in Photos Backup and allow library access in System Settings → Privacy & Security → Photos.")
        }

        let support = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        let indexURL = support.appendingPathComponent("Photos Backup", isDirectory: true).appendingPathComponent(selected.indexFilename)
        message = "Scanning existing backups…\nFiles counted: 0"
        let scanID = UUID()
        indexRun = scanID
        lastIndexUpdate = 0
        let scan = try await Task.detached(priority: .utility) { [weak self] in
            var index = try BackupIndex.load(from: indexURL)
            var updateNumber = 0
            let names = try index.scan(folder, preview: preview) { [weak self] progress in
                updateNumber += 1
                let update = updateNumber
                Task { @MainActor [weak self] in
                    guard let self, self.indexRun == scanID, update > self.lastIndexUpdate else { return }
                    self.lastIndexUpdate = update
                    self.showScanProgress(progress)
                }
            }
            if !preview { try index.save(to: indexURL) }
            return (index, names)
        }.value
        indexRun = nil
        progressPercent = nil
        message = "Checking the Photos library…"
        var (backupIndex, names) = scan

        let legacyFiles = renameLegacy ? backupIndex.legacyFilesByAsset() : [:]
        var remainingLegacy = Set(legacyFiles.values.flatMap { $0 })
        if renameLegacy && remainingLegacy.isEmpty { return "This folder has no legacy UUID filenames." }
        let assets = PHAsset.fetchAssets(with: nil)
        let originalTypes: Set<PHAssetResourceType> = [.photo, .video, .pairedVideo, .alternatePhoto]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss"
        var items = [ExportItem]()
        var excluded = 0
        var existing = 0
        for index in 0..<assets.count {
            if index.isMultiple(of: 200) {
                message = "Checking the Photos library…\nItems checked: \(index.formatted()) / \(assets.count.formatted())"
                await Task.yield()
            }
            let asset = assets.object(at: index)
            guard let date = asset.creationDate ?? asset.addedDate else { excluded += 1; continue }
            let legacyCandidates: [String]
            if renameLegacy {
                guard let id = UUID(uuidString: String(asset.localIdentifier.prefix(36))),
                      let candidates = legacyFiles[id] else { continue }
                legacyCandidates = candidates
            } else {
                legacyCandidates = []
            }
            let originals = PHAssetResource.assetResources(for: asset).filter { originalTypes.contains($0.type) }
            if originals.isEmpty { excluded += 1 }
            let grouped = Dictionary(grouping: originals) { "\($0.type.rawValue)\u{0}\($0.originalFilename)" }
            let timestamp = formatter.string(from: date)
            for (identifier, resources) in grouped {
                let revision = asset.modificationDate?.timeIntervalSinceReferenceDate.description ?? ""
                let key = [asset.localIdentifier, revision, identifier].joined(separator: "\u{0}")
                if !renameLegacy, resources.count == 1, let digest = backupIndex.resources[key],
                   try backupIndex.contains(digest, names: names, in: folder) {
                    existing += 1
                    continue
                }
                for resource in resources {
                    items.append(ExportItem(resource: resource, cacheKey: resources.count == 1 ? key : nil, timestamp: timestamp, legacyCandidates: legacyCandidates))
                }
            }
        }
        let excludedSummary = "Items missing a date or an exportable original: \(excluded)."
        if preview {
            return "Confirmed backups: \(existing). Originals still to compare: \(items.count).\n" + excludedSummary
        }

        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        var failures = 0
        var copied = 0
        var renamed = 0
        var lastError = ""
        for (index, item) in items.enumerated() {
            message = "Processing original \(index + 1) of \(items.count)…"
            progressPercent = Int(Double(index) / Double(items.count) * 100)
            let temporary = folder.appendingPathComponent(".photos-backup-\(UUID().uuidString).partial")
            do {
                try selected.validate(folder)
                let candidates = item.legacyCandidates.filter { remainingLegacy.contains($0) }
                if renameLegacy && candidates.isEmpty { continue }
                defer { try? fm.removeItem(at: temporary) }
                let cachedDigest = renameLegacy ? item.cacheKey.flatMap { backupIndex.resources[$0] } : nil
                let downloaded: IndexedFile?
                if cachedDigest == nil {
                    try await PHAssetResourceManager.default().writeData(for: item.resource, toFile: temporary, options: options)
                    downloaded = try await Task.detached(priority: .utility) { try IndexedFile.hash(temporary) }.value
                } else {
                    downloaded = nil
                }
                try selected.validate(folder)
                if renameLegacy {
                    guard let digest = cachedDigest ?? downloaded?.digest else { continue }
                    if let oldName = try backupIndex.renameLegacy(candidates, digest: digest, originalFilename: item.resource.originalFilename,
                                                                  timestamp: item.timestamp, in: folder, names: &names) {
                        remainingLegacy.remove(oldName)
                        renamed += 1
                        if let key = item.cacheKey { backupIndex.resources[key] = digest }
                    }
                } else if let entry = downloaded {
                    if try backupIndex.store(temporary, entry: entry, originalFilename: item.resource.originalFilename,
                                             timestamp: item.timestamp, in: folder, names: &names) {
                        copied += 1
                    } else {
                        existing += 1
                    }
                    if let key = item.cacheKey { backupIndex.resources[key] = entry.digest }
                }
            } catch {
                failures += 1
                lastError = error.localizedDescription
                do { try selected.validate(folder) } catch {
                    try? backupIndex.save(to: indexURL)
                    throw BackupError("Backup stopped because the folder disconnected. Files will be checked again on the next run.")
                }
            }
        }
        if !items.isEmpty {
            progressPercent = 100
            try backupIndex.save(to: indexURL)
        }

        let time = Date.now.formatted(date: .abbreviated, time: .shortened)
        let failureSummary = failures == 0 ? "" : "\nOriginals that failed to process: \(failures). \(lastError)"
        if renameLegacy {
            return "\(time) · Legacy files renamed: \(renamed). Unmatched: \(remainingLegacy.count)." + failureSummary
        }
        return "\(time) · Files exported: \(copied). Already backed up: \(existing).\n" + excludedSummary + failureSummary
    }

    @MainActor
    private func showScanProgress(_ progress: BackupScanProgress) {
        switch progress {
        case let .counting(files):
            message = "Scanning existing backups…\nFiles counted: \(files.formatted())"
        case let .hashing(completed, total, bytesRead, totalBytes, elapsed):
            let fraction = Double(bytesRead) / Double(totalBytes)
            progressPercent = min(completed == total ? 100 : 99, Int(100 * fraction))
            let read = ByteCountFormatter.string(fromByteCount: bytesRead, countStyle: .file)
            let planned = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
            message = "Comparing existing backups…\nFiles compared: \(completed.formatted()) / \(total.formatted()) · \(read) / \(planned)"
            if completed < total && elapsed >= 3 && fraction > 0 && fraction < 1 {
                let formatter = DateComponentsFormatter()
                formatter.allowedUnits = [.hour, .minute, .second]
                formatter.unitsStyle = .abbreviated
                formatter.maximumUnitCount = 2
                if let eta = formatter.string(from: max(1, elapsed * (1 - fraction) / fraction)) {
                    message += "\nEstimated time left for this step: \(eta)"
                }
            }
        }
    }

}

struct BackupStatusView: View {
    let message: String
    let running: Bool
    let progressPercent: Int?

    private var statusText: some View {
        Text(message)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .vertical) {
                statusText
                ScrollView { statusText }
                    .frame(height: 72)
                    .scrollBounceBehavior(.basedOnSize)
            }
            .frame(maxHeight: 72)

            if running {
                if let progress = progressPercent {
                    HStack {
                        ProgressView(value: Double(progress), total: 100)
                            .accessibilityLabel("Backup progress")
                        Text("\(progress)%").monospacedDigit()
                    }
                } else {
                    ProgressView().progressViewStyle(.linear)
                        .accessibilityLabel("Preparing backup")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(12)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }
}

@main
struct PhotosBackupApp: App {
    @StateObject private var model = BackupModel()
    @AppStorage("automatorEnabled") private var automatorEnabled = false

    var body: some Scene {
        Window("Photos Backup", id: "backup") {
            VStack(alignment: .leading, spacing: 14) {
                Text("Photos Backup").font(.title2.bold())
                if let path = model.destination?.path {
                    Text(path)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(path)
                        .accessibilityLabel("Backup destination: \(path)")
                }
                HStack {
                    Button("Choose Backup Folder…") { model.chooseFolder() }
                    Spacer()
                    Button("Preview") { model.run(preview: true) }.disabled(!model.configured)
                    Button("Back Up Now") { model.pendingConfirmation = true }
                        .buttonStyle(.borderedProminent).disabled(!model.configured)
                        .confirmationDialog("Export originals to the current backup folder?", isPresented: $model.pendingConfirmation, titleVisibility: .visible) {
                            Button("Start Backup") { model.run(preview: false) }
                        } message: {
                            Text(model.destination?.path ?? "")
                        }
                }.disabled(model.running)
                HStack {
                    Toggle("Allow Automator Backups", isOn: $automatorEnabled)
                    Spacer()
                    Button("Rename Legacy UUID Files…") { model.pendingLegacyConfirmation = true }
                        .confirmationDialog("Rename legacy UUID files in the current folder?", isPresented: $model.pendingLegacyConfirmation, titleVisibility: .visible) {
                            Button("Compare and Rename") { model.run(preview: false, renameLegacy: true) }
                        } message: {
                            Text("Photos Backup compares file contents and renames only confirmed matches.")
                        }
                }.disabled(!model.configured || model.running)
                BackupStatusView(message: model.message, running: model.running, progressPercent: model.progressPercent)
            }
            .padding(24)
            .frame(width: 520)
            .onOpenURL { url in
                guard url.scheme == "photos-backup" else { return }
                if url.host == "backup" {
                    guard automatorEnabled else {
                        if !model.running { model.message = "Turn on Allow Automator Backups in Photos Backup first." }
                        return
                    }
                    model.run(preview: false, automatic: true)
                }
                if url.host == "preview" { model.run(preview: true) }
            }
        }
        .windowResizability(.contentSize)
    }
}
