import Foundation

struct Catalog {
    typealias Entries = [String: [String: [String: Int]]]
    let data: Entries
    struct Guess {
        let value: String
        let share: Double
        let count: Int
        let distribution: String
    }

    static func resource(_ name: String, _ ext: String, bundle: Bundle = .main) -> URL? {
        bundle.url(forResource: name, withExtension: ext, subdirectory: "Models")
            ?? bundle.url(forResource: name, withExtension: ext)
    }
    static let bundled: Catalog = {
        guard let path = resource("catalog", "json"), let data = try? Data(contentsOf: path),
            let entries = try? JSONDecoder().decode(Entries.self, from: data)
        else { return Catalog(data: [:]) }
        return Catalog(data: entries)
    }()
    static let labels: [String] = {
        guard let url = resource("make_model_labels", "txt"),
            let text = try? String(contentsOf: url, encoding: .utf8)
        else { return [] }
        return text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
    }()

    func guess(_ model: String, _ id: FieldId) -> Guess? {
        let key: String
        switch id {
        case .STEERING: key = "steering_wheel"
        case .ENGINE_TYPE, .BODY_TYPE, .DRIVE, .TRANSMISSION: key = id.rawValue.lowercased()
        default: return nil
        }
        guard let raw = data[model]?[key] else { return nil }
        let total = raw.values.reduce(0, +)
        var counts = [String: Int]()
        for (rawName, count) in raw {
            if let name = FieldRules.map(id, rawName) { counts[name, default: 0] += count }
        }
        let ranked = counts.sorted { (-$0.value, $0.key) < (-$1.value, $1.key) }
        guard total > 0, let best = ranked.first else { return nil }
        let dist = ranked.map { "\($0.key) \($0.value * 100 / total)%" }.joined(separator: ", ")
        return Guess(value: best.key, share: Double(best.value) / Double(total), count: total, distribution: dist)
    }
}

enum FieldRules {
    static func map(_ id: FieldId, _ value: String) -> String? {
        switch id {
        case .TRANSMISSION:
            return ["AUTOMATIC": "АКПП", "ROBOT": "АКПП", "VARIATOR": "АКПП", "MECHANICAL": "МКПП"][value]
        case .DRIVE:
            return ["ALL_WHEEL_DRIVE": "Полный", "FORWARD_CONTROL": "Передний", "REAR_DRIVE": "Задний"][value]
        case .ENGINE_TYPE:
            return [
                "GASOLINE": "Бензин", "DIESEL": "Дизель", "HYBRID": "Гибрид", "ELECTRO": "Электро", "LPG": "Газ",
            ][value]
        case .STEERING: return ["LEFT": "Левый", "RIGHT": "Правый"][value]
        case .BODY_TYPE:
            let names = [
                "SEDAN": "Седан", "HATCHBACK": "Хэтчбек", "WAGON": "Универсал",
                "ALLROAD": "Внедорожник / кроссовер",
                "COUPE": "Купе", "CABRIO": "Кабриолет", "ROADSTER": "Кабриолет", "MINIVAN": "Минивэн",
                "COMPACTVAN": "Минивэн", "PICKUP": "Пикап", "LIFTBACK": "Лифтбек", "VAN": "Фургон",
            ]
            return names.first { value.hasPrefix($0.key) }?.value
        default: return nil
        }
    }
    static func vinMatch(_ car: String?, _ document: String?) -> String {
        guard let car, let document else { return "Сверка не проводилась" }
        return car == document ? "Да" : "Нет"
    }
    static func techState(_ operable: String?, _ damages: [String]) -> String? {
        let blocking: Set<String> = [
            "glass shatter", "lamp broken", "tire flat", "разбитое стекло", "разбитая фара", "спущенное колесо",
        ]
        if operable == "Проверена и не подтверждена" || !blocking.isDisjoint(with: damages) {
            return "Непригодное"
        }
        return operable == "Проверена и подтверждена" ? "Пригодное" : nil
    }
    struct Decision {
        let value: String?
        let source: Source
        let conf: Double
        let note: String?
        let why: String?
    }

