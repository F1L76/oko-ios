import CoreGraphics
import Foundation
import OnnxRuntimeBindings
import Vision

extension CGImage {
    func resize(_ w: Int, _ h: Int) -> CGImage {
        guard width != w || height != h else { return self }
        guard let c = Self.rgba(w, h) else { return self }
        c.interpolationQuality = .low
        c.draw(self, in: CGRect(x: 0, y: 0, width: w, height: h))
        return c.makeImage() ?? self
    }
    static func rgba(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4 * w,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
    }
    func crop(_ rect: CGRect, _ pad: CGFloat = 0) -> CGImage {
        let r = rect.insetBy(dx: -pad, dy: -pad).intersection(Yolo.unit)
        return cropping(to: r.applying(CGAffineTransform(scaleX: CGFloat(width), y: CGFloat(height))).integral)
            ?? self
    }
    func tensor(_ s: Int, letter: Bool) throws -> Data {
        let box = Letterbox(width: width, height: height, size: s)
        let r = letter ? box.pixels : CGRect(x: 0, y: 0, width: s, height: s)
        let w = Int(r.width)
        let h = Int(r.height)
        var image = self
        while image.width >= 2 * w || image.height >= 2 * h {
            let next = image.resize(
                image.width >= 2 * w ? image.width / 2 : image.width,
                image.height >= 2 * h ? image.height / 2 : image.height)
            if next === image { break }
            image = next
        }
        guard let ctx = Self.rgba(s, s), let p = ctx.data?.assumingMemoryBound(to: UInt8.self) else {
            throw CocoaError(.fileReadUnknown)
        }
        ctx.setFillColor(gray: 114.0 / 255, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: s, height: s))
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: r.minX, y: CGFloat(s) - r.maxY, width: r.width, height: r.height))
        let n = s * s
        var data = Data(count: 12 * n)
        data.withUnsafeMutableBytes { raw in
            let dst = raw.bindMemory(to: Float.self)
            for i in 0..<n {
                dst[i] = Float(p[i * 4]) / 255
                dst[i + n] = Float(p[i * 4 + 1]) / 255
                dst[i + 2 * n] = Float(p[i * 4 + 2]) / 255
            }
        }
        return data
    }
    func ocr(rows: Bool = false) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US", "ru-RU"]
        request.minimumTextHeight = 0.008
        do { try VNImageRequestHandler(cgImage: self, options: [:]).perform([request]) } catch { return "" }
        let cells = (request.results ?? []).compactMap { item -> OCRCell? in
            guard let str = item.topCandidates(1).first?.string else { return nil }
            let r = item.boundingBox
            return OCRCell(rect: CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height), text: str)
        }
        return rows ? OCRCell.rows(cells) : cells.map(\.text).joined(separator: "\n")
    }
}

