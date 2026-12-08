import XCTest
import CoreFoundation
@testable import MacEverythingCore

final class PinyinTableTests: XCTestCase {
    func testEveryReadingAndInitialMatchesSystemReference() throws {
        let chars = (0x4e00...0x9fff).map { String(UnicodeScalar($0)!) }
        let reference = NSMutableString(string: chars.joined(separator: "\n"))
        XCTAssertTrue(CFStringTransform(reference, nil, kCFStringTransformMandarinLatin, false))
        XCTAssertTrue(CFStringTransform(reference, nil, kCFStringTransformStripDiacritics, false))
        let readings = (reference as String).components(separatedBy: "\n")
        XCTAssertEqual(readings.count, chars.count)
        var full: [UInt8] = [], initials: [UInt8] = []
        for (char, reading) in zip(chars, readings) {
            let expected = reading.lowercased().utf8.filter { (97...122).contains($0) }
            let hasHan = Array(char.utf8).withUnsafeBufferPointer {
                Pinyin.shared.keys(for: $0, full: &full, initials: &initials)
            }
            XCTAssertTrue(hasHan)
            XCTAssertEqual(full, expected, char)
            XCTAssertEqual(initials, Array(expected.prefix(1)), char)
        }
    }
}