    static func decide(_ id: FieldId, photo: Label?, catalog: Label?, model: String?, vin: String?) -> Decision {
        let threshold = id.minConfidence
        let name = model ?? "модели"
        if id == .STEERING, let vin, vin.count == 17, !vin.hasPrefix("J") {
            if let photo, photo.conf >= threshold, photo.label != "Левый" {
                return Decision(
                    value: photo.label, source: .MODEL, conf: photo.conf, note: "По фото салона",
                    why: "По фото руль \(photo.label.lowercased()), по VIN левый. Сверьте с фото.")
            }
            let confirm = photo?.label == "Левый" && (photo?.conf ?? 0) >= 0.5
            return Decision(
                value: "Левый", source: .RULE, conf: 0.95,
                note: "По VIN из 17 знаков" + (confirm ? " и фото салона" : ""), why: nil)
        }
        if let photo, photo.conf >= threshold {
            var note = "По фото салона"
            if let catalog, catalog.label != photo.label {
                note += ". У \(name) чаще \(catalog.label), приоритет у фото."
            }
            return Decision(value: photo.label, source: .MODEL, conf: photo.conf, note: note, why: nil)
        }
        if let catalog, catalog.conf >= threshold {
            var why: String?
            if let photo, photo.conf >= 0.5, photo.label != catalog.label {
                why =
                    "По справочнику \(catalog.label), а по фото похоже на \(photo.label) (\(Int(photo.conf * 100))%). Подтвердите по фото."
            }
            return Decision(
                value: catalog.label, source: .CATALOG, conf: catalog.conf, note: "По справочнику \(name)",
                why: why)
        }
        let why =
            photo.map {
                "Неуверенное распознавание (\($0.label), \(Int($0.conf * 100))%). Нужен снимок руля и рычага КПП."
            }
            ?? "Нет фото салона с распознанным значением, а у \(name) бывают разные варианты."
        return Decision(
            value: photo?.label ?? catalog?.label, source: photo == nil ? .CATALOG : .MODEL,
            conf: max(photo?.conf ?? 0, catalog?.conf ?? 0), note: nil, why: why)
    }
}

enum Autofill {
    static func run(
        _ fields: inout FieldSet, steps: [String: Evidence], salon: [String: Label] = [:],
        sound: EngineSound.Result? = nil, damages: [String] = [], location: String? = nil,
        planPlate: String? = nil, planVin: String? = nil, catalog: Catalog = .bundled,
        labels: [String] = Catalog.labels
    ) {
        let sts = documents(&fields, steps, labels)
        vehicle(&fields, steps, salon, catalog, sts)
        if let video = steps["ENGINE_VIDEO"] {
            if fields[.ENGINE_TYPE]?.value == "Электро" {
                fields.setReason(.OPERABLE, "Для электромобиля нужна проверка по видео.")
            } else if let sound, sound.running {
                fields.offer(
                    .OPERABLE,
                    FieldValue(
                        "Проверена и подтверждена", .SOUND, 0.9, video.file,
                        "Устойчивый гул двигателя \(sound.describe)"))
                fields.setReason(.OPERABLE, nil)
            } else {
                fields.setReason(.OPERABLE, "Звук двигателя не распознан. Проверьте работу по видео.")
            }
        } else {
            fields.setReason(.OPERABLE, "Нет видео работы двигателя.")
        }

        fields.setReason(.TECH_STATE, nil)
        if fields.isConfident(.OPERABLE) { fields.techState(damages) }
        if let expected = planPlate.flatMap({ PlateParser.parse($0)?.text }), let actual = fields[.PLATE]?.value,
            actual != expected
        {
            fields.setReason(.PLATE, "В заявке \(expected), на автомобиле \(actual). Сверьте номер.")
        }
        if let expected = planVin.flatMap({ VinParser.parse($0)?.text }), let actual = fields[.VIN]?.value,
            actual != expected
        {
            fields.setReason(.VIN, "В заявке \(expected), на автомобиле \(actual). Сверьте VIN.")
        }
        if let location { fields.offer(.LOCATION, FieldValue(location, .DEVICE, 1)) }
        fields.setReason(
            .LOCATION,
            fields[.LOCATION] == nil ? "Координаты не получены. Проверьте доступ к геопозиции и сигнал GPS." : nil)
    }

