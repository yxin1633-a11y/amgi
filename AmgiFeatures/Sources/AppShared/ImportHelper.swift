//
//  ImportHelper.swift
//  AppShared
//
//  Created by Vladimir Gusev on 30.03.2026.
//

import AnkiBackend
public import AnkiKit
import AnkiServices
import Dependencies
public import Foundation
import Theme

enum ImportError: Error, LocalizedError {
    case accessDenied
    case unreadableFile(String)
    case transitionInProgress
    case importFailed(String)

    var errorDescription: String? {
        switch self {
        case .accessDenied:
            return L("Cannot access the selected file")
        case .unreadableFile(let detail):
            return L("Cannot read the selected file: \(detail)")
        case .transitionInProgress:
            return L("Cannot restore backup while another operation is in progress.")
        case .importFailed(let msg):
            return msg
        }
    }
}

public enum ImportHelper {
    public static func isSupportedPackageURL(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "apkg" || ext == "colpkg"
    }

    public static func isCollectionPackageURL(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "colpkg"
    }

    public static func cleanupInboxFileIfNeeded(_ url: URL) {
        if isInDocumentsInbox(url) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Returns `.apkg` and `.colpkg` files placed directly in the app's
    /// `Documents/` directory (accessible via the iOS Files app when
    /// `UIFileSharingEnabled` is enabled), sorted by filename.
    public static func documentsPackageURLs() -> [URL] {
        guard let documentsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
              let entries = try? FileManager.default.contentsOfDirectory(
                  at: documentsDir,
                  includingPropertiesForKeys: [.isRegularFileKey],
                  options: [.skipsHiddenFiles]
              )
        else { return [] }

        return entries
            .filter { url in
                guard isSupportedPackageURL(url) else { return false }
                let isRegular = (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? true
                return isRegular
            }
            .sorted {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }
    }

    public static func importPackage(from url: URL) async throws -> String {
        if isCollectionPackageURL(url) {
            return try await importCollectionPackage(from: url)
        }
        let tempFile = try await copyPackageToTemporaryFile(from: url)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        @Dependency(\.importExportService) var importExportService
        let path = tempFile.path
        return try await backendOffload { try importExportService.importAnkiPackage(path) }
    }

    public static func importCollectionPackage(from url: URL) async throws -> String {
        let admitted = await MainActor.run { CollectionLifecycle.shared.beginTransition() }
        guard admitted else {
            cleanupInboxFileIfNeeded(url)
            throw ImportError.transitionInProgress
        }

        do {
            await CollectionLifecycle.shared.drain()

            let tempFile = try await copyPackageToTemporaryFile(from: url)
            defer { try? FileManager.default.removeItem(at: tempFile) }

            @Dependency(\.importExportService) var importExportService
            let path = tempFile.path
            try await backendOffload { try importExportService.importCollectionPackage(path) }
            await MainActor.run {
                CollectionLifecycle.shared.finishTransition(collectionUnchanged: true)
            }
            return L("Collection backup restored.")
        } catch {
            await MainActor.run {
                CollectionLifecycle.shared.finishTransition(collectionUnchanged: true)
            }
            throw error
        }
    }

    @concurrent
    private static func copyPackageToTemporaryFile(from url: URL) async throws -> URL {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped {
                url.stopAccessingSecurityScopedResource()
            }
            if isInDocumentsInbox(url) {
                try? FileManager.default.removeItem(at: url)
            }
        }

        let ext = url.pathExtension.lowercased() == "colpkg" ? "colpkg" : "apkg"
        let tempDir = FileManager.default.temporaryDirectory
        let tempFile = tempDir.appendingPathComponent("amgi-import-\(UUID().uuidString).\(ext)")
        try? FileManager.default.removeItem(at: tempFile)

        do {
            try FileManager.default.copyItem(at: url, to: tempFile)
            return tempFile
        } catch let directCopyError {
            try? FileManager.default.removeItem(at: tempFile)

            var coordinationError: NSError?
            var readError: (any Error)?
            var copied = false

            let coordinator = NSFileCoordinator()
            coordinator.coordinate(
                readingItemAt: url,
                options: .withoutChanges,
                error: &coordinationError
            ) { mappedURL in
                do {
                    try? FileManager.default.removeItem(at: tempFile)
                    do {
                        try FileManager.default.copyItem(at: mappedURL, to: tempFile)
                    } catch {
                        try? FileManager.default.removeItem(at: tempFile)
                        let data = try Data(contentsOf: mappedURL, options: .mappedIfSafe)
                        try data.write(to: tempFile, options: .atomic)
                    }
                    copied = true
                } catch {
                    readError = error
                }
            }

            if copied {
                return tempFile
            }
            try? FileManager.default.removeItem(at: tempFile)
            let underlying: any Error = readError ?? coordinationError ?? directCopyError
            throw ImportError.unreadableFile(underlying.localizedDescription)
        }
    }

    private static func isInDocumentsInbox(_ url: URL) -> Bool {
        guard let documentsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return false
        }
        let inboxComponents = documentsDir
            .appendingPathComponent("Inbox", isDirectory: true)
            .resolvingSymlinksInPath()
            .pathComponents
        let fileComponents = url.resolvingSymlinksInPath().pathComponents
        return fileComponents.starts(with: inboxComponents) && fileComponents.count > inboxComponents.count
    }

    /// Exports a single deck as an `.apkg` file in the temporary directory and
    /// returns the URL. The default options preserve scheduling, deck configs,
    /// and media — matching upstream Anki's "Export including media" preset.
    public static func exportDeck(
        deckId: DeckID,
        deckName: String,
        withScheduling: Bool = true,
        withDeckConfigs: Bool = true,
        withMedia: Bool = true
    ) throws -> URL {
        let safeName = deckName
            .replacingOccurrences(of: "::", with: "-")
            .replacingOccurrences(of: "/", with: "-")
        let filename = "\(safeName).apkg"
        let tempDir = FileManager.default.temporaryDirectory
        let outPath = tempDir.appendingPathComponent(filename)
        try? FileManager.default.removeItem(at: outPath)

        @Dependency(\.importExportService) var importExportService
        _ = try importExportService.exportDeckPackage(
            deckId,
            outPath.path,
            withScheduling,
            withDeckConfigs,
            withMedia,
            false  // legacy
        )

        return outPath
    }
}
