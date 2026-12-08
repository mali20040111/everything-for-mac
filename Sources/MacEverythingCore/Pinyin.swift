import Foundation

public final class Pinyin {
    public static let shared = Pinyin()
    private let offsets: [UInt32]
    private let bytes: [UInt8]
    private init() {
        var offsets: [UInt32] = [0], bytes: [UInt8] = []
        offsets.reserveCapacity(0x9fff - 0x4e00 + 2)
        bytes.reserveCapacity(mandarinSyllables.utf8.count)
        for byte in mandarinSyllables.utf8 {
            switch byte {
            case 10, 32: offsets.append(UInt32(bytes.count))
            case 45: break // No system reading.
            default: bytes.append(byte)
            }
        }
        offsets.append(UInt32(bytes.count))
        self.offsets = offsets
        self.bytes = bytes
    }
    public func keys(for name: UnsafeBufferPointer<UInt8>, full: inout [UInt8], initials: inout [UInt8]) -> Bool {
        full.removeAll(keepingCapacity: true); initials.removeAll(keepingCapacity: true)
        var hasHan = false, i = 0
        while i < name.count {
            let b = name[i]
            if b < 128 {
                let x = b >= 65 && b <= 90 ? b + 32 : b
                full.append(x); initials.append(x); i += 1; continue
            }
            let width = b < 0xe0 ? 2 : b < 0xf0 ? 3 : 4
            guard i + width <= name.count else { break }
            let scalar: UInt32
            if width == 2 { scalar = (UInt32(b & 31) << 6) | UInt32(name[i+1] & 63) }
            else if width == 3 { scalar = (UInt32(b & 15) << 12) | (UInt32(name[i+1] & 63) << 6) | UInt32(name[i+2] & 63) }
            else { scalar = (UInt32(b & 7) << 18) | (UInt32(name[i+1] & 63) << 12) | (UInt32(name[i+2] & 63) << 6) | UInt32(name[i+3] & 63) }
            if scalar >= 0x4e00 && scalar <= 0x9fff {
                hasHan = true; let k = Int(scalar - 0x4e00), a = Int(offsets[k]), z = Int(offsets[k+1])
                if a < z { full.append(contentsOf: bytes[a..<z]); initials.append(bytes[a]) }
            } else if let unicodeScalar = UnicodeScalar(scalar), unicodeScalar.properties.isUppercase {
                for byte in unicodeScalar.properties.lowercaseMapping.utf8 {
                    full.append(byte); initials.append(byte)
                }
            } else {
                for j in i..<(i+width) { full.append(name[j]); initials.append(name[j]) }
            }
            i += width
        }
        return hasHan
    }
}
