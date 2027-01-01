//
//  DeckImportModifier.swift
//  AppShared
//
//  Created by Vladimir Gusev on 13.06.2026.
//

public import Foundation
public import SwiftUI
import Theme
import UniformTypeIdentifiers
#if canImport(UIKit) && !os(watchOS)
import UIKit
#endif

private enum ImportAlert: Equatable, Sendable {
    case succeeded(String, collectionReplaced: Bool)
    case failed(String)

    var title: String {
        switch self {
        case .succeeded: L("Import Complete")
        case .failed: L("Couldn't import deck")
        }
    }

    var message: String {
        switch self {
        case .succeeded(let summary, _): summary
        case .failed(let message): message
        }
    }
}

private struct DeckImportModifier: ViewModifier {
    @Binding var isPresented: Bool
    @Binding var incomingURL: URL?
    let onRefresh: () -> Void

    @State private var showDocumentPicker = false
    @State private var showSourceDialog = false
    @State private var documentsPackages: [URL] = []
    @State private var pendingCollectionBackupURL: URL?
    @State private var status: ImportStatusBanner.Status?
    @State private var alert: ImportAlert?

    func body(content: Content) -> some View {
        pickerHost(for: content)
            .onChange(of: isPresented) { _, newValue in
                guard newValue else {
                    showDocumentPicker = false
                    return
                }
                let localPackages = ImportHelper.documentsPackageURLs()
                if localPackages.isEmpty {
                    showDocumentPicker = true
                } else {
                    documentsPackages = localPackages
                    showSourceDialog = true
                    isPresented = false
                }
            }
            .onChange(of: showDocumentPicker) { _, newValue in
                if !newValue, isPresented {
                    isPresented = false
                }
            }
            .onChange(of: incomingURL, initial: true) { _, url in
                guard let url else { return }
                incomingURL = nil
                importURL(url, afterPickerDismissal: false)
            }
            .confirmationDialog(
                L("Import Deck"),
                isPresented: $showSourceDialog,
                titleVisibility: .visible
            ) {
                ForEach(documentsPackages, id: \.self) { url in
                    Button(url.lastPathComponent) {
                        importURL(url, afterPickerDismissal: true)
                    }
                }
                Button(L("Choose from Files…")) {
                    showDocumentPicker = true
                }
                Button(L("Cancel"), role: .cancel) {}
            } message: {
                Text("Select a package from Amgi's Files folder, or browse all files.", bundle: .module)
            }
            .overlay(alignment: .top) { ImportStatusBanner(status: status) }
            .animation(AmgiMotion.momentum, value: status)
            .alert(
                L("Restore Collection Backup?"),
                isPresented: Binding(
                    get: { pendingCollectionBackupURL != nil },
                    set: { isShowing in
                        if !isShowing, let url = pendingCollectionBackupURL {
                            ImportHelper.cleanupInboxFileIfNeeded(url)
                            pendingCollectionBackupURL = nil
                        }
                    }
                ),
                presenting: pendingCollectionBackupURL
            ) { url in
                Button(L("Restore"), role: .destructive) {
                    pendingCollectionBackupURL = nil
                    runImport(url, isCollectionPackage: true, afterPickerDismissal: false)
                }
                Button(L("Cancel"), role: .cancel) {
                    ImportHelper.cleanupInboxFileIfNeeded(url)
                    pendingCollectionBackupURL = nil
                }
            } message: { _ in
                Text("Restoring a .colpkg backup will replace all existing decks and study history in the current profile. Continue?", bundle: .module)
            }
            .alert(
                alert?.title ?? "",
                isPresented: Binding(
                    get: { alert != nil },
                    set: { isShowing in
                        if !isShowing {
                            let dismissed = alert
                            alert = nil
                            if case .succeeded(_, true) = dismissed {
                                CollectionLifecycle.shared.notifyCollectionReplaced()
                            }
                        }
                    }
                ),
                presenting: alert
            ) { _ in
                Button(L("OK"), role: .cancel) {}
            } message: { item in
                Text(item.message)
            }
    }

    @ViewBuilder
    private func pickerHost(for content: Content) -> some View {
        #if canImport(UIKit) && !os(watchOS)
        content.background {
            DocumentPickerPresenter(isPresented: $showDocumentPicker) { url in
                importURL(url, afterPickerDismissal: true)
            }
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        }
        #else
        content.fileImporter(isPresented: $showDocumentPicker, allowedContentTypes: [.item, .data]) { result in
            handleFileImporterResult(result)
        }
        #endif
    }
}

private extension DeckImportModifier {
    #if !canImport(UIKit) || os(watchOS)
    func handleFileImporterResult(_ result: Result<URL, any Error>) {
        switch result {
        case .success(let url):
            importURL(url, afterPickerDismissal: true)
        case .failure(let error):
            presentAlert(.failed(L("Could not select file: \(error.localizedDescription)")), delay: .milliseconds(450))
        }
    }
    #endif

    func importURL(_ url: URL, afterPickerDismissal: Bool) {
        if case .importing = status { return }

        guard ImportHelper.isSupportedPackageURL(url) else {
            presentAlert(
                .failed(L("Unsupported file type. Please select an .apkg or .colpkg file.")),
                delay: afterPickerDismissal ? .milliseconds(450) : .zero
            )
            return
        }

        if ImportHelper.isCollectionPackageURL(url) {
            if afterPickerDismissal {
                Task {
                    try? await Task.sleep(for: .milliseconds(450))
                    pendingCollectionBackupURL = url
                }
            } else {
                pendingCollectionBackupURL = url
            }
            return
        }

        runImport(url, isCollectionPackage: false, afterPickerDismissal: afterPickerDismissal)
    }

