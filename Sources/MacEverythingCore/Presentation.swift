import Foundation

public enum ToastKind { case copiedFile, copiedFiles, copiedPath, copiedPaths, copiedName, copiedNames, trashed, trashedItems, savedQuery, removedSavedQuery }

public enum Presentation {
    public static func toastText(_ kind: ToastKind, value: String, chinese: Bool) -> String {
        switch kind {
        case .copiedFile: return (chinese ? "已拷贝文件：" : "Copied file: ") + value
        case .copiedFiles: return chinese ? "已拷贝 \(value) 个文件" : "Copied \(value) files"
        case .copiedPath: return (chinese ? "已拷贝：" : "Copied: ") + value
        case .copiedPaths: return chinese ? "已拷贝 \(value) 个路径" : "Copied \(value) paths"
        case .copiedName: return (chinese ? "已拷贝名称：" : "Copied name: ") + value
        case .copiedNames: return chinese ? "已拷贝 \(value) 个名称" : "Copied \(value) names"
        case .trashed: return (chinese ? "已移到废纸篓：" : "Moved to Trash: ") + value
        case .trashedItems: return chinese ? "已将 \(value) 项移到废纸篓" : "Moved \(value) items to Trash"
        case .savedQuery: return (chinese ? "已收藏搜索：" : "Saved search: ") + value
        case .removedSavedQuery: return (chinese ? "已取消收藏：" : "Removed saved search: ") + value
        }
    }

    public static func highlightRanges(name: String, query: Query) -> [NSRange] {
        var literals: [(text: String, caseSensitive: Bool)] = []
        for clause in query.clauses {
            for atom in clause.alternatives where !atom.negated {
                switch atom.matcher {
                case .name(let needle, let caseSensitive):
                    literals.append((String(decoding: needle, as: UTF8.self), caseSensitive))
                case .fileName(let needle), .folderName(let needle), .kindName(_, let needle), .wholeWord(let needle), .wholeName(let needle):
                    literals.append((String(decoding: needle, as: UTF8.self), false))
                case .glob(let pattern, _):
                    literals += String(decoding: pattern, as: UTF8.self)
                        .split(whereSeparator: { $0 == "*" || $0 == "?" }).map { (String($0), false) }
                default: break
                }
            }
        }
        let text = name as NSString
        var ranges: [NSRange] = []
        for (literal, caseSensitive) in literals where !literal.isEmpty {
            var start = 0
            while start < text.length {
                let range = text.range(of: literal, options: caseSensitive ? [] : .caseInsensitive,
                                       range: NSRange(location: start, length: text.length - start))
                if range.location == NSNotFound { break }
                ranges.append(range)
                // Advancing one UTF-16 unit also finds overlapping occurrences.
                start = range.location + 1
            }
        }
        ranges.sort { $0.location == $1.location ? $0.length < $1.length : $0.location < $1.location }
        var merged: [NSRange] = []
        for range in ranges {
            if let last = merged.last, range.location < NSMaxRange(last) {
                merged[merged.count - 1] = NSUnionRange(last, range)
            } else { merged.append(range) }
        }
        return merged
    }

    public static func abbreviate(path: String, home: String) -> String {
        let base = home == "/" ? home : home.trimmingTrailingSlash
        if path == base { return "~" }
        if path.hasPrefix(base == "/" ? "/" : base + "/") {
            return "~" + (base == "/" ? "/" + path.dropFirst() : String(path.dropFirst(base.count)))
        }
        return path
    }

    private static let englishMonths = ["", "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    private static func twoDigits(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }

    public static func dateText(_ date: Date, now: Date, calendar: Calendar, chinese: Bool) -> String {
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let nowComps = calendar.dateComponents([.year, .month, .day], from: now)
        let hour = comps.hour ?? 0, minute = comps.minute ?? 0
        if comps.year == nowComps.year && comps.month == nowComps.month && comps.day == nowComps.day {
            return (chinese ? "今天 " : "Today ") + twoDigits(hour) + ":" + twoDigits(minute)
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now) {
            let yComps = calendar.dateComponents([.year, .month, .day], from: yesterday)
            if comps.year == yComps.year && comps.month == yComps.month && comps.day == yComps.day {
                return (chinese ? "昨天 " : "Yesterday ") + twoDigits(hour) + ":" + twoDigits(minute)
            }
        }
        let year = comps.year ?? 1970, month = comps.month ?? 1, day = comps.day ?? 1
        if year == nowComps.year {
            if chinese { return "\(month)月\(day)日" }
            let monthName = (1...12).contains(month) ? englishMonths[month] : "\(month)"
            return "\(monthName) \(day)"
        }
        return "\(year)/\(month)/\(day)"
    }

    public static func sizeText(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }
    public static func countText(_ n: Int) -> String {
        if n > -1000 && n < 1000 { return String(n) }
        let negative = n < 0
        let digits = Array(String(negative ? -n : n).utf8)
        let count = digits.count
        var out: [UInt8] = []
        out.reserveCapacity(count + (count - 1) / 3 + (negative ? 1 : 0))
        if negative { out.append(45) }
        for i in 0..<count {
            if i > 0 && (count - i) % 3 == 0 { out.append(44) }
            out.append(digits[i])
        }
        return String(decoding: out, as: UTF8.self)
    }
    public static func elapsedText(_ ms: Double) -> String {
        String(format: ms < 10 ? "%.1f" : "%.0f", locale: Locale(identifier: "en_US_POSIX"), ms)
    }
}

private extension String {
    var trimmingTrailingSlash: String {
        var result = self
        while result.count > 1 && result.hasSuffix("/") { result.removeLast() }
        return result
    }
}
