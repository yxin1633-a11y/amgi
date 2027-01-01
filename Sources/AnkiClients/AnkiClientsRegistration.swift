//
//  AnkiClientsRegistration.swift
//  AnkiClients
//

import Dependencies

/// Retains every `DependencyKey` conformance defined in separate `*+Live.swift`
/// files so static-archive linking and dead-code stripping cannot drop them
/// during Release / Archive builds.
public enum AnkiClientsRegistration {
    @inline(never)
    public static func ensureLiveClientsLinked() {
        let keys: [any DependencyKey.Type] = [
            CardClient.self,
            DeckClient.self,
            EPUBLibraryClient.self,
            ImageOcclusionClient.self,
            MediaClient.self,
            NoteClient.self,
            NotetypesClient.self,
            ReaderBookClient.self,
            ReaderCardCountClient.self,
            ReaderProgressSyncClient.self,
            StatsClient.self,
            SyncClient.self,
            TagClient.self,
        ]
        var count = 0
        for key in keys where ObjectIdentifier(key) != ObjectIdentifier(Self.self) {
            count += 1
        }
        precondition(count == keys.count)
    }
}
