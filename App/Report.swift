import Vision
import QuickLook
import SwiftUI
import UIKit

private func provenance(_ value: FieldValue) -> String {
    [value.source.title, value.confidence.map { String(Int($0 * 100)) + "%" }, value.note].compactMap { $0 }
        .joined(separator: " · ")
}

struct Review: View {
    @Environment(\.dismiss) var dismiss
    @State var record: Record
    let done: (Record) -> Void
    @State private var inputs = [FieldId: String]()
    @State private var preview: URL?
    @State private var error: String?
    @State private var choose = false
    @State private var saving = false
    var needed: [FieldId] { record.fields.needManual().filter { $0 != .TECH_STATE } }
    func binding(_ id: FieldId) -> Binding<String> {
        Binding(get: { inputs[id] ?? record.fields[id]?.value ?? "" }, set: { inputs[id] = $0 })
    }
    func finish(_ state: String? = nil) {
        var item = record
        var missing = [String]()
        for key in needed + [.COMMENT] {
            let text = binding(key).wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty {
                if key != .COMMENT { missing.append(key.title) }
            } else {
                let reason = item.fields[key].map { "Автоматическое предложение — " + $0.value }
                item.fields.setManual(key, text, reason)
            }
        }
        guard missing.isEmpty else {
            error = "Заполните поля\n" + missing.joined(separator: "\n")
            return
        }
        if let state {
            item.fields.setManual(.TECH_STATE, state, "Работоспособность не проверена")
        } else if !item.fields.techState(item.damageTypes) {
            choose = true
            return
        }
        item.stage = "done"
        item.finishedAt = millis()
        saving = true
        let final = item
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try final.save()
                    _ = try Export.pdf(final)
                }.value
                done(final)
            } catch { self.error = error.localizedDescription }
            saving = false
        }
    }
    @ViewBuilder func row(_ key: FieldId) -> some View {
        let v = record.fields[key]
        let manual = needed.contains(key) || key == .COMMENT
        VStack(alignment: .leading, spacing: 6) {
            Text(key.title).font(.subheadline.bold()).foregroundColor(manual ? .orange : .mint)
            if let reason = record.fields.reason(key) { Text(reason).foregroundStyle(.orange).font(.footnote) }
            if manual, let file = evidenceFile(key), file.lowercased().hasSuffix(".jpg") {
                Button { preview = record.dir.appendingPathComponent(file) } label: {
                    EvidencePhoto(url: record.dir.appendingPathComponent(file), vin: key == .VIN || key == .VIN_MATCH)
                }.accessibilityLabel("Увеличить исходный снимок")
            }
            if manual {
                if let options = key.options {
                    Picker("Значение", selection: binding(key)) {
                        Text("Выбрать").tag("")
                        ForEach(options, id: \.self) { Text($0).tag($0) }
                    }
                } else {
                    TextField(
                        key == .COMMENT ? "Необязательно" : "Введите значение", text: binding(key), axis: .vertical
                    )
                    .keyboardType(key == .MILEAGE ? .numberPad : .default).autocorrectionDisabled().textFieldStyle(
                        .roundedBorder)
                }
            } else {
                Text(v?.value ?? "Определится по работоспособности")
            }
            if let v { Text(provenance(v)).font(.caption).foregroundStyle(.secondary) }
            if let file = v?.evidence ?? (key == .OPERABLE ? record.video?.lastPathComponent : nil) {
                Button("Посмотреть материал") { preview = record.dir.appendingPathComponent(file) }.font(.caption)
            }
        }
    }
    private func evidenceFile(_ key: FieldId) -> String? {
        if let file = record.fields[key]?.evidence { return file }
        switch key {
        case .VIN: return record.steps["VIN"]?.file ?? record.steps["STS"]?.file
        case .VIN_MATCH: return record.steps["STS"]?.file
        case .MILEAGE: return record.steps["DASHBOARD"]?.file
        case .STEERING, .TRANSMISSION: return record.steps["SALON"]?.file
        default: return nil
        }
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("Требуют проверки • \(needed.count)") {
                    Text("Подтверждённые здесь значения будут отмечены как введённые вручную.").font(.footnote)
                    ForEach(needed) { row($0) }
                    row(.COMMENT)
                }
                Section("Отметить повреждения на фото") {
                    ForEach(record.sectors) { side in
                        NavigationLink(side.title + " • " + String(side.annotations?.count ?? 0)) {
                            DamageEditor(url: record.dir.appendingPathComponent(side.photo), marks: side.annotations ?? []) { marks in
                                guard let i = record.sectors.firstIndex(where: { $0.id == side.id }) else { return }
                                var updated = record
                                updated.sectors[i].annotations = marks
                                try updated.save()
                                record = updated
                            }
                        }
                    }
                }
                Section("Остальные данные") {
                    ForEach(FieldId.allCases.filter { !needed.contains($0) && $0 != .COMMENT }) { row($0) }
                }
                action(saving ? "Создаю акт…" : "Сформировать акт") { finish() }.disabled(saving)
            }
            .scrollContentBackground(.hidden)
            .background { OkoGlassBackground() }
            .navigationTitle("Проверка данных").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("В кабинет") { dismiss() }.disabled(saving) }
        }.quickLookPreview($preview).problem($error)
            .confirmationDialog("Выберите техническое состояние", isPresented: $choose, titleVisibility: .visible)
        {
            ForEach(FieldId.TECH_STATE.options ?? [], id: \.self) { s in Button(s) { finish(s) } }
        }
    }
}
struct ShareSheet: UIViewControllerRepresentable {
    let files: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: files, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
private struct OrbitPreview: View {
    let frames: [URL]
    @State private var index = 0
    @State private var dragStart: Int?

