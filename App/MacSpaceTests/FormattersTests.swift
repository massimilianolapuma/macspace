import Foundation
import Testing
@testable import MacSpace

/// Numbers, sizes and dates follow the locale the app runs in (#100), not a fixed Italian one.
struct FormattersTests {
    private let italian = Locale(identifier: "it_IT")
    private let english = Locale(identifier: "en_US")

    @Test func followsTheCurrentLocale() {
        #expect(Formatters.locale == Locale.autoupdatingCurrent)
    }

    @Test func countsGroupDigitsAsTheLocaleDoes() {
        #expect(Formatters.count(1_234_567, locale: italian) == "1.234.567")
        #expect(Formatters.count(1_234_567, locale: english) == "1,234,567")
    }

    @Test func sizesUseTheLocaleDecimalSeparator() {
        #expect(Formatters.bytes(2_700_000_000, locale: italian) == "2,70 GB")
        #expect(Formatters.bytes(2_700_000_000, locale: english) == "2.70 GB")
    }

    @Test func datesUseTheLocaleMonthNames() {
        // Midday UTC on 12 March 2025: the same day in every time zone the tests run in.
        let timestamp: UInt32 = 1_741_780_800
        #expect(Formatters.lastUsedDate(timestamp, locale: italian) == "12 mar 2025")
        #expect(Formatters.lastUsedDate(timestamp, locale: english) == "Mar 12, 2025")
    }
}
