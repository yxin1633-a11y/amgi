//
//  CardAssetRangeTests.swift
//  AmgiAppTests
//

import Testing
@testable import ReviewFeature

@Suite("CardAssetScheme HTTP Range parsing")
struct CardAssetRangeTests {
    @Test func parsesExplicitByteRangesAndClampsEnd() {
        #expect(CardAssetScheme.parseByteRange("bytes=0-1", totalLength: 100) == .satisfiable(0...1))
        #expect(CardAssetScheme.parseByteRange("bytes=10-20", totalLength: 100) == .satisfiable(10...20))
        #expect(CardAssetScheme.parseByteRange("bytes=90-500", totalLength: 100) == .satisfiable(90...99))
        #expect(CardAssetScheme.parseByteRange("BYTES=0-0", totalLength: 1) == .satisfiable(0...0))
    }

    @Test func parsesOpenEndedAndSuffixRanges() {
        #expect(CardAssetScheme.parseByteRange("bytes=50-", totalLength: 100) == .satisfiable(50...99))
        #expect(CardAssetScheme.parseByteRange("bytes=-20", totalLength: 100) == .satisfiable(80...99))
        #expect(CardAssetScheme.parseByteRange("bytes=-500", totalLength: 100) == .satisfiable(0...99))
    }

    @Test func detectsUnsatisfiableRanges() {
        #expect(CardAssetScheme.parseByteRange("bytes=100-120", totalLength: 100) == .unsatisfiable(totalLength: 100))
        #expect(CardAssetScheme.parseByteRange("bytes=100-", totalLength: 100) == .unsatisfiable(totalLength: 100))
        #expect(CardAssetScheme.parseByteRange("bytes=-0", totalLength: 100) == .unsatisfiable(totalLength: 100))
        #expect(CardAssetScheme.parseByteRange("bytes=0-0", totalLength: 0) == .unsatisfiable(totalLength: 0))
    }

    @Test func ignoresUnsupportedOrMalformedRanges() {
        #expect(CardAssetScheme.parseByteRange("items=0-1", totalLength: 100) == .ignore)
        #expect(CardAssetScheme.parseByteRange("bytes=0-1, 2-3", totalLength: 100) == .ignore)
        #expect(CardAssetScheme.parseByteRange("bytes=20-10", totalLength: 100) == .ignore)
        #expect(CardAssetScheme.parseByteRange("bytes=-", totalLength: 100) == .ignore)
    }
}
