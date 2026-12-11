import Foundation

private func matches(_ s: String, _ pattern: String) -> Bool {
    s.range(of: pattern, options: .regularExpression) != nil
}

enum VinParser {
    struct Vin: Equatable {
        let text: String
        let checkDigitOk: Bool
    }
    private static let replacements = Dictionary(uniqueKeysWithValues: zip("OQIАВЕКМНОРСТХУ", "001ABEKMH0PCTXY"))
    private static let stop: Set<String> = [
        "KM", "КМ", "K0", "MI", "MILES", "0D0", "TRIP", "TR1P", "MPH", "RPM", "L",
    ]
    private static let values = Dictionary(
        uniqueKeysWithValues: zip(
            "ABCDEFGHJKLMNPRSTUVWXYZ0123456789", "123456781234579234567890123456789".compactMap(\.wholeNumberValue)
        ))
    private static let weights = [8, 7, 6, 5, 4, 3, 2, 10, 0, 9, 8, 7, 6, 5, 4, 3, 2]

    static func checkDigit(_ text: String) -> Bool {
        let chars = Array(text)
        guard chars.count == 17 else { return false }
        var sum = 0
        for (c, w) in zip(chars, weights) {
            guard let value = values[c] else { return false }
            sum += value * w
        }
        return String(chars[8]) == (sum % 11 == 10 ? "X" : String(sum % 11))
    }
    private static func plausible(_ text: String) -> Bool {
        text.count == 17 && text.suffix(3).allSatisfy(\.isNumber) && text.contains(where: \.isLetter)
            && text.filter(\.isNumber).count >= 5 && Set(text).count >= 6 && text.allSatisfy { values[$0] != nil }
    }
    static func find(_ raw: String) -> [Vin] {
        var aligned = [String]()
        var sliding = [String]()
        let upper = raw.uppercased()
        for line in upper.components(separatedBy: .newlines) + [upper] {
            let clean = line.replacingOccurrences(
                of: #"\b(VIN|ВИН|ИДЕНТИФИКАЦИОННЫЙ|НОМЕР|NO)\b[:.№]*"#, with: " ", options: .regularExpression)
            let words = clean.split { !$0.isLetter && !$0.isNumber }.map {
                String($0.map { replacements[$0] ?? $0 })
            }
            for i in words.indices {
                var joined = ""
                for word in words[i...].prefix(4) {
                    if stop.contains(word) || matches(word, #"^\d+(KM|КМ)$"#) { break }
                    joined += word
                    if joined.count >= 17 {
                        if plausible(joined) && !aligned.contains(joined) { aligned.append(joined) }
                        break
                    }
                }
                let chars = Array(words[i])
                for start in 0..<max(0, chars.count - 16) {
                    let candidate = String(chars[start..<(start + 17)])
                    if plausible(candidate) && !sliding.contains(candidate) { sliding.append(candidate) }
                }
            }
        }
        return (aligned.isEmpty ? sliding : aligned).map { Vin(text: $0, checkDigitOk: checkDigit($0)) }
    }
    static func parse(_ raw: String) -> Vin? {
        let candidates = find(raw)
        return candidates.first(where: \.checkDigitOk) ?? candidates.first
    }
}

enum OdometerParser {
    struct Reading: Equatable {
        let km: Int
        let score: Double
    }
    private static let number = try! NSRegularExpression(
        pattern: #"(?<![\d.,:])(\d{1,3}(?:[ \u00a0]\d{3})+|\d{3,7})(?![\d.,:])(\s?(?:km|км|m)\b)?"#,
        options: .caseInsensitive)
    private static let scale: Set<Int> = [100, 120, 140, 160, 180, 200, 220, 240, 260, 280, 300]
    private static func scalePair(_ digits: String) -> Bool {
        guard digits.count >= 4 else { return false }
        for cut in 2...(digits.count - 2) {
            let tail = digits.dropFirst(cut)
            guard tail.first != "0", let a = Int(digits.prefix(cut)), let b = Int(tail) else { continue }
            if a % 10 == 0 && b % 10 == 0 && (10...40).contains(b - a) && b <= 300 { return true }
        }
        return false
    }

    static func candidates(_ text: String) -> [Reading] {
        var out = [Reading]()
        for line in text.uppercased().components(separatedBy: .newlines) {
            if matches(line, #"TRIP|ТРИП|СУТОЧ|\bA\s*\d|\bB\s*\d|L/100|Л/100|KM/H|КМ/Ч|°|MIN|МИН"#) { continue }
            let near = matches(line, #"ODO|ОДО|ПРОБЕГ|TOTAL|\bKM\b|\bКМ\b"#)
            for m in number.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                let digits = (line as NSString).substring(with: m.range(at: 1)).filter(\.isNumber)
                guard let km = Int(digits), (0...1_999_999).contains(km), !scale.contains(km), !scalePair(digits)
                else { continue }
                let unit = m.range(at: 2).location != NSNotFound
                out.append(
                    Reading(km: km, score: Double(min(digits.count, 7)) / 7 * 0.6 + (unit || near ? 0.4 : 0)))
            }
        }
        return out.sorted { $0.score > $1.score }
    }

    static func parse(_ text: String) -> Reading? { candidates(text).first { $0.score >= 0.35 } }
}

enum TaxiSigns {
    static let minSidesForNo = 3
    private static let cyr = Dictionary(uniqueKeysWithValues: zip("ABEKMHOPCTYXN", "АВЕКМНОРСТУХИ"))
    private static let patterns = [
        ("такси", "ТАКС[ИN1]|TAXI|ТАХ[ИI1]"),
        ("Яндекс Go / Такси / Драйв", "(ЯНДЕКС|YANDEX|УАНДЕХ)(GO|ГО|ТАКС|ДРАЙВ|DRIVE|ВР[ИI]VЕ)"),
        ("Делимобиль", "ДЕЛ[ИN]МОБ[ИN]Л|DEL[I1]MOB[I1]L"),
        ("Ситидрайв", "С[ИN]Т[ИN]ДРАЙВ|CITYDRIVE|С[ИI]ТУДР"),
        ("BelkaCar", "BELKACAR|ВЕLКАСАR|БЕЛКАКАР"),
        ("Ситимобил", "С[ИN]Т[ИN]МОБ[ИN]Л|CITYMOBIL"),
        ("Uber", "UBER|УВЕР"), ("Gett", "GETT"), ("Такси Максим", "ТАКС[ИN]МАКС[ИN]М|TAXIMAX"),
    ]
    static func detect(_ text: String) -> String? {
        let raw = text.uppercased().replacingOccurrences(of: "Ё", with: "Е").filter { $0.isLetter || $0.isNumber }
        let normalized = String(raw.map { cyr[$0] ?? $0 })
        return patterns.first { matches(raw, $0.1) || matches(normalized, $0.1) }?.0
    }
}

enum StsParser {
    struct Result {
        let plate: Plate?
        let vin, makeModel, body, bodyText: String?
        let year: Int?
    }
    private static let swaps = Dictionary(uniqueKeysWithValues: zip("АВЕЁКМНОРСТУХ0", "ABEEKMHOPCTYXO"))
    private static let looks: [Character: String] = [
        "А": "A4", "Б": "6B", "В": "B8", "Г": "RTFI", "Д": "GADQ", "Е": "E", "Ж": "XKW", "З": "3ZS",
        "И": "NUHI", "Й": "MNUH", "К": "K", "Л": "NJAIL", "М": "M", "Н": "HN", "О": "O0Q", "П": "NHRI",
        "Р": "P", "С": "C", "Т": "T", "У": "YU", "Ф": "OPQF", "Х": "X", "Ц": "UIL", "Ч": "4YV", "Ш": "W",
        "Щ": "W", "Ь": "B6", "Ы": "BI", "Э": "3EƏ", "Я": "AR9",
    ]
    private static let bodies: [(String, String?)] = [
        ("СЕДАН", "Седан"), ("ХЭТЧБЕК", "Хэтчбек"), ("УНИВЕРСАЛ", "Универсал"), ("КОМБИ", nil),
        ("КУПЕ", "Купе"), ("КАБРИОЛЕТ", "Кабриолет"), ("ЛИФТБЕК", "Лифтбек"), ("МИНИВЭН", "Минивэн"),
        ("ПИКАП", "Пикап"), ("ФУРГОН", "Фургон"), ("ВНЕДОРОЖНИК", "Внедорожник / кроссовер"), ("ЛИМУЗИН", "Седан"),
    ]
    private static func latin(_ text: String) -> String {
        String(text.uppercased().map { swaps[$0] ?? $0 }.filter { $0.isLetter || $0.isNumber })
    }

    // Edit distance accepting Latin lookalikes of Cyrillic letters returned by OCR.
    private static func distance(_ token: String, _ word: String) -> Int {
        guard abs(token.count - word.count) <= 2 else { return 3 }
        var prev = Array(0...word.count)
        for (i, c) in token.enumerated() {
            var next = [i + 1]
            for (j, w) in word.enumerated() {
                let cost = c == w || looks[w]?.contains(c) == true ? 0 : 1
                next.append(min(prev[j + 1] + 1, next[j] + 1, prev[j] + cost))
            }
            prev = next
        }
        return prev[word.count]
    }
    private static func bodyType(_ tokens: [[String]]) -> (String?, String?) {
        let anchors = tokens.filter { row in
            row.contains { distance($0, "ЛЕГКОВОЙ") <= 2 || distance($0, "ГРУЗОВОЙ") <= 2 }
        }
        for (rows, strict) in [(anchors, false), (tokens, true)] {
            var best: (String, String?, Int)?
            for token in rows.joined() {
                for (word, name) in bodies {
                    let tolerance = (word.count >= 7 ? 2 : word.count >= 5 ? 1 : 0) - (strict ? 1 : 0)
                    let d = distance(token, word)
                    guard d <= tolerance else { continue }
                    if word == "ХЭТЧБЕК" { return (name, word.lowercased()) }
                    if let b = best, (b.2, -b.0.count) <= (d, -word.count) { continue }
                    best = (word, name, d)
                }
            }
            if let b = best { return (b.1, b.0.lowercased()) }
        }
        return (nil, nil)
    }

    static func parse(_ sides: [String], _ labels: [String]) -> Result {
        let rows = sides.flatMap { $0.components(separatedBy: .newlines) }.filter {
            !$0.allSatisfy(\.isWhitespace)
        }
        let cells = rows.flatMap { $0.components(separatedBy: " | ") }
        let plate = cells.lazy.filter { (8...12).contains($0.filter { $0.isLetter || $0.isNumber }.count) }
            .compactMap { PlateParser.parse($0) }.first
        let normalized = rows.map(latin)
        let model = labels.map { ($0, latin($0)) }.filter { $0.1.count >= 5 }
            .sorted { $0.1.count > $1.1.count }.first { label in normalized.contains { $0.contains(label.1) } }?.0
        let tokens = rows.map { row in
            row.uppercased().replacingOccurrences(of: "Ё", with: "Е").split { !$0.isLetter && !$0.isNumber }.filter
            { $0.count >= 4 }.map(String.init)
        }
        let (body, word) = bodyType(tokens)
        var year: Int?
        if let i = tokens.firstIndex(where: { $0.contains { distance($0, "ВЫПУСКА") <= 2 } }) {
            for row in rows[i...].prefix(2) {
                if let r = row.range(of: #"(?<!\d)(19[5-9]\d|20[0-4]\d)(?!\d)"#, options: .regularExpression) {
                    year = Int(row[r])
                    break
                }
            }
        }
        return Result(
            plate: plate, vin: VinParser.parse(rows.joined(separator: "\n"))?.text, makeModel: model, body: body,
            bodyText: word, year: year)
    }
}