    func runImport(_ url: URL, isCollectionPackage: Bool, afterPickerDismissal: Bool) {
        if case .importing = status { return }

        let startedAt = ContinuousClock.now
        let minimumAlertDelay: Duration = afterPickerDismissal ? .milliseconds(450) : .zero
        Task {
            status = .importing(fileName: url.lastPathComponent)
            do {
                let summary = isCollectionPackage
                    ? try await ImportHelper.importCollectionPackage(from: url)
                    : try await ImportHelper.importPackage(from: url)
                onRefresh()
                status = .finished(summary: summary)
                await waitRemainingDelay(since: startedAt, minimum: minimumAlertDelay)
                alert = .succeeded(summary, collectionReplaced: isCollectionPackage)
                try? await Task.sleep(for: .seconds(3))
                if case .finished = status {
                    status = nil
                }
            } catch {
                status = nil
                await waitRemainingDelay(since: startedAt, minimum: minimumAlertDelay)
                alert = .failed(error.localizedDescription)
            }
        }
    }

    func presentAlert(_ item: ImportAlert, delay: Duration) {
        if delay == .zero {
            alert = item
            return
        }
        Task {
            try? await Task.sleep(for: delay)
            alert = item
        }
    }

    func waitRemainingDelay(since startedAt: ContinuousClock.Instant, minimum: Duration) async {
        guard minimum > .zero else { return }
        let elapsed = startedAt.duration(to: .now)
        if elapsed < minimum {
            try? await Task.sleep(for: minimum - elapsed)
        }
    }
}

#if canImport(UIKit) && !os(watchOS)
private struct DocumentPickerPresenter: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let onPick: (URL) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(isPresented: $isPresented, onPick: onPick)
    }

    func makeUIViewController(context: Context) -> UIViewController {
        let host = UIViewController()
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        return host
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        context.coordinator.isPresented = $isPresented
        context.coordinator.onPick = onPick
        if isPresented {
            context.coordinator.presentIfNeeded(from: uiViewController)
        } else {
            context.coordinator.dismissIfNeeded()
        }
    }

    static func dismantleUIViewController(_ uiViewController: UIViewController, coordinator: Coordinator) {
        coordinator.cancel()
    }

    @MainActor
    final class Coordinator: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
        var isPresented: Binding<Bool>
        var onPick: (URL) -> Void

        private var isPresenting = false
        private weak var presentedPicker: UIDocumentPickerViewController?
        private var presentTask: Task<Void, Never>?

        init(isPresented: Binding<Bool>, onPick: @escaping (URL) -> Void) {
            self.isPresented = isPresented
            self.onPick = onPick
        }

        func presentIfNeeded(from host: UIViewController) {
            guard !isPresenting, presentedPicker == nil else { return }
            isPresenting = true
            presentTask?.cancel()
            presentTask = Task { [weak self, weak host] in
                guard let self else { return }
                for _ in 0..<10 {
                    guard !Task.isCancelled, self.isPresented.wrappedValue, let host else {
                        self.isPresenting = false
                        return
                    }
                    if let presenter = self.readyPresenter(for: host) {
                        let picker = UIDocumentPickerViewController(
                            forOpeningContentTypes: [.item, .data],
                            asCopy: true
                        )
                        picker.allowsMultipleSelection = false
                        picker.delegate = self
                        picker.presentationController?.delegate = self
                        self.presentedPicker = picker
                        presenter.present(picker, animated: true)
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(250))
                }
                self.isPresenting = false
                self.isPresented.wrappedValue = false
            }
        }

        func dismissIfNeeded() {
            presentTask?.cancel()
            presentTask = nil
            isPresenting = false
            if let picker = presentedPicker {
                presentedPicker = nil
                if picker.presentingViewController != nil, !picker.isBeingDismissed {
                    picker.dismiss(animated: true)
                }
            }
        }

        func cancel() {
            presentTask?.cancel()
            presentTask = nil
            isPresenting = false
        }

        private func readyPresenter(for host: UIViewController) -> UIViewController? {
            guard let root = host.view.window?.rootViewController ?? host.parent else {
                return nil
            }
            var top = root
            while let presented = top.presentedViewController {
                if presented.isBeingDismissed || presented.isBeingPresented {
                    return nil
                }
                top = presented
            }
            if top.isBeingDismissed || top.isBeingPresented {
                return nil
            }
            if top is UIAlertController {
                return nil
            }
            return top
        }

        private func finishPresentation() {
            presentTask?.cancel()
            presentTask = nil
            presentedPicker = nil
            isPresenting = false
            if isPresented.wrappedValue {
                isPresented.wrappedValue = false
            }
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finishPresentation()
            if let url = urls.first {
                onPick(url)
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            finishPresentation()
        }

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            finishPresentation()
        }
    }
}
#endif

extension View {
    public func deckImport(
        isPresented: Binding<Bool>,
        incomingURL: Binding<URL?> = .constant(nil),
        onRefresh: @escaping () -> Void
    ) -> some View {
        modifier(
            DeckImportModifier(
                isPresented: isPresented,
                incomingURL: incomingURL,
                onRefresh: onRefresh
            )
        )
    }
}
