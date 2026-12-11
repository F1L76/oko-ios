import Foundation

struct Plate: Codable, Equatable {
    let text: String
    let kind: String
    let series: String
    let number: String
    let region: String

    var display: String {
        if kind == "standard" { return "\(series.prefix(1)) \(number) \(series.dropFirst()) | \(region)" }
        return "\(text.dropLast(region.count)) | \(region)"
    }
}

enum PlateParser {
    private static let letters = "АВЕКМНОРСТУХ"
    private static let twins = Dictionary(uniqueKeysWithValues: zip("ABEKMHOPCTYX", letters))
    private static let toDigit: [Character: Character] = [
        "О": "0", "D": "0", "Q": "0", "I": "1", "L": "1", "З": "3",
        "Б": "6", "В": "8", "S": "5", "Z": "2", "G": "6",
    ]
    private static let toLetter: [Character: Character] = ["0": "О", "8": "В", "4": "А", "7": "Т", "3": "З"]
    private static let formats = [
        ("standard", "LDDDLL"), ("taxi", "LLDDD"), ("trailer", "LLDDDD"),
        ("moto", "DDDDLL"), ("police", "LDDDD"),
    ]

    private static func normalize(_ raw: String) -> [Character] {
        raw.uppercased().compactMap { c in
            guard c.isLetter || c.isNumber else { return nil }
            return c == "Ё" ? "Е" : (twins[c] ?? c)
        }
    }

    private static func coerce(_ chars: ArraySlice<Character>, _ pattern: String) -> [Character]? {
        var result = [Character]()
        for (raw, p) in zip(chars, pattern) {
            if p == "L" {
                let c = toLetter[raw] ?? raw
                guard letters.contains(c) else { return nil }
                result.append(c)
            } else {
                let c = toDigit[raw] ?? raw
                guard c.isNumber else { return nil }
                result.append(c)
            }
        }
        return result
    }

    private static func validRegion(_ r: String) -> Bool {
        switch r.count {
        case 2: return r != "00"
        case 3: return "1279".contains(r.first!)
        default: return false
        }
    }

    static func body(_ text: String) -> String? {
        let s = normalize(text)
        for (_, pattern) in formats where s.count >= pattern.count {
            for start in 0...(s.count - pattern.count) {
                guard let chunk = coerce(s[start...], pattern),
                    chunk.contains(where: { $0.isNumber && $0 != "0" })
                else { continue }
                return String(chunk)
            }
        }
        return nil
    }

    static func region(_ text: String) -> String? {
        let s = normalize(text).map { toDigit[$0] ?? $0 }
        var group = ""
        for c in s + [" "] {
            if c.isNumber { group.append(c) }
            if !c.isNumber || group.count == 3 {
                if validRegion(group) { return group }
                group = ""
            }
        }
        return nil
    }

    static func parse(_ text: String) -> Plate? {
        let s = normalize(text)
        for (kind, pattern) in formats where s.count >= pattern.count + 2 {
            let count = pattern.count
            for start in 0...(s.count - count - 2) {
                guard let chunk = coerce(s[start...], pattern + "DD") else { continue }
                let body = chunk.prefix(count)
                let digits = String(body.filter(\.isNumber))
                guard digits.contains(where: { $0 != "0" }) else { continue }
                var region = String(chunk.suffix(2))
                // Never infer a third region digit from a letter, e.g. in the RUS suffix.
                let next = start + count + 2
                if next < s.count, s[next].isNumber, validRegion(region + String(s[next])) {
                    region.append(s[next])
                }
                guard validRegion(region) else { continue }
                return Plate(
                    text: String(body) + region, kind: kind, series: String(body.filter(\.isLetter)),
                    number: digits, region: region)
            }
        }
        return nil
    }
}

/// Keep the most recent stable reading for display and a shorter-lived vote for TargetLock.
final class PlateReader {
    private let window: Int
    private let minVotes: Int
    private var readings: [(plate: Plate, time: Int64)] = []
    private(set) var current: Plate?

    init(window: Int = 8, minVotes: Int = 2) {
        self.window = max(1, window)
        self.minVotes = max(1, minVotes)
    }

