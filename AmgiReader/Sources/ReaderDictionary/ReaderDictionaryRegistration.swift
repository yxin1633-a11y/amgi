//
//  ReaderDictionaryRegistration.swift
//  ReaderDictionary
//

import Dependencies

/// Retains `DictionaryLookupClient`'s `DependencyKey` conformance defined in
/// `DictionaryLookupClient+Live.swift` so static-archive linking and
/// dead-code stripping cannot drop it during Release / Archive builds.
public enum ReaderDictionaryRegistration {
    @inline(never)
    public static func ensureLiveClientsLinked() {
        let keys: [any DependencyKey.Type] = [
            DictionaryLookupClient.self,
        ]
        var count = 0
        for key in keys where ObjectIdentifier(key) != ObjectIdentifier(Self.self) {
            count += 1
        }
        precondition(count == keys.count)
    }
}