// One instance per serial processing queue.
final class Inference {
    static let required = ["detector", "plate", "make_model", "view", "steering", "gearbox", "phototype", "taxi"]
    private let root: URL
    private var sessions = [String: OkoModel]()
    private var labels = [String: [String]]()
    init(root: URL = Bundle.main.bundleURL.appendingPathComponent("Models")) { self.root = root }
    var damageAvailable: Bool {
        ["damage.onnx", "damage_labels.txt"].allSatisfy {
            FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path)
        }
    }
    func run(_ name: String, _ image: CGImage) throws -> ([Float], [Int], Int) {
        if sessions[name] == nil {
            sessions[name] = try OkoModel(path: root.appendingPathComponent(name + ".onnx").path)
        }
        guard let model = sessions[name] else { throw CocoaError(.fileReadCorruptFile) }
        let out = try model.run(image.tensor(model.side, letter: name == "plate"))
        let floats = out.values.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        return (floats, out.shape.map(\.intValue), model.side)
    }
    func names(_ name: String) throws -> [String] {
        if let n = labels[name] { return n }
        let text = try String(contentsOf: root.appendingPathComponent(name + "_labels.txt"), encoding: .utf8)
        let n = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter {
            !$0.isEmpty
        }
        labels[name] = n
        return n
    }
    func scores(_ name: String, _ image: CGImage) throws -> [Double] {
        let (p, shape, _) = try run(name, image)
        guard shape == [1, try names(name).count] else { throw CocoaError(.fileReadCorruptFile) }
        return p.map(Double.init)
    }
    func top(_ name: String, _ image: CGImage) throws -> Label {
        let p = try scores(name, image)
        guard let idx = p.indices.max(by: { p[$0] < p[$1] }) else { throw CocoaError(.fileReadCorruptFile) }
        return Label(label: try names(name)[idx], conf: p[idx])
    }
    func boxes(_ name: String, _ image: CGImage) throws -> [Yolo.Box] {
        let (p, shape, s) = try run(name, image)
        let car = name == "detector"
        let list = Yolo.decode(
            p, shape: shape, size: s, threshold: car ? 0.4 : 0.35, classes: car ? Set(Yolo.vehicles.keys) : nil)
        guard name == "plate" else { return list }
        let lb = Letterbox(width: image.width, height: image.height, size: s)
        return list.compactMap { b in
            let r = lb.unmap(b.rect)
            return r.isEmpty ? nil : Yolo.Box(rect: r, cls: b.cls, conf: b.conf)
        }
    }
    func vehicles(_ image: CGImage) throws -> [Detection] {
        try boxes("detector", image).map { Detection(rect: $0.rect, type: Yolo.vehicles[$0.cls]!, conf: $0.conf) }
    }
    func plates(_ image: CGImage, car: CGRect, file: String) throws -> [PlateRead] {
        let live = file.isEmpty
        let area = car.insetBy(dx: live ? -0.05 : -0.04, dy: live ? -0.05 : -0.04).intersection(Yolo.unit)
        var reads = [PlateRead]()
        for (i, b) in try boxes("plate", image.crop(area)).prefix(live ? 1 : 2).enumerated()
        where i == 0 || b.conf >= 0.5 {
            let r = b.rect.within(area)
            func read(_ rect: CGRect, wide: Bool = false, region: Bool = false) -> String {
                let piece = image.crop(
                    rect.insetBy(dx: -rect.width * (wide ? 0.15 : 0.06), dy: -rect.height * (wide ? 0.45 : 0.2)))
                let scale = min(16, max(1, region ? 160 / Double(piece.height) : 560 / Double(piece.width)))
                return piece.resize(Int(Double(piece.width) * scale), Int(Double(piece.height) * scale)).ocr(
                    rows: true)
            }
            for wide in (live ? [false] : [false, true]) {
                let text = read(r, wide: wide)
                if let p = PlateReader.parse(text.components(separatedBy: .newlines)) {
                    reads.append(.of(p, file, b.conf))
                    break
                }
                if let body = PlateParser.body(text) {
                    reads.append(PlateRead(file: file, conf: b.conf, body: body))
                }
            }
            if !live,
                let region = PlateParser.region(
                    read(
                        CGRect(x: r.minX + 0.66 * r.width, y: r.minY, width: r.width * 0.42, height: r.height),
                        region: true))
            {
                reads.append(PlateRead(file: file, conf: b.conf, region: region, regionOnly: true))
            }
        }
        return reads
    }
}

extension CGRect {
    func within(_ r: CGRect) -> CGRect {
        CGRect(
            x: r.minX + minX * r.width, y: r.minY + minY * r.height, width: width * r.width,
            height: height * r.height)
    }
}

extension Inference {
    /// A deterministic device check. Never opens the camera or reads inspection materials.
    func selfTest() throws -> [String] {
        guard let context = CGImage.rgba(480, 640) else { throw CocoaError(.fileReadUnknown) }
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 480, height: 640))
        guard let frame = context.makeImage() else { throw CocoaError(.fileReadUnknown) }
        var result = [String]()
        for name in Self.required {
            let start = ProcessInfo.processInfo.systemUptime
            let (values, shape, side) = try run(name, frame)
            let seconds = ProcessInfo.processInfo.systemUptime - start
            let target: [Int]
            switch name {
            case "detector": target = [1, 84, 2100]
            case "plate": target = [1, 5, 2100]
            default: target = [1, try names(name).count]
            }
            guard shape == target, values.allSatisfy({ $0.isFinite }),
                shape.count != 2 || abs(values.reduce(0, +) - 1) < 0.0001
            else {
                throw NSError(
                    domain: "Oko", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Некорректный результат модели " + name])
            }
            result.append("\(name)   ·   \(side) × \(side) → \(shape)   ·   \(Int(seconds*1000)) мс")
        }
        return result
    }
}