    static func parse(_ lines: [String], byX: [String] = []) -> Plate? {
        let candidates = lines + [lines.joined(separator: " "), byX.joined(separator: " ")]
        return candidates.lazy.compactMap { PlateParser.parse($0) }.first
    }

    func vote(_ p: Plate, now: Int64) {
        readings.append((p, now))
        if readings.count > window { readings.removeFirst() }
        if let best = winner(readings.map(\.plate)) { current = best }
    }

    func recent(now: Int64, windowMs: Int64 = 2500) -> Plate? {
        winner(readings.filter { now - $0.time <= windowMs }.map(\.plate))
    }

    func reset() {
        readings.removeAll()
        current = nil
    }

    private func winner(_ plates: [Plate]) -> Plate? {
        var counts = [String: Int]()
        for plate in plates { counts[plate.text, default: 0] += 1 }
        guard let best = counts.values.max(), best >= minVotes else { return nil }
        return plates.first { counts[$0.text] == best }
    }
}

struct PlateRead: Equatable {
    let file: String
    let conf: Double
    var body: String? = nil
    var region: String? = nil
    var regionOnly = false

    static func of(_ plate: Plate, _ file: String, _ conf: Double) -> PlateRead {
        PlateRead(
            file: file, conf: conf, body: String(plate.text.dropLast(plate.region.count)), region: plate.region)
    }
}

enum PlateVote {
    struct Result {
        let plate: Plate
        let conf: Double
        let evidence: String?
        let note: String
        let why: String?
    }

    static func pick(live: Plate?, reads: [PlateRead]) -> Result? {
        var bodies = [String: [PlateRead]]()
        var regions = [String: Int]()
        var bodyOrder = [String]()
        var regionOrder = [String]()
        for r in reads {
            if let body = r.body {
                if bodies[body] == nil { bodyOrder.append(body) }
                bodies[body, default: []].append(r)
            }
            if let code = r.region {
                if regions[code] == nil { regionOrder.append(code) }
                regions[code, default: 0] += r.regionOnly ? 2 : 1
            }
        }
        // Preserve the first reading as a reproducible tie-breaker.
        bodyOrder.sort {
            let a = bodies[$0]!
            let b = bodies[$1]!
            if a.count != b.count { return a.count > b.count }
            return (a.map(\.conf).max() ?? 0) > (b.map(\.conf).max() ?? 0)
        }
        regionOrder.sort { regions[$0]! > regions[$1]! }
        guard let body = bodyOrder.first, let code = regionOrder.first,
            let rs = bodies[body], let weight = regions[code],
            let plate = PlateParser.parse(body + code)
        else {
            return live.map {
                Result(
                    plate: $0, conf: 0.95, evidence: nil,
                    note: "прочитан при обходе не менее 2 раз", why: nil)
            }
        }
        let photos = Set(rs.map(\.file)).count
        let evidence = rs.max { $0.conf < $1.conf }?.file
        let location = "на \(photos) фото" + (rs.count > photos ? " (\(rs.count) чтений)" : "")
        func result(_ conf: Double, _ why: String? = nil) -> Result {
            Result(plate: plate, conf: conf, evidence: evidence, note: "прочитан \(location)", why: why)
        }
        if let live {
            if live.text == plate.text {
                return Result(
                    plate: plate, conf: 0.95, evidence: evidence,
                    note: "прочитан при обходе и \(location)", why: nil)
            }
            return result(0.6, "при обходе прочитан \(live.text), а на фото \(plate.text): сверьте с фото")
        }
        if let other = bodyOrder.dropFirst().first, bodies[other]!.count * 2 >= rs.count {
            return result(0.6, "на фото читается по-разному: \(body) или \(other), сверьте с фото")
        }
        if let other = regionOrder.dropFirst().first, regions[other]! * 2 >= weight {
            return result(0.6, "регион читается по-разному: \(code) или \(other), сверьте с фото")
        }
        if rs.count >= 2 && weight >= 2 { return result(0.9) }
        return result(0.7, "номер прочитан один раз, сверьте с фото")
    }
}
