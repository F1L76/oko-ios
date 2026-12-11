import CoreGraphics
import CoreText
import Foundation
import zlib

enum Export {
    static func pdf(_ r: Record) throws -> URL {
        let out = r.dir.appendingPathComponent("act_\(r.id).pdf")
        let data = NSMutableData()
        var page = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(data: data),
            let c = CGContext(consumer: consumer, mediaBox: &page, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        var y: CGFloat = 0
        var number = 0
        func text(
            _ value: String, _ x: CGFloat, _ baseline: CGFloat, _ size: CGFloat, _ bold: Bool = false,
            _ muted: Bool = false
        ) {
            let font = CTFontCreateWithName((bold ? "HelveticaNeue-Bold" : "HelveticaNeue") as CFString, size, nil)
            let color =
                muted ? CGColor(gray: 0.36, alpha: 1) : CGColor(red: 0.04, green: 0.13, blue: 0.23, alpha: 1)
            let attr = NSAttributedString(
                string: value,
                attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
                ])
            c.textPosition = CGPoint(x: x, y: 842 - baseline)
            CTLineDraw(CTLineCreateWithAttributedString(attr), c)
        }
        func begin(_ name: String) {
            if number > 0 { c.endPDFPage() }
            c.beginPDFPage(nil)
            number += 1
            text("ОКО    /    ОСМОТР ТРАНСПОРТА", 34, 38, 10, true)
            text(stamp(r.startedAt), 452, 38, 10)
            text(name, 34, 81, 22, true)
            text(r.id, 34, 818, 9, false, true)
            text("Стр. \(number)", 520, 818, 9)
            y = 110
        }
        func paragraph(_ str: String, _ bold: Bool = false) {
            for line in str.components(separatedBy: .newlines) {
                var chunk = line[...]
                while !chunk.isEmpty {
                    if y > 790 { begin("Продолжение акта") }
                    let n = min(chunk.count, bold ? 65 : 80)
                    text(String(chunk.prefix(n)), 34, y, bold ? 11 : 10, bold, !bold)
                    chunk = chunk.dropFirst(n)
                    y += 15
                }
            }
        }
        begin("Акт осмотра автомобиля")
        paragraph((r.role == "CLIENT" ? "Самоосмотр клиента" : "Осмотр сюрвейером") + "   •   " + r.device)
        paragraph("Начало  \(stamp(r.startedAt))    Завершение  \(stamp(r.finishedAt))")
        paragraph("Геопозиция в начале  " + (r.startLocation?.display ?? "нет данных"))
        paragraph("Геопозиция в конце  " + (r.finishLocation?.display ?? "нет данных"))
        paragraph((r.vehicleType ?? "Транспорт") + "   •   \(r.sectors.count) из 8 сторон")
        if !r.missing.isEmpty { paragraph("Не сняты  " + r.missing.map(\.title).joined(separator: ", ")) }
        paragraph(
            r.damageAvailable
                ? "Повреждений по модели  \(r.damageTypes.count)"
                : "Автоматическая проверка повреждений недоступна")
        if r.video != nil { paragraph("Приложена запись двигателя отдельным файлом") }
        for id in FieldId.allCases {
            guard let v = r.fields[id] else { continue }
            if y > 740 { begin("Данные осмотра") }
            y += 7
            paragraph(id.title + "   ·   " + v.value, true)
            paragraph(
                [v.source.title, v.confidence.map { String(Int($0 * 100)) + "%" }, v.note, v.evidence].compactMap {
                    $0
                }.joined(separator: "   ·   "))
        }
        func photo(_ title: String, _ name: String, _ damages: [Damage], _ annotations: [PhotoAnnotation] = []) throws {
            let img = try r.image(name)
            begin(title)
            let k = min(527 / CGFloat(img.width), 600 / CGFloat(img.height))
            let w = CGFloat(img.width) * k
            let h = CGFloat(img.height) * k
            let rect = CGRect(x: (595 - w) / 2, y: 842 - 110 - h, width: w, height: h)
            c.draw(img, in: rect)
            c.setStrokeColor(red: 0.91, green: 0.25, blue: 0.10, alpha: 1)
            for region in damages.map(\.box) + annotations.map(\.box) {
                var box = region
                box.origin.y = 1 - region.maxY
                c.stroke(box.within(rect), width: 2)
            }
            y = 735
            paragraph(name)
            for mark in annotations { paragraph("Отмечено вручную • " + mark.type + "  " + mark.comment) }
            for d in damages { paragraph(d.type + "  \(Int(d.conf*100))%") }
        }
        for s in r.sectors { try autoreleasepool { try photo(s.title, s.photo, s.damages, s.annotations ?? []) } }
        for s in Step.allCases where s != .ENGINE_VIDEO {
            if let e = r.steps[s.id] { try autoreleasepool { try photo(s.title, e.file, []) } }
        }
        c.endPDFPage()
        c.closePDF()
        try (data as Data).write(to: out, options: .atomic)
        return out
    }
    static func zip(_ r: Record) throws -> URL {
        let pdfURL = try pdf(r)
        let names =
            ["report.json", "steps.json", "fields.json", "meta.json", pdfURL.lastPathComponent]
            + r.sectors.map(\.photo) + r.steps.values.map(\.file)
        let dest = r.dir.appendingPathComponent("paket_\(r.id).zip")
        try archive(names.sorted().map { r.dir.appendingPathComponent($0) }, to: dest)
        return dest
    }
    // JPEG and video are compressed. ZIP STORE keeps them intact and needs no external dependency.
    static func archive(_ urls: [URL], to dest: URL) throws {
        let tmp = dest.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Data().write(to: tmp)
        let f = try FileHandle(forWritingTo: tmp)
        defer { try? f.close() }
        var directory = Data()
        for url in urls {
            let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
            let name = Data(url.lastPathComponent.utf8)
            guard let size = UInt32(exactly: bytes.count), let offset = UInt32(exactly: try f.offset()) else {
                throw CocoaError(.fileWriteOutOfSpace)
            }
            let crc = bytes.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, size) }
            var common = Data()
            common.u16(20)
            common.u16(2048)
            common.u16(0)
            common.u16(0)
            common.u16(33)
            common.u32(UInt32(crc))
            common.u32(size)
            common.u32(size)
            common.u16(UInt16(name.count))
            common.u16(0)
            var header = Data()
            header.u32(0x0403_4b50)
            header.append(common)
            header.append(name)
            try f.write(contentsOf: header)
            try f.write(contentsOf: bytes)
            directory.u32(0x0201_4b50)
            directory.u16(20)
            directory.append(common)
            directory.u16(0)
            directory.u16(0)
            directory.u16(0)
            directory.u32(0)
            directory.u32(offset)
            directory.append(name)
        }
        guard let start = UInt32(exactly: try f.offset()) else { throw CocoaError(.fileWriteOutOfSpace) }
        let length = UInt32(directory.count)
        directory.u32(0x0605_4b50)
        directory.u16(0)
        directory.u16(0)
        directory.u16(UInt16(urls.count))
        directory.u16(UInt16(urls.count))
        directory.u32(length)
        directory.u32(start)
        directory.u16(0)
        try f.write(contentsOf: directory)
        try f.close()
        if FileManager.default.fileExists(atPath: dest.path) {
            _ = try FileManager.default.replaceItemAt(dest, withItemAt: tmp)
        } else {
            try FileManager.default.moveItem(at: tmp, to: dest)
        }
    }
}
extension Data {
    fileprivate mutating func u16(_ n: UInt16) {
        Swift.withUnsafeBytes(of: n.littleEndian) { append(contentsOf: $0) }
    }
    fileprivate mutating func u32(_ n: UInt32) {
        Swift.withUnsafeBytes(of: n.littleEndian) { append(contentsOf: $0) }
    }
}
