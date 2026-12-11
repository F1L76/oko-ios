import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Testing

@testable import OkoCore

@Test func allModels() throws {
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Models")
    let ml = Inference(root: dir)
    let c = try #require(CGImage.rgba(480, 640))
    c.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    c.fill(CGRect(x: 0, y: 0, width: 480, height: 640))
    let image = try #require(c.makeImage())
    let t = try image.tensor(320, letter: true).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    #expect(abs(t[0] - 114.0 / 255) < 0.001)
    #expect(t[160] == 1 && t[160 + 320 * 320] == 0)
    for name in Inference.required {
        let (p, shape, side) = try ml.run(name, image)
        print(name, side, shape, p.max() ?? 0)
        #expect(p.allSatisfy { $0.isFinite })
        if ["plate", "detector"].contains(name) {
            #expect(side == 320)
            #expect(shape == [1, name == "plate" ? 5 : 84, 2100])
        } else {
            let count = try ml.names(name).count
            #expect(shape == [1, count])
            #expect(abs(p.reduce(0, +) - 1) < 0.0001)
            #expect(side == (name == "phototype" ? 160 : 224))
        }
    }
}

@Test func nms() {
    let a: [Float] = [160, 161, 160, 161, 100, 100, 60, 60, 0.8, 0.9]
    let boxes = Yolo.decode(a, shape: [1, 5, 2], size: 320, threshold: 0.35)
    #expect(boxes.count == 1)
    #expect((boxes.first?.conf ?? 0) > 0.89)
}

@Test func exportAndReload() throws {
    setenv("OKO_TEST_ROOT", FileManager.default.temporaryDirectory.appendingPathComponent("oko-tests").path, 1)
    var r = Record(role: "CLIENT", device: "Test")
    defer { try? FileManager.default.removeItem(at: r.dir) }
    r.stage = "done"
    r.fields.setManual(.VIN, "123")
    r.fields.setReason(.VIN, "проверка")
    r.finishedAt = millis()
    try r.save()
    let loaded = try Record.load(r.dir)
    #expect(loaded.fields == r.fields)
    let url = try Export.zip(r)
    let pdf = try #require(CGPDFDocument(try Export.pdf(r) as CFURL))
    #expect(pdf.numberOfPages >= 1)
    #if os(macOS)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        p.arguments = ["-t", url.path]
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
    #endif
}

@Test func deviceCheckAndCatalog() throws {
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Models")
    let results = try Inference(root: dir).selfTest()
    #expect(results.count == 8)
    let data = try Data(contentsOf: dir.appendingPathComponent("catalog.json"))
    let catalog = try JSONDecoder().decode(Catalog.Entries.self, from: data)
    #expect(!catalog.isEmpty)
}

@Test func inspectionPackageWithPhotos() throws {
    setenv("OKO_TEST_ROOT", FileManager.default.temporaryDirectory.appendingPathComponent("oko-tests").path, 1)
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Models")
    let ml = Inference(root: root)
    var r = Record(role: "SURVEYOR", device: "Test", plan: Plan(date: nil, client: "test", plate: "E369TC76"))
    defer { try? FileManager.default.removeItem(at: r.dir) }
    try r.save()
    let c = try #require(CGImage.rgba(900, 600))
    c.setFillColor(gray: 1, alpha: 1)
    c.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
    let attrs: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName(
            "Helvetica" as CFString, 56, nil)
    ]
    c.textPosition = CGPoint(x: 65, y: 280)
    CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "E369TC76", attributes: attrs)), c)
    let img = try #require(c.makeImage())
    for name in ["front.jpg", "salon.jpg"] {
        let target = try #require(
            CGImageDestinationCreateWithURL(
                r.dir.appendingPathComponent(name) as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(target, img, nil)
        #expect(CGImageDestinationFinalize(target))
    }
    r.sectors = [Side(.front, "front.jpg", Yolo.unit)]
    r.steps["SALON"] = Evidence(file: "salon.jpg")
    r.startLocation = GeoPoint(lat: 55.0, lon: 37.0, accuracyM: 11, time: millis())
    try r.analyze(ml, live: PlateParser.parse("E369TC76"))
    try r.fill(ml)
    #expect(r.fields[.PLATE]?.value == "Е369ТС76")
    #expect(r.fields[.LOCATION]?.source == .DEVICE)
    #expect(!r.damageAvailable)
    #expect(r.missing.count == 7)
    try r.save()
    let loaded = try Record.load(r.dir)
    #expect(loaded.steps == r.steps)
    let json =
        try JSONSerialization.jsonObject(with: Data(contentsOf: r.dir.appendingPathComponent("report.json")))
        as! [String: Any]
    #expect((json["steps"] as? [String: String])?["SALON"] == "salon.jpg")
    #expect(json["start_location"] != nil)
    #expect((json["fields"] as? [String: Any])?["PLATE"] != nil)
    let pdf = try #require(CGPDFDocument(try Export.pdf(r) as CFURL))
    #expect(pdf.numberOfPages >= 3)
    _ = try Export.zip(r)
    _ = try Export.zip(r)
}
