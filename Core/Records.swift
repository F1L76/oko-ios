import CoreGraphics
import Foundation
import ImageIO

func millis() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
func stamp(_ t: Int64) -> String {
    let fmt = DateFormatter()
    fmt.dateFormat = "dd.MM.yyyy HH:mm"
    return fmt.string(from: Date(timeIntervalSince1970: Double(t) / 1000))
}
enum Step: String, CaseIterable, Identifiable {
    case VIN, DASHBOARD, ENGINE_VIDEO, SALON, ENGINE_BAY, STS, STS_BACK
    var id: String { rawValue }
    var index: Int { Self.allCases.firstIndex(of: self)! }
    var title: String {
        [
            "VIN-номер", "Приборная панель", "Видео двигателя", "Салон", "Подкапотное пространство",
            "СТС, лицевая сторона", "СТС, оборотная сторона",
        ][index]
    }
    var hint: String {
        [
            "Снимите VIN под стеклом, на стойке двери или под капотом.",
            "Заведите двигатель. Включите в кадр одометр и тахометр.",
            "Держите тахометр в кадре 8 секунд. Запись остановится автоматически.",
            "Снимите руль и селектор КПП со стороны водительской двери.",
            "Откройте капот и снимите двигатель целиком.", "Снимите сторону с номером, VIN и маркой без бликов.",
            "Переверните документ и снимите целиком.",
        ][index]
    }
    var document: Bool { self == .STS || self == .STS_BACK }
    var auto: Bool { self == .VIN || self == .DASHBOARD || self == .STS }
    func read(_ text: String) -> String? {
        if self == .DASHBOARD { return OdometerParser.parse(text).map { String($0.km) } }
        return auto ? VinParser.parse(text)?.text : nil
    }
}

