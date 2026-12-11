import Foundation

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

/// Clockwise, from the front of the car. Raw values also serve as view.onnx labels.
enum Sector: String, Codable, CaseIterable, Identifiable {
    case front = "FRONT"
    case frontRight = "FRONT_RIGHT"
    case right = "RIGHT"
    case rearRight = "REAR_RIGHT"
    case rear = "REAR"
    case rearLeft = "REAR_LEFT"
    case left = "LEFT"
    case frontLeft = "FRONT_LEFT"
    var id: String { rawValue }
    var angle: Double { Double(Self.allCases.firstIndex(of: self)!) * 45 }
    var title: String {
        switch self {
        case .front: return "Спереди"
        case .frontRight: return "Спереди справа"
        case .right: return "Правый бок"
        case .rearRight: return "Сзади справа"
        case .rear: return "Сзади"
        case .rearLeft: return "Сзади слева"
        case .left: return "Левый бок"
        case .frontLeft: return "Спереди слева"
        }
    }

    static func norm(_ a: Double) -> Double {
        guard a.isFinite else { return 0 }
        let result = a.truncatingRemainder(dividingBy: 360)
        return result < 0 ? result + 360 : result
    }

    static func of(_ angle: Double) -> Sector {
        allCases[Int((norm(angle) / 45).rounded()) % 8]
    }

    static func delta(_ a: Double, _ b: Double) -> Double {
        let d = norm(b - a)
        return d > 180 ? d - 360 : d
    }

    static func nextTarget(current: Double, missing: [Sector]) -> (Sector, Bool)? {
        missing.min { abs(delta(current, $0.angle)) < abs(delta(current, $1.angle)) }
            .map { ($0, delta(current, $0.angle) >= 0) }
    }
}

enum StartSide {
    static func resolve(_ votes: [[String: Double]]) -> Sector? {
        guard !votes.isEmpty else { return nil }
        let scores = Sector.allCases.map { sector -> (Sector, Double) in
            let total = votes.reduce(0.0) { $0 + ($1[sector.rawValue] ?? 0) }
            return (sector, total / Double(votes.count))
        }.sorted { $0.1 > $1.1 }
        guard scores[0].1 >= 0.55, scores[0].1 - scores[1].1 >= 0.15 else { return nil }
        return scores[0].0
    }

    static func frontHeading(_ heading: Double, _ side: Sector) -> Double {
        Sector.norm(heading - side.angle)
    }
}

/// Access on the same serial queue as InspectionSession. Times are monotonic milliseconds.
final class TargetLock {
    enum Verdict { case same, other, unknown }
    private let galleryLimit: Int
    private var gallery = [[Double]]()
    private var otherStreak = 0
    private var lastAddMs: Int64 = 0
    private(set) var plate: Plate?
    private(set) var warning = false
    var hasReference: Bool { !gallery.isEmpty }

    init(galleryLimit: Int = 40) { self.galleryLimit = max(2, galleryLimit) }

    func lockPlate(_ p: Plate) {
        if plate == nil { plate = p }
    }

    func similarity(_ probs: [Double]) -> Double {
        gallery.reduce(0.0) { best, reference in
            guard reference.count == probs.count else { return best }
            let overlap = zip(probs, reference).reduce(0.0) { $0 + min($1.0, $1.1) }
            return max(best, overlap)
        }
    }

    func addShot(probs: [Double]?, now: Int64) {
        guard let probs, !probs.isEmpty else { return }
        // Preserve the first, trusted capture as subsequent views rotate through the gallery.
        if gallery.count >= galleryLimit { gallery.remove(at: 1) }
        gallery.append(probs)
        lastAddMs = now
    }

    @discardableResult
    func check(probs: [Double]?, recentPlate: Plate?, now: Int64) -> Verdict {
        let verdict: Verdict
        if let plate, let recentPlate {
            verdict = plate.text == recentPlate.text ? .same : .other
        } else if let probs, hasReference {
            let sim = similarity(probs)
            verdict = sim < 0.05 ? .other : .same
            if sim > 0.3 && now - lastAddMs > 1500 {
                addShot(probs: probs, now: now)
            }
        } else {
            verdict = .unknown
        }
        otherStreak = verdict == .other ? otherStreak + 1 : 0
        switch verdict {
        case .other: warning = otherStreak >= 2 || (plate != nil && recentPlate != nil)
        case .same: warning = false
        case .unknown: break
        }
        return verdict
    }
}

struct Shot: Codable, Equatable {
    let sector: Sector
    let file: String
    let score: Double
    let conf: Double
    let box: CGRect
    let takenAt: Int64
}

final class InspectionSession {
    let startHeading: Double
    let lock = TargetLock()
    var plate: Plate?
    var vehicleType: String?
    private(set) var shots = [Sector: Shot]()
    private var lastCaptureMs: Int64?
    var capturing = false

    init(startHeading: Double) { self.startHeading = startHeading }
    func position(_ heading: Double) -> Double { Sector.norm(heading - startHeading) }
    var missing: [Sector] { Sector.allCases.filter { shots[$0] == nil } }
    var complete: Bool { missing.isEmpty }

    static func score(box: CGRect, conf: Double, isMoto: Bool = false) -> Double {
        let area = Double(box.width * box.height)
        let offset = abs(Double(box.midX) - 0.5)
        guard !isMoto, !box.isEmpty, area >= 0.12, offset <= 0.2 else { return 0 }
        return conf * min(area / 0.5, 1) * (1 - offset)
    }

    func shouldCapture(sector: Sector, score: Double, now: Int64) -> Bool {
        guard !capturing, score > 0 else { return false }
        if let lastCaptureMs, now - lastCaptureMs < 800 { return false }
        guard let previous = shots[sector] else { return true }
        return score > previous.score * 1.25 && now - previous.takenAt > 2500
    }

    func markCapturing(now: Int64) {
        capturing = true
        lastCaptureMs = now
    }

    /// Delete the returned file only after the replacement and its metadata have been saved.
    @discardableResult
    func record(_ shot: Shot) -> String? {
        let old = shots.updateValue(shot, forKey: shot.sector)
        capturing = false
        return old?.file == shot.file ? nil : old?.file
    }
}