    private static func documents(_ f: inout FieldSet, _ steps: [String: Evidence], _ labels: [String])
        -> StsParser.Result
    {
        for (step, id) in [("VIN", FieldId.VIN), ("DASHBOARD", .MILEAGE)] {
            if let item = steps[step], let text = item.text, !text.isEmpty {
                if f.offer(id, FieldValue(text, .OCR, 0.8, item.file)) { f.setReason(id, nil) }
            }
        }
        let sides = ["STS", "STS_BACK"].compactMap { steps[$0] }
        let sts = StsParser.parse(sides.compactMap(\.raw), labels)
        let docFile = sides.first?.file

        if let plate = sts.plate?.text {
            if var current = f[.PLATE], current.source != .DOCUMENT {
                if current.value == plate {
                    current.confidence = max(current.confidence ?? 0, 0.95)
                    if current.note?.contains("совпадает с СТС") != true {
                        current.note = [current.note, "совпадает с СТС"].compactMap { $0 }.joined(separator: ". ")
                    }
                    f.replace(.PLATE, current)
                    f.setReason(.PLATE, nil)
                } else {
                    f.setReason(.PLATE, "На автомобиле \(current.value), в СТС \(plate). Сверьте номер.")
                }
            } else {
                f.offer(.PLATE, FieldValue(plate, .DOCUMENT, 0.7, docFile, "Из СТС"))
                f.setReason(.PLATE, "Номер прочитан только в СТС. Сверьте с фото автомобиля.")
            }
        }
        if let model = sts.makeModel {
            let year = sts.year.map { ", \($0) г. выпуска" } ?? ""
            if var current = f[.MAKE_MODEL], current.value == model, current.source != .DOCUMENT {
                current.confidence = max(current.confidence ?? 0, 0.95)
                if current.note?.contains("совпадает с СТС") != true {
                    current.note = [current.note, "совпадает с СТС\(year)"].compactMap { $0 }.joined(
                        separator: ". ")
                }
                f.replace(.MAKE_MODEL, current)
            } else if f[.MAKE_MODEL]?.value != model {
                let note = "Из СТС\(year)" + (f[.MAKE_MODEL].map { ". По фото похоже на \($0.value)" } ?? "")
                f.replace(.MAKE_MODEL, FieldValue(model, .DOCUMENT, 0.9, docFile, note))
            }
            f.setReason(.MAKE_MODEL, nil)
        }
        if let body = sts.body {
            f.replace(
                .BODY_TYPE, FieldValue(body, .DOCUMENT, 0.95, docFile, "Из СТС, тип ТС «\(sts.bodyText ?? body)»"))
            f.setReason(.BODY_TYPE, nil)
        }

        let found = sides.lazy.compactMap { item in
            item.text.flatMap { VinParser.parse($0) }.map { ($0.text, item.file) }
        }.first
        let docVin = found?.0 ?? sts.vin
        let vinFile = found?.1 ?? docFile
        if let docVin, f[.VIN] == nil {
            f.offer(.VIN, FieldValue(docVin, .DOCUMENT, 0.7, vinFile, "VIN с машины не прочитан"))
            f.setReason(.VIN, "VIN прочитан только в документе.")
        }
        if f[.VIN] == nil {
            f.setReason(
                .VIN, steps["VIN"] == nil ? "Нет фото VIN." : "VIN не читается. Переснимите ближе, без бликов.")
        }
        let carVin = f[.VIN]?.source == .OCR ? f[.VIN]?.value : nil
        let why =
            docVin == nil ? "Нет читаемого VIN в СТС." : (carVin == nil ? "VIN на автомобиле не прочитан." : nil)
        f.offer(.VIN_MATCH, FieldValue(FieldRules.vinMatch(carVin, docVin), .RULE, why == nil ? 1 : 0, vinFile))
        f.setReason(.VIN_MATCH, why)
        if f[.MILEAGE] == nil {
            f.setReason(
                .MILEAGE, steps["DASHBOARD"] == nil ? "Нет фото приборной панели." : "Пробег на фото не читается.")
        }
        return sts
    }

    private static func vehicle(
        _ f: inout FieldSet, _ steps: [String: Evidence], _ salon: [String: Label], _ catalog: Catalog,
        _ sts: StsParser.Result
    ) {
        let model = f[.MAKE_MODEL]
        let weight = f.isConfident(.MAKE_MODEL) ? 1 : model?.confidence ?? 0
        let type = salon["phototype"]
        let invalid = type?.label != "SALON" && (type?.conf ?? 0) >= 0.7
        for id in [FieldId.ENGINE_TYPE, .DRIVE, .BODY_TYPE, .STEERING, .TRANSMISSION] {
            if id == .BODY_TYPE, sts.body != nil { continue }
            let name = model?.value
            let raw = name.flatMap { catalog.guess($0, id) }
            let guess = (raw?.count ?? 0) >= 10 ? raw : nil
            let note = guess.map { "\(name ?? "") — \(Int($0.share * 100))% из \($0.count) объявлений" }
            if id == .STEERING || id == .TRANSMISSION {
                let photo = invalid ? nil : salon[id == .STEERING ? "steering" : "gearbox"]
                let g = guess.map { Label(label: $0.value, conf: $0.share * weight) }
                let d = FieldRules.decide(id, photo: photo, catalog: g, model: name, vin: f[.VIN]?.value)
                if let value = d.value {
                    f.offer(
                        id,
                        FieldValue(
                            value, d.source, d.conf, d.source == .MODEL ? steps["SALON"]?.file : nil,
                            d.note ?? note))
                }
                f.setReason(
                    id,
                    invalid && d.source != .RULE
                        ? "На снимке не виден салон. Переснимите руль и рычаг КПП." : d.why)
            } else if let guess {
                f.offer(id, FieldValue(guess.value, .CATALOG, guess.share * weight, nil, note))
                let detail = id == .BODY_TYPE ? (sts.bodyText.map { " В СТС указано «\($0)»." } ?? "") : ""
                f.setReason(
                    id,
                    guess.share < 0.8
                        ? "У \(name ?? "") бывают разные варианты. \(guess.distribution).\(detail)" : nil)
            } else {
                f.setReason(
                    id, name.map { "Нет данных по \($0) в справочнике." } ?? "Марка и модель не определены.")
            }
        }
    }
}
