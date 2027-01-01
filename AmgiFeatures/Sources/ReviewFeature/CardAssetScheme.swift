//
//  CardAssetScheme.swift
//  ReviewFeature
//
//  Created by Vladimir Gusev on 16.04.2026.
//

import Foundation
import WebKit
import AmgiCardWeb
import AnkiClients
import Dependencies

@MainActor
final class CardAssetScheme: NSObject, WKURLSchemeHandler {
    enum ByteRangeResult: Equatable, Sendable {
        case ignore
        case satisfiable(ClosedRange<Int>)
        case unsatisfiable(totalLength: Int)
    }

    private enum AssetResponse: Sendable {
        case ok(Data)
        case partial(Data, range: ClosedRange<Int>, totalLength: Int)
        case rangeNotSatisfiable(totalLength: Int)
        case notFound
    }

    /// In-flight asset reads, keyed by task identity.
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]

    /// Resolved once rather than per request — `@Dependency` lookup was
    /// running on every asset a card referenced.
    @Dependency(\.mediaClient) private var mediaClient

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }

        let mediaRoot = mediaClient.folderURL()
        let bundleRoot = Bundle.main.resourceURL

        if url.host?.lowercased() == "media", mediaRoot == nil {
            respond(to: urlSchemeTask, url: url, statusCode: 503, mimeType: "text/plain", data: Data())
            return
        }

        // CardAssetPath.resolve only handles 'media' and 'assets' hosts.
        // For 'card' host, we don't serve files—the baseURL is just for relative URL resolution.
        // This is a no-op for card host; links will be handled by JavaScript handlers.
        guard let fileURL = CardAssetPath.resolve(url: url, mediaRoot: mediaRoot, bundleRoot: bundleRoot) else {
            // Not a resolvable asset path (e.g., 'card' host). Respond with 204 (No Content).
            respond(to: urlSchemeTask, url: url, statusCode: 204, mimeType: "text/plain", data: Data())
            return
        }

        // WKURLSchemeHandler callbacks arrive on the main thread, so reading
        // the file inline stalled the UI mid-render for every image, audio
        // file and MathJax asset a card referenced — worst on cold-cache
        // audio. The read moves off-thread; the task is tracked so a stopped
        // task is never resumed (WebKit answers that with an uncatchable
        // NSInternalInconsistencyException).
        let key = ObjectIdentifier(urlSchemeTask)
        let mimeType = CardAssetPath.mimeType(for: fileURL)
        let rangeHeader = urlSchemeTask.request.value(forHTTPHeaderField: "Range")
        tasks[key] = Task { [weak self] in
            let assetResponse: AssetResponse = await Task.detached(priority: .userInitiated) {
                guard let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe) else {
                    return .notFound
                }
                guard let rangeHeader else {
                    return .ok(data)
                }
                switch CardAssetScheme.parseByteRange(rangeHeader, totalLength: data.count) {
                case .ignore:
                    return .ok(data)
                case .satisfiable(let byteRange):
                    return .partial(Data(data[byteRange]), range: byteRange, totalLength: data.count)
                case .unsatisfiable(let totalLength):
                    return .rangeNotSatisfiable(totalLength: totalLength)
                }
            }.value

            guard let self, self.tasks[key] != nil, !Task.isCancelled else { return }
            self.tasks[key] = nil

            switch assetResponse {
            case .ok(let data):
                self.respond(
                    to: urlSchemeTask,
                    url: url,
                    statusCode: 200,
                    mimeType: mimeType,
                    data: data,
                    extraHeaders: ["Accept-Ranges": "bytes"]
                )
            case .partial(let slice, let range, let totalLength):
                self.respond(
                    to: urlSchemeTask,
                    url: url,
                    statusCode: 206,
                    mimeType: mimeType,
                    data: slice,
                    extraHeaders: [
                        "Accept-Ranges": "bytes",
                        "Content-Range": "bytes \(range.lowerBound)-\(range.upperBound)/\(totalLength)",
                    ]
                )
            case .rangeNotSatisfiable(let totalLength):
                self.respond(
                    to: urlSchemeTask,
                    url: url,
                    statusCode: 416,
                    mimeType: "text/plain",
                    data: Data(),
                    extraHeaders: [
                        "Accept-Ranges": "bytes",
                        "Content-Range": "bytes */\(totalLength)",
                    ]
                )
            case .notFound:
                self.respond(to: urlSchemeTask, url: url, statusCode: 404, mimeType: "text/plain", data: Data())
            }
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        tasks.removeValue(forKey: ObjectIdentifier(urlSchemeTask))?.cancel()
    }

    nonisolated static func parseByteRange(_ header: String, totalLength: Int) -> ByteRangeResult {
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("bytes=") else {
            return .ignore
        }
        let spec = trimmed.dropFirst("bytes=".count).trimmingCharacters(in: .whitespacesAndNewlines)
        // Multi-range requests fall back to full representation per RFC 9110.
        guard !spec.isEmpty, !spec.contains(",") else {
            return .ignore
        }

        let parts = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else {
            return .ignore
        }
        let startPart = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
        let endPart = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)

        if startPart.isEmpty {
            guard !endPart.isEmpty, let suffixLength = Int(endPart), suffixLength >= 0 else {
                return .ignore
            }
            guard suffixLength > 0, totalLength > 0 else {
                return .unsatisfiable(totalLength: totalLength)
            }
            let start = max(0, totalLength - suffixLength)
            return .satisfiable(start...(totalLength - 1))
        }

        guard let start = Int(startPart), start >= 0 else {
            return .ignore
        }

        if endPart.isEmpty {
            guard totalLength > 0, start < totalLength else {
                return .unsatisfiable(totalLength: totalLength)
            }
            return .satisfiable(start...(totalLength - 1))
        }

        guard let rawEnd = Int(endPart), rawEnd >= start else {
            return .ignore
        }
        guard totalLength > 0, start < totalLength else {
            return .unsatisfiable(totalLength: totalLength)
        }
        let end = min(rawEnd, totalLength - 1)
        return .satisfiable(start...end)
    }
}

private extension CardAssetScheme {
    func respond(
        to task: any WKURLSchemeTask,
        url: URL,
        statusCode: Int,
        mimeType: String,
        data: Data,
        extraHeaders: [String: String] = [:]
    ) {
        var headers: [String: String] = [
            "Content-Type": mimeType,
            "Content-Length": String(data.count),
            "Cache-Control": "no-cache",
        ]
        for (key, value) in extraHeaders {
            headers[key] = value
        }
        guard let response = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        ) else {
            task.didFailWithError(URLError(.badServerResponse))
            return
        }

        task.didReceive(response)
        if !data.isEmpty {
            task.didReceive(data)
        }
        task.didFinish()
    }
}
