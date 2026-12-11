import Foundation

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

struct Detection: Equatable {
    var rect: CGRect
    var type: String
    var conf: Double
}

struct Damage: Codable, Equatable {
    var type: String
    var conf: Double
    var box: CGRect

    init(type: String, conf: Double, box: CGRect) {
        self.type = type
        self.conf = conf
        self.box = box
    }

    private enum Keys: String, CodingKey { case type, conf, box }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        type = try c.decode(String.self, forKey: .type)
        conf = try c.decode(Double.self, forKey: .conf)
        let b = try c.decode([CGFloat].self, forKey: .box)
        guard b.count == 4, b[2] >= b[0], b[3] >= b[1] else {
            throw DecodingError.dataCorruptedError(
                forKey: .box, in: c, debugDescription: "Invalid damage rectangle")
        }
        box = CGRect(x: b[0], y: b[1], width: b[2] - b[0], height: b[3] - b[1])
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(type, forKey: .type)
        try c.encode(conf, forKey: .conf)
        try c.encode([box.minX, box.minY, box.maxX, box.maxY], forKey: .box)
    }
}

struct Letterbox {
    let pixels: CGRect
    let size: Int

    init(width: Int, height: Int, size: Int) {
        self.size = size
        let k = Double(size) / Double(max(width, height))
        let w = max(1, min(size, Int(Double(width) * k)))
        let h = max(1, min(size, Int(Double(height) * k)))
        pixels = CGRect(x: (size - w) / 2, y: (size - h) / 2, width: w, height: h)
    }

    func unmap(_ r: CGRect) -> CGRect {
        let s = CGFloat(size)
        return CGRect(
            x: (r.minX * s - pixels.minX) / pixels.width,
            y: (r.minY * s - pixels.minY) / pixels.height,
            width: r.width * s / pixels.width, height: r.height * s / pixels.height
        )
        .intersection(Yolo.unit)
    }
}

enum Yolo {
    static let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
    static let vehicles = [2: "Легковой автомобиль", 3: "Мотоцикл", 5: "Автобус", 7: "Грузовой автомобиль"]
    struct Box {
        var rect: CGRect
        var cls: Int
        var conf: Double
    }

    static func iou(_ a: CGRect, _ b: CGRect) -> Double {
        let overlap = a.intersection(b)
        guard !overlap.isEmpty else { return 0 }
        let common = overlap.width * overlap.height
        return Double(common / (a.width * a.height + b.width * b.height - common))
    }

    /// Ultralytics exports [batch=1, cx/cy/w/h + classes, anchors] in planar order.
    static func decode(
        _ values: [Float], shape: [Int], size: Int, threshold: Float,
        classes: Set<Int>? = nil
    ) -> [Box] {
        guard shape.count == 3, shape[0] == 1, shape[1] > 4, shape[2] > 0, size > 0,
            shape[1] <= values.count / shape[2], shape[1] * shape[2] == values.count
        else { return [] }
        let n = shape[2]
        let accepted = (0..<(shape[1] - 4)).filter { classes?.contains($0) ?? true }
        var candidates: [Box] = []
        for i in 0..<n {
            var best = -1
            var conf = threshold
            for cls in accepted {
                let p = values[(4 + cls) * n + i]
                if p.isFinite && p > conf {
                    best = cls
                    conf = p
                }
            }
            guard best >= 0 else { continue }
            let x = values[i] / Float(size)
            let y = values[i + n] / Float(size)
            let w = values[i + 2 * n] / Float(size)
            let h = values[i + 3 * n] / Float(size)
            guard x.isFinite, y.isFinite, w.isFinite, h.isFinite, w > 0, h > 0 else { continue }
            let rect = CGRect(
                x: CGFloat(x - w / 2), y: CGFloat(y - h / 2),
                width: CGFloat(w), height: CGFloat(h)
            ).intersection(unit)
            if !rect.isEmpty { candidates.append(Box(rect: rect, cls: best, conf: Double(conf))) }
        }
        var kept: [Box] = []
        for candidate in candidates.sorted(by: { $0.conf > $1.conf }) {
            if !kept.contains(where: { iou($0.rect, candidate.rect) > 0.5 }) {
                kept.append(candidate)
            }
        }
        return kept
    }
}

struct OCRCell {
    let rect: CGRect
    let text: String

    static func rows(_ cells: [Self]) -> String {
        var lines = [[Self]]()
        for c in cells.sorted(by: { $0.rect.midY < $1.rect.midY }) {
            if let last = lines.last {
                let top = last.reduce(CGFloat(0)) { $0 + $1.rect.minY } / CGFloat(last.count)
                let bottom = last.reduce(CGFloat(0)) { $0 + $1.rect.maxY } / CGFloat(last.count)
                if c.rect.midY >= top && c.rect.midY <= bottom {
                    lines[lines.count - 1].append(c)
                    continue
                }
            }
            lines.append([c])
        }
        return lines.map { row in
            row.sorted { $0.rect.minX < $1.rect.minX }.map(\.text).joined(separator: " | ")
        }.joined(separator: "\n")
    }
}