    var body: some View {
        VStack {
            if let image = UIImage(contentsOfFile: frames[index].path) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(height: 285)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 8)
                        .onChanged { gesture in
                            let start = dragStart ?? index
                            dragStart = start
                            let offset = Int((-gesture.translation.width / 9).rounded())
                            index = ((start + offset) % frames.count + frames.count) % frames.count
                        }
                        .onEnded { _ in dragStart = nil })
                    .accessibilityLabel("Обзор автомобиля")
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: index = (index + 1) % frames.count
                        case .decrement: index = (index + frames.count - 1) % frames.count
                        @unknown default: break
                        }
                    }
            }
            Text("Проведите влево или вправо, чтобы повернуть автомобиль")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

struct ReportView: View {
    @Environment(\.dismiss) var dismiss
    let record: Record
    let review: (Record) -> Void
    @State private var index = 0
    @State private var orbitFrames: [URL] = []
    @State private var preview: URL?
    @State private var files: [URL]?
    @State private var error: String?
    @State private var ask = false
    @State private var busy = false
    private func selectPhoto(_ requested: Int, withHaptics: Bool = false) {
        let next = min(max(requested, 0), max(record.sectors.count - 1, 0))
        let crossedPhotos = abs(next - index)
        guard crossedPhotos > 0 else { return }
        index = next
        guard withHaptics else { return }
        let feedback = UISelectionFeedbackGenerator()
        feedback.prepare()
        for _ in 0..<crossedPhotos {
            feedback.selectionChanged()
            feedback.prepare()
        }
    }
    enum Mode { case show, pdf, video, zip, again }
    func work(_ mode: Mode) {
        busy = true
        let r = record
        Task {
            defer { busy = false }
            do {
                if mode == .again {
                    let updated = try await Task.detached(priority: .userInitiated) {
                        var item = r
                        let ml = Inference()
                        try item.analyze(ml)
                        try item.fill(ml)
                        try item.save()
                        return item
                    }.value
                    review(updated)
                } else {
                    let url = try await Task.detached(priority: .userInitiated) {
                        try mode == .zip ? Export.zip(r) : Export.pdf(r)
                    }.value
                    if mode == .show {
                        preview = url
                    } else if mode == .video, let v = r.video {
                        files = [url, v]
                    } else {
                        files = [url]
                    }
                }
            } catch { self.error = error.localizedDescription }
        }
    }
    @ViewBuilder func thumbnail(_ file: String, _ name: String) -> some View {
        let url = record.dir.appendingPathComponent(file)
        if let img = UIImage(contentsOfFile: url.path) {
            VStack {
                Image(uiImage: img).resizable().scaledToFill().frame(width: 96, height: 80).clipShape(
                    RoundedRectangle(cornerRadius: 9))
                Text(name).font(.caption).frame(width: 96).lineLimit(2)
            }
        }
    }
    @ViewBuilder var gallery: some View {
        if record.sectors.indices.contains(index) {
            let side = record.sectors[index]
            let url = record.dir.appendingPathComponent(side.photo)
            if let img = UIImage(contentsOfFile: url.path) {
                Image(uiImage: img).resizable().scaledToFit().frame(maxHeight: 325)
                    .accessibilityLabel("Фото автомобиля: \(side.title)")
                    .onTapGesture { preview = url }
                    .gesture(
                        DragGesture(minimumDistance: 25).onEnded { g in
                            let n = record.sectors.count
                            index = (index + n + (g.translation.width < 0 ? 1 : -1)) % n
                        })
            }
            Text(side.title).font(.headline)
            if record.sectors.count > 1 {
                Slider(
                    value: Binding(get: { Double(index) }, set: { selectPhoto(Int($0.rounded()), withHaptics: true) }),
                    in: 0...Double(record.sectors.count - 1), step: 1)
                    .accessibilityLabel("Фото по кругу осмотра")
                    .accessibilityValue("\(index + 1) из \(record.sectors.count)")
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .okoGlass(cornerRadius: 18, tint: .mint.opacity(0.08))
            }
            ScrollView(.horizontal) {
                HStack {
                    ForEach(record.sectors.indices, id: \.self) { i in
                        let s = record.sectors[i]
                        Button {
                            selectPhoto(i)
                        } label: {
                            thumbnail(s.photo, s.title).opacity(i == index ? 1 : 0.6)
                        }
                    }
                }
            }
            .buttonStyle(.plain)
            .padding(.vertical, 7)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
    var body: some View {
        NavigationStack {
            List {
                Section("Обзор 360°   •   \(record.sectors.count) / 8") {
                    if orbitFrames.count > 1 { OrbitPreview(frames: orbitFrames) }
                    VStack { gallery }
                    if !record.missing.isEmpty {
                        Text("Не сняты — " + record.missing.map(\.title).joined(separator: ", ")).font(.caption)
                            .foregroundStyle(.orange)
                    }
                    ForEach(record.sectors) { side in
                        ForEach(side.annotations ?? []) { mark in
                            Text(side.title + " • " + mark.type + " " + mark.comment)
                        }
                    }
                    if !record.damageAvailable {
                        Text("Нет модели повреждений. Автоматическая проверка не проводилась.").font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(record.sectors) { s in
                            Text(
                                s.title + " — "
                                    + (s.damages.isEmpty
                                        ? "не обнаружено" : s.damages.map(\.type).joined(separator: ", ")))
                        }
                    }
                }
                Section("Материалы") {
                    if let video = record.video { Button("Посмотреть видео двигателя") { preview = video } }
                    ScrollView(.horizontal) {
                        HStack(alignment: .top) {
                            ForEach(Step.allCases.filter { $0 != .ENGINE_VIDEO }) { s in
                                if let item = record.steps[s.id] {
                                    Button {
                                        preview = record.dir.appendingPathComponent(item.file)
                                    } label: {
                                        thumbnail(item.file, s.title)
                                    }
                                }
                            }
                        }
                    }.buttonStyle(.plain)
                    Button("Открыть акт PDF") { work(.show) }
                    Menu("Поделиться или сохранить в Файлы") {
                        Button("Акт PDF") { work(.pdf) }
                        if record.video != nil { Button("Акт и видео") { work(.video) } }
                        Button("Все материалы ZIP") { work(.zip) }
                    }
                }
                Section(stamp(record.startedAt)) {
                    Text(record.role == "CLIENT" ? "Самоосмотр клиента" : "Осмотр сюрвейером")
                    ForEach(FieldId.allCases) { key in
                        if let v = record.fields[key] {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(key.title).font(.caption).foregroundStyle(.secondary)
                                Text(v.value).font(.headline)
                                Text(provenance(v)).font(.caption).foregroundColor(v.manual ? .orange : .mint)
                            }
                        }
                    }
                }
                Button("Повторить анализ") { ask = true }
            }
            .task {
                let folder = record.dir.appendingPathComponent("orbit", isDirectory: true)
                orbitFrames = (0..<72).map { folder.appendingPathComponent("\($0).jpg") }
                    .filter { FileManager.default.fileExists(atPath: $0.path) }
            }
            .scrollContentBackground(.hidden)
            .background { OkoGlassBackground() }
            .navigationTitle(record.title.isEmpty ? "Акт осмотра" : record.title).navigationBarTitleDisplayMode(
                .inline
            )
            .toolbar { Button("Готово") { dismiss() }.disabled(busy) }
            .disabled(busy).overlay {
                if busy {
                    ProgressView("Обработка…").padding(25).background(
                        .regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                }
            }
        }.problem($error).quickLookPreview($preview)
            .sheet(isPresented: present($files)) { ShareSheet(files: files ?? []) }
            .alert("Повторить анализ?", isPresented: $ask) {
                Button("Повторить") { work(.again) }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Модели заново обработают материалы. Ручные значения потребуется заполнить повторно.")
            }
    }
}

private struct DamageEditor: View {
    let url: URL
    @State var marks: [PhotoAnnotation]
    let save: ([PhotoAnnotation]) throws -> Void
    @State private var area: CGRect?
    @State private var kind = "Вмятина"
    @State private var note = ""
    @State private var error: String?
    var body: some View {
        Form {
            if let photo = UIImage(contentsOfFile: url.path) {
                Section("Обведите повреждение пальцем") {
                    Image(uiImage: photo).resizable().aspectRatio(contentMode: .fit)
                        .overlay {
                            GeometryReader { geo in
                                let size = geo.size
                                ZStack(alignment: .topLeading) {
                                    Color.clear
                                    ForEach(marks) { mark in outline(mark.box, size, .orange) }
                                    if let area { outline(area, size, .mint) }
                                }
                                .contentShape(Rectangle())
                                .gesture(DragGesture(minimumDistance: 1).onChanged { drag in
                                    let a = drag.startLocation, b = drag.location
                                    area = CGRect(x: min(a.x,b.x)/size.width, y: min(a.y,b.y)/size.height,
                                                  width: abs(a.x-b.x)/size.width, height: abs(a.y-b.y)/size.height)
                                        .intersection(CGRect(x: 0,y: 0,width: 1,height: 1))
                                })
                            }
                        }
                }
                Picker("Повреждение", selection: $kind) {
                    ForEach(["Вмятина","Царапина","Трещина","Скол","Другое"], id: \.self) { Text($0) }
                }
                TextField("Комментарий", text: $note, axis: .vertical)
                Button("Сохранить отметку") {
                    guard let area, !area.isEmpty else { return }
                    let next = marks + [PhotoAnnotation(type: kind, comment: note, box: area)]
                    do { try save(next); marks = next; self.area = nil; note = "" }
                    catch { self.error = error.localizedDescription }
                }.disabled(area?.isEmpty != false)
                ForEach(marks) { mark in
                    HStack {
                        Text(mark.type + " " + mark.comment)
                        Spacer()
                        Button(role: .destructive) {
                            let next = marks.filter { $0.id != mark.id }
                            do { try save(next); marks = next } catch { self.error = error.localizedDescription }
                        } label: { Image(systemName: "trash").accessibilityLabel("Удалить отметку") }
                    }
                }
            } else { Text("Снимок недоступен") }
        }.navigationTitle("Повреждения").problem($error)
    }
    private func outline(_ box: CGRect, _ size: CGSize, _ color: Color) -> some View {
        Rectangle().strokeBorder(color, lineWidth: 3)
            .frame(width: box.width * size.width, height: box.height * size.height)
            .position(x: box.midX * size.width, y: box.midY * size.height)
    }
}

private struct EvidencePhoto: View {
    let url: URL
    let vin: Bool
    @State private var photo: UIImage?
    var body: some View {
        Group {
            if let photo { Image(uiImage: photo).resizable().scaledToFit().frame(maxHeight: 160) }
            else { Text("Открыть фотографию") }
        }.task(id: url) {
            let result = await Task.detached(priority: .utility) { [url, vin] in
                guard let image = UIImage(contentsOfFile: url.path), let cg = image.cgImage, vin else {
                    return UIImage(contentsOfFile: url.path)
                }
                let request = VNRecognizeTextRequest()
                try? VNImageRequestHandler(cgImage: cg).perform([request])
                for observation in request.results ?? [] {
                    guard let text = observation.topCandidates(1).first?.string, VinParser.parse(text) != nil else { continue }
                    let box = observation.boundingBox.insetBy(dx: -0.035, dy: -0.035)
                    let pixels = CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
                        .applying(CGAffineTransform(scaleX: CGFloat(cg.width), y: CGFloat(cg.height)))
                    if let crop = cg.cropping(to: pixels.integral) { return UIImage(cgImage: crop) }
                }
                return image
            }.value
            if !Task.isCancelled { photo = result }
        }
    }
}
