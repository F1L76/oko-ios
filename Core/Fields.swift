import Foundation

struct Label: Codable, Equatable {
    var label: String
    var conf: Double
}

struct Evidence: Codable, Equatable {
    var file: String
    var text: String? = nil
    var raw: String? = nil
    var qualityHint: String? = nil
}

enum FieldId: String, Codable, CaseIterable, Identifiable {
    case PLATE, VIN, VIN_MATCH, MAKE_MODEL, BODY_TYPE, MILEAGE, STEERING, TRANSMISSION,
        ENGINE_TYPE, DRIVE, OPERABLE, TECH_STATE, TAXI, LOCATION, COMMENT

    var id: String { rawValue }
    var title: String {
        switch self {
        case .PLATE: return "Государственный номер"
        case .VIN: return "VIN"
        case .VIN_MATCH: return "VIN совпадает с документом"
        case .MAKE_MODEL: return "Марка / модель"
        case .BODY_TYPE: return "Тип кузова"
        case .MILEAGE: return "Пробег, км"
        case .STEERING: return "Тип руля"
        case .TRANSMISSION: return "Тип коробки передач"
        case .ENGINE_TYPE: return "Тип двигателя"
        case .DRIVE: return "Тип привода"
        case .OPERABLE: return "Работоспособность"
        case .TECH_STATE: return "Техническое состояние"
        case .TAXI: return "Признаки такси / каршеринга"
        case .LOCATION: return "Место осмотра (координаты)"
        case .COMMENT: return "Дополнительные комментарии"
        }
    }
    var minConfidence: Double {
        switch self {
        case .MAKE_MODEL: return 0.6
        case .STEERING: return 0.9
        case .TRANSMISSION: return 0.95
        case .COMMENT: return 0
        default: return 0.8
        }
    }
    var options: [String]? {
        switch self {
        case .VIN_MATCH: return ["Да", "Нет", "Сверка не проводилась"]
        case .BODY_TYPE:
            return [
                "Седан", "Хэтчбек", "Универсал", "Внедорожник / кроссовер", "Купе", "Кабриолет", "Минивэн",
                "Пикап", "Лифтбек", "Фургон",
            ]
        case .STEERING: return ["Левый", "Правый"]
        case .TRANSMISSION: return ["АКПП", "МКПП"]
        case .ENGINE_TYPE: return ["Бензин", "Дизель", "Гибрид", "Электро", "Газ"]
        case .DRIVE: return ["Полный", "Передний", "Задний"]
        case .OPERABLE: return ["Проверена и подтверждена", "Проверена и не подтверждена", "Не проверена"]
        case .TECH_STATE: return ["Пригодное", "Непригодное"]
        case .TAXI: return ["Да", "Нет"]
        default: return nil
        }
    }
}

enum Source: String, Codable {
    case OCR, MODEL, CATALOG, DOCUMENT, RULE, DEVICE, SOUND, MANUAL
    var title: String {
        switch self {
        case .OCR: return "распознано с камеры"
        case .MODEL: return "нейросеть"
        case .CATALOG: return "справочник по модели"
        case .DOCUMENT: return "из документа"
        case .RULE: return "вычислено"
        case .DEVICE: return "датчики телефона"
        case .SOUND: return "по звуку на видео"
        case .MANUAL: return "введено вручную"
        }
    }
}

struct FieldValue: Codable, Equatable {
    var value: String
    let source: Source
    var confidence: Double?
    var evidence: String?
    var note: String?
    var manual: Bool { source == .MANUAL }

    init(
        _ value: String, _ source: Source, _ confidence: Double? = nil, _ evidence: String? = nil,
        _ note: String? = nil
    ) {
        self.value = value
        self.source = source
        self.confidence = confidence
        self.evidence = evidence
        self.note = note
    }

    private enum CodingKeys: String, CodingKey { case value, source, confidence, evidence, note }
    private enum Flag: String, CodingKey { case manual }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(value, forKey: .value)
        try c.encode(source, forKey: .source)
        try c.encodeIfPresent(confidence, forKey: .confidence)
        try c.encodeIfPresent(evidence, forKey: .evidence)
        try c.encodeIfPresent(note, forKey: .note)
        var flags = encoder.container(keyedBy: Flag.self)
        try flags.encode(manual, forKey: .manual)
    }
}

struct FieldSet: Codable, Equatable {
    private var values = [FieldId: FieldValue]()
    private var reasons = [String: String]()
    init() {}

    subscript(_ id: FieldId) -> FieldValue? { values[id] }
    func reason(_ id: FieldId) -> String? { reasons[id.rawValue] }
    mutating func setReason(_ id: FieldId, _ why: String?) { reasons[id.rawValue] = why }
    @discardableResult
    mutating func offer(_ id: FieldId, _ value: FieldValue) -> Bool {
        if let old = values[id], old.manual || (old.confidence ?? 1) >= (value.confidence ?? 1) { return false }
        values[id] = value
        return true
    }
    mutating func setManual(_ id: FieldId, _ value: String, _ note: String? = nil) {
        values[id] = FieldValue(value, .MANUAL, nil, nil, note)
    }
    mutating func replace(_ id: FieldId, _ value: FieldValue) {
        if values[id]?.manual != true { values[id] = value }
    }
    func isConfident(_ id: FieldId) -> Bool {
        guard let v = values[id] else { return false }
        return !v.manual && (v.confidence ?? 1) >= id.minConfidence && reason(id) == nil
    }
    func needManual() -> [FieldId] {
        FieldId.allCases.filter { $0 != .COMMENT && values[$0]?.manual != true && !isConfident($0) }
    }
    @discardableResult
    mutating func techState(_ damages: [String]) -> Bool {
        let op = values[.OPERABLE]?.value
        guard let result = FieldRules.techState(op, damages) else {
            if values[.TECH_STATE]?.source == .RULE { values[.TECH_STATE] = nil }
            return false
        }
        replace(.TECH_STATE, FieldValue(result, .RULE, 1, nil, "По работоспособности и повреждениям"))
        return true
    }

    // Use the same flat object with _reasons as Android's fields.json.
    private enum Extra: String, CodingKey { case _reasons }
    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: FieldId.self)
        for key in data.allKeys { values[key] = try data.decode(FieldValue.self, forKey: key) }
        let extra = try decoder.container(keyedBy: Extra.self)
        reasons = try extra.decodeIfPresent([String: String].self, forKey: ._reasons) ?? [:]
    }
    func encode(to encoder: Encoder) throws {
        var data = encoder.container(keyedBy: FieldId.self)
        for (id, value) in values { try data.encode(value, forKey: id) }
        if !reasons.isEmpty {
            var extra = encoder.container(keyedBy: Extra.self)
            try extra.encode(reasons, forKey: ._reasons)
        }
    }
}

extension FieldId: CodingKey {}

enum MakeModelVote {
    struct Result {
        let label: String
        let conf: Double
        let photos: [Int]
        let reliable, total: Int
    }
    static func pick(_ photos: [Label?]) -> Result? {
        let reliable = photos.indices.filter { (photos[$0]?.conf ?? 0) >= 0.35 }
        let groups = Dictionary(grouping: reliable) { photos[$0]!.label }
        var best: Result?
        for (name, indices) in groups {
            let conf = indices.compactMap { photos[$0]?.conf }.max() ?? 0
            if let b = best, (b.photos.count, b.conf, -b.photos[0]) >= (indices.count, conf, -indices[0]) {
                continue
            }
            best = Result(label: name, conf: conf, photos: indices, reliable: reliable.count, total: photos.count)
        }
        return best
    }
}