struct Plan: Codable, Identifiable {
    var id = UUID().uuidString
    var date: Int64?
    var address = "", client = "", plate = "", vin = "", makeModel = "", note = ""
    var inspectionId: String?
    var title: String {
        let t = [plate, makeModel, client].filter { !$0.isEmpty }.joined(separator: " · ")
        return t.isEmpty ? "Осмотр без данных" : t
    }
}
struct GeoPoint: Codable {
    var lat, lon, accuracyM: Double
    var time: Int64
    var display: String {
        String(format: "%.6f, %.6f (±%.0f м)", locale: Locale(identifier: "en_US_POSIX"), lat, lon, accuracyM)
    }
}
struct PhotoAnnotation: Codable, Identifiable {
    var id = UUID()
    let type: String
    let comment: String
    let box: CGRect
}
struct Side: Codable, Identifiable {
    var sector: Sector, photo: String, carBox: [Double], damages: [Damage] = []
    var annotations: [PhotoAnnotation]?
    var id: Sector { sector }
    var title: String
    init(_ sector: Sector, _ photo: String, _ r: CGRect) {
        self.sector = sector
        self.photo = photo
        title = sector.title
        carBox = [r.minX, r.minY, r.maxX, r.maxY].map(Double.init)
    }
    var rect: CGRect {
        CGRect(x: carBox[0], y: carBox[1], width: carBox[2] - carBox[0], height: carBox[3] - carBox[1])
    }
}
enum Disk {
    static var root: URL {
        if let temp = ProcessInfo.processInfo.environment["OKO_TEST_ROOT"] { return URL(fileURLWithPath: temp) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("inspections")
    }
    static var plans: URL { root.appendingPathComponent("plans.json") }
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try e.encode(value)
    }
    static func save<T: Encodable>(_ value: T, _ url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encode(value).write(to: url, options: .atomic)
    }
    static func read<T: Decodable>(_ url: URL) throws -> T {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(T.self, from: Data(contentsOf: url))
    }
}
struct Record: Codable, Identifiable {
    var id = UUID().uuidString
    var startedAt = millis(), finishedAt: Int64 = 0
    var role: String, device: String
    var plan: Plan?
    var startLocation: GeoPoint?, finishLocation: GeoPoint?
    var vehicleType: String?, plate: Plate?
    var makeModel: [Label] = [], makeModelAvailable = true, damageAvailable = false, makeModelQueued = false
    var sectors: [Side] = [], steps: [String: Evidence] = [:], fields = FieldSet()
    var stage = "walk"
    var dir: URL { Disk.root.appendingPathComponent(id) }
    var missing: [Sector] { Sector.allCases.filter { s in !sectors.contains { $0.sector == s } } }
    var damageTypes: [String] { sectors.flatMap { $0.damages.map(\.type) } }
    var title: String {
        [fields[.PLATE]?.value ?? plate?.text, fields[.MAKE_MODEL]?.value ?? makeModel.first?.label].compactMap {
            $0
        }.joined(separator: " · ")
    }
    var video: URL? { steps["ENGINE_VIDEO"].map { dir.appendingPathComponent($0.file) } }
    func save() throws {
        struct Meta: Codable {
            var role: String, startedAt: Int64, device: String, planId: String?, startLocation: GeoPoint?,
                finishLocation: GeoPoint?
        }
        try Disk.save(
            Meta(
                role: role, startedAt: startedAt, device: device, planId: plan?.id, startLocation: startLocation,
                finishLocation: finishLocation), dir.appendingPathComponent("meta.json"))
        try Disk.save(steps, dir.appendingPathComponent("steps.json"))
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        let data = try enc.encode(fields)
        try data.write(to: dir.appendingPathComponent("fields.json"), options: .atomic)
        var json = try JSONSerialization.jsonObject(with: Disk.encode(self)) as! [String: Any]
        json.removeValue(forKey: "plan")
        json["steps"] = steps.mapValues(\.file)
        json["missing"] = missing.map(\.rawValue)
        json["fields"] = try JSONSerialization.jsonObject(with: data)
        if stage != "walk" {
            try JSONSerialization.data(withJSONObject: json, options: .sortedKeys).write(
                to: dir.appendingPathComponent("report.json"), options: .atomic)
        }
        // Keep dynamic field IDs and _reasons intact across a restart.
        try enc.encode(self).write(to: dir.appendingPathComponent("state.json"), options: .atomic)
    }
    static func load(_ folder: URL) throws -> Record {
        try JSONDecoder().decode(Record.self, from: Data(contentsOf: folder.appendingPathComponent("state.json")))
    }
    func image(_ file: String) throws -> CGImage {
        guard let source = CGDataProvider(url: dir.appendingPathComponent(file) as CFURL),
            let image = CGImage(
                jpegDataProviderSource: source, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw CocoaError(.fileReadCorruptFile) }
        return image
    }
    mutating func analyze(_ ml: Inference, live: Plate? = nil) throws {
        fields = FieldSet()
        var reads = [PlateRead]()
        var labels = [Label?]()
        var signs = [(String, String)]()
        var looks = [(String, Double)]()
        damageAvailable = ml.damageAvailable
        for i in sectors.indices {
            try autoreleasepool {
                let file = sectors[i].photo
                let img = try image(file)
                let best = try ml.vehicles(img).max {
                    $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height
                }
                let r = best?.rect ?? sectors[i].rect
                var side = Side(sectors[i].sector, file, r)
                side.annotations = sectors[i].annotations
                reads += try ml.plates(img, car: r, file: file)
                let area = r.insetBy(dx: -0.03, dy: -0.03).intersection(Yolo.unit)
                let crop = img.crop(area)
                labels.append(try ml.top("make_model", crop))
                if damageAvailable {
                    let names = try ml.names("damage")
                    side.damages = try ml.boxes("damage", crop).map {
                        Damage(
                            type: names.indices.contains($0.cls) ? names[$0.cls] : "#\($0.cls)", conf: $0.conf,
                            box: $0.rect.within(area))
                    }
                }
                sectors[i] = side
                if let sign = TaxiSigns.detect(img.ocr()) { signs.append((file, sign)) }
                let taxi = try ml.top("taxi", crop)
                if taxi.label == "Такси / каршеринг" { looks.append((file, taxi.conf)) }
            }
        }
        let vote = PlateVote.pick(live: live, reads: reads)
        plate = vote?.plate ?? live
        if let v = vote {
            fields.offer(
                .PLATE, FieldValue(v.plate.text, .OCR, v.conf, v.evidence ?? sectors.first?.photo, v.note))
            fields.setReason(.PLATE, v.why)
        } else {
            fields.setReason(.PLATE, "Номер не прочитан. Проверьте снимок спереди или сзади.")
        }
        makeModel = []
        if let v = MakeModelVote.pick(labels) {
            makeModel = [Label(label: v.label, conf: v.conf)]
            fields.offer(
                .MAKE_MODEL,
                FieldValue(
                    v.label, .MODEL, v.conf, sectors[v.photos[0]].photo,
                    "Совпало на \(v.photos.count) из \(v.total) фото"))
            if v.conf < 0.6 { fields.setReason(.MAKE_MODEL, "Уверенность ниже 60%. Проверьте марку и модель.") }
        } else {
            fields.setReason(.MAKE_MODEL, "Нет уверенного ракурса автомобиля.")
        }
        let look = looks.max { $0.1 < $1.1 }
        if plate?.kind == "taxi" {
            fields.offer(.TAXI, FieldValue("Да", .RULE, 1, nil, "Номер серии такси"))
        } else if let s = signs.first {
            fields.offer(.TAXI, FieldValue("Да", .OCR, 0.95, s.0, s.1))
        } else if let l = look, l.1 >= 0.9 {
            fields.offer(.TAXI, FieldValue("Да", .MODEL, l.1, l.0))
        } else if (look?.1 ?? 0) >= 0.5 {
            fields.setReason(.TAXI, "Проверьте сходство с такси по фото.")
        } else if sectors.count >= 3 {
            fields.offer(.TAXI, FieldValue("Нет", .OCR, 0.9, nil, "Внешних признаков не обнаружено"))
        } else {
            fields.setReason(.TAXI, "Снято менее трёх сторон.")
        }
        makeModelQueued = plate != nil && (makeModel.first?.conf ?? 0) < 0.6
        finishedAt = millis()
    }
    mutating func fill(_ ml: Inference) throws {
        var salon = [String: Label]()
        if let item = steps["SALON"] {
            let img = try image(item.file)
            for name in ["phototype", "steering", "gearbox"] { salon[name] = try ml.top(name, img) }
        }
        for key in ["STS", "STS_BACK"] {
            if let item = steps[key], item.raw == nil {
                let raw = try image(item.file).ocr(rows: true)
                steps[key]?.raw = raw
            }
        }
        let loc = (finishLocation ?? startLocation)?.display
        let sound = video.flatMap { EngineSound.analyze(video: $0) }
        let damage = damageTypes
        Autofill.run(
            &fields, steps: steps, salon: salon, sound: sound, damages: damage, location: loc,
            planPlate: plan?.plate, planVin: plan?.vin)
        stage = "review"
    }
}
