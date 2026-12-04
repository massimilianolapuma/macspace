import Foundation
import Testing
@testable import MacSpaceCore

private let italian = Locale(identifier: "it_IT")
private let english = Locale(identifier: "en_US")

@Test func byteFormatMatchesPlanOne() {
    #expect(ByteFormat.string(0, locale: italian) == "0 byte")
    #expect(ByteFormat.string(142_870_000_000, locale: italian).hasPrefix("142,87"))
    #expect(ByteFormat.string(850_500_000, locale: italian).hasPrefix("850,5"))
}

@Test func byteFormatPadsDecimalsPerUnit() {
    // `.file` style drops trailing zeros; sizes keep a fixed number of decimals per unit.
    #expect(ByteFormat.string(2_700_000_000, locale: italian) == "2,70 GB")
    #expect(ByteFormat.string(3_000_000_000, locale: italian) == "3,00 GB")
    #expect(ByteFormat.string(12_000_000, locale: italian) == "12,0 MB")
    #expect(ByteFormat.string(512, locale: italian) == "512 byte")
}

/// The padding goes by the locale's own decimal separator and unit names (#100).
@Test func byteFormatPadsDecimalsInEnglish() {
    #expect(ByteFormat.string(0, locale: english) == "0 bytes")
    #expect(ByteFormat.string(3_000_000_000, locale: english) == "3.00 GB")
    #expect(ByteFormat.string(12_000_000, locale: english) == "12.0 MB")
    #expect(ByteFormat.string(142_870_000_000, locale: english) == "142.87 GB")
}
