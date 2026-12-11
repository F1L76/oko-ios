import AVFoundation
import AVKit
import CoreHaptics
import QuickLook
import SwiftUI
import UIKit

struct OkoGlassBackground: View {
    var body: some View {
        ZStack {
            Color(red: 0.025, green: 0.035, blue: 0.055)
            RadialGradient(
                colors: [.mint.opacity(0.18), .clear], center: .topTrailing,
                startRadius: 10, endRadius: 360)
            RadialGradient(
                colors: [.blue.opacity(0.12), .clear], center: .bottomLeading,
                startRadius: 10, endRadius: 420)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

extension View {
    @ViewBuilder func okoGlass(cornerRadius: CGFloat = 22, tint: Color = .mint.opacity(0.10)) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular.tint(tint).interactive(true), in: shape)
        } else {
            self
                .background(.ultraThinMaterial, in: shape)
                .background(tint, in: shape)
                .overlay(shape.strokeBorder(.white.opacity(0.16), lineWidth: 1))
        }
    }
}

@main struct OkoApp: App {
    var body: some Scene {
        WindowGroup {
            OkoLaunchExperience {
                Group {
                    #if DEBUG
                        if CommandLine.arguments.contains("--check-oko-models") {
                            NavigationStack { ModelCheck() }
                        } else {
                            Cabinet()
                        }
                    #else
                        Cabinet()
                    #endif
                }
            }
            .preferredColorScheme(.dark).tint(.mint)
            .environment(\.locale, Locale(identifier: "ru_RU"))
        }
    }
}

private struct OkoLaunchExperience<Content: View>: View {
    let content: Content
    @State private var showingSplash = true
    @State private var scanning = false

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        ZStack {
            content
                .opacity(showingSplash ? 0 : 1)
                .allowsHitTesting(!showingSplash)
                .accessibilityHidden(showingSplash)
            if showingSplash {
                OkoLaunchSplash(scanning: scanning)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .task {
            scanning = true
            do {
                try await Task.sleep(nanoseconds: 320_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await playOkoLaunchHaptic()
            guard !Task.isCancelled else { return }
            try? await Task.sleep(nanoseconds: 250_000_000)
            withAnimation(.easeOut(duration: 0.24)) { showingSplash = false }
        }
    }
}

@MainActor
private func playOkoLaunchHaptic() async {
    if CHHapticEngine.capabilitiesForHardware().supportsHaptics {
        do {
            let engine = try CHHapticEngine()
            let crank: [(time: TimeInterval, intensity: Float)] = [
                (0.00, 0.22), (0.16, 0.32), (0.30, 0.46),
                (0.42, 0.62), (0.53, 0.80), (0.63, 0.94),
            ]
            var events = crank.map { pulse in
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: pulse.intensity),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.86),
                    ],
                    relativeTime: pulse.time)
            }
            events.append(
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 1),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.38),
                    ],
                    relativeTime: 0.78))
            events.append(
                CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.56),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.28),
                ],
                relativeTime: 0.88,
                duration: 0.62))
            let pattern = try CHHapticPattern(events: events, parameterCurves: [])
            let player = try engine.makePlayer(with: pattern)
            try await engine.start()
            try player.start(atTime: CHHapticTimeImmediate)
            do {
                try await Task.sleep(nanoseconds: 1_600_000_000)
            } catch {
                try? await engine.stop()
                return
            }
            try await engine.stop()
            return
        } catch {
            // Fall back to the UIKit generator if Core Haptics cannot start.
        }
    }

    let feedback = UIImpactFeedbackGenerator(style: .medium)
    feedback.prepare()
    for (delay, intensity): (UInt64, CGFloat) in [
        (180_000_000, 0.35), (160_000_000, 0.50),
        (130_000_000, 0.72), (100_000_000, 1.0),
    ] {
        try? await Task.sleep(nanoseconds: delay)
        feedback.impactOccurred(intensity: intensity)
        feedback.prepare()
    }
    UIImpactFeedbackGenerator(style: .heavy).impactOccurred(intensity: 1)
}

private struct OkoLaunchSplash: View {
    let scanning: Bool

    var body: some View {
        ZStack {
            OkoGlassBackground()
            VStack(spacing: 18) {
                Image("OkoAppLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 158, height: 158)
                    .clipShape(RoundedRectangle(cornerRadius: 38, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 38, style: .continuous)
                            .strokeBorder(.white.opacity(0.18), lineWidth: 1)
                    }
                    .shadow(color: .mint.opacity(scanning ? 0.38 : 0.14), radius: scanning ? 24 : 12)
                    .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: scanning)
                Text("ОКО")
                    .font(.system(size: 32, weight: .semibold, design: .rounded))
                    .tracking(3)
                Text("ОСМОТР АВТОМОБИЛЯ")
                    .font(.caption.weight(.medium))
                    .tracking(1.8)
                    .foregroundStyle(.secondary)
                ProgressView().tint(.mint).padding(.top, 6).scaleEffect(0.9)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Око. Осмотр автомобиля. Загрузка")
    }
}
enum Route: Identifiable {
    case start
    case inspect(Record)
    case review(Record)
    case report(Record)
    var id: String {
        switch self {
        case .start: return "start"
        case .inspect: return "capture"
        case .review: return "review"
        case .report: return "report"
        }
    }
}
struct Cabinet: View {
    @State private var route: Route?
    @State private var list = [Record]()
    @State private var remove: Record?
    @State private var error: String?
    private func status(for item: Record) -> String {
        switch item.stage {
        case "done": return "Акт сформирован"
        case "steps": return "Продолжить съёмку"
        case "review": return "Проверить данные"
        default: return "Продолжить обход • \(item.sectors.count) / 8"
        }
    }
    func load() {
        do {
            try FileManager.default.createDirectory(at: Disk.root, withIntermediateDirectories: true)
            let folders = try FileManager.default.contentsOfDirectory(
                at: Disk.root, includingPropertiesForKeys: nil)
            list = folders.compactMap { try? Record.load($0) }.sorted { $0.startedAt > $1.startedAt }
            var queue = Data()
            for item in list where item.makeModelQueued {
                var obj = try JSONSerialization.jsonObject(with: Disk.encode(item)) as! [String: Any]
                obj = obj.filter { ["plate", "finished_at", "vehicle_type"].contains($0.key) }
                obj["inspection"] = item.id
                obj["reason"] = "low_conf"
                obj["photos"] = try JSONSerialization.jsonObject(with: Disk.encode(item.sectors))
                obj["guess"] = try JSONSerialization.jsonObject(with: Disk.encode(item.makeModel))
                queue.append(try JSONSerialization.data(withJSONObject: obj))
                queue.append(10)
            }
            try queue.write(to: Disk.root.appendingPathComponent("to_label.jsonl"), options: .atomic)
        } catch { self.error = error.localizedDescription }
    }
    func open(_ item: Record) {
        switch item.stage {
        case "done": route = .report(item)
        case "review": route = .review(item)
        case "steps", "walk": route = .inspect(item)
        default: remove = item
        }
    }
    private var controls: some View {
        Section {
            Button { route = .start } label: {
                SwiftUI.Label("Новый осмотр", systemImage: "viewfinder").font(.headline)
                    .frame(maxWidth: .infinity).padding(.vertical, 12)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .okoGlass(cornerRadius: 24, tint: .mint.opacity(0.28))
        }.listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
    }

    @ViewBuilder private var inspections: some View {
        if list.isEmpty {
            ContentUnavailableView("Осмотров пока нет", systemImage: "car.side",
                description: Text("Снимки и акты сохраняются на этом iPhone."))
        }
        ForEach(list) { item in
            Button { open(item) } label: {
                InspectionRow(item: item, statusText: status(for: item))
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .okoGlass(cornerRadius: 20, tint: .white.opacity(0.035))
            }
            .buttonStyle(.plain)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .swipeActions {
                Button("Удалить", role: .destructive) { remove = item }
            }
        }
    }

    private var cabinetList: some View {
        List {
            controls
            inspections
            Section("О приложении") {
                NavigationLink("Политика конфиденциальности") { PrivacyPolicyView() }
            }
        }
        .scrollContentBackground(.hidden)
        .background { OkoGlassBackground() }
        .navigationTitle("Око")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                NavigationLink(destination: ModelCheck()) {
                    SwiftUI.Label("Проверить распознавание", systemImage: "viewfinder")
                }
            }
        }
    }

    var body: some View {
        NavigationStack { cabinetList }
        .onAppear(perform: load)
        .alert("Удалить осмотр?", isPresented: present($remove), presenting: remove) { item in
            Button("Удалить", role: .destructive) {
                do {
                    try FileManager.default.removeItem(at: item.dir)
                    load()
                } catch { self.error = error.localizedDescription }
            }
            Button("Отмена", role: .cancel) {}
        } message: { r in
            Text(
                ""
                    + "Фото, видео и акт будут удалены с телефона.")
        }
        .problem($error)
        .fullScreenCover(item: $route, onDismiss: load, content: modal)
    }

    @ViewBuilder private func modal(_ destination: Route) -> some View {
        switch destination {
        case .start: CaptureView(existing: nil) { route = .review($0) }
        case .inspect(let item): CaptureView(existing: item) { route = .review($0) }
        case .review(let item): Review(record: item) { route = .report($0) }
        case .report(let item): ReportView(record: item) { route = .review($0) }
        }
    }
}
func present<T>(_ value: Binding<T?>) -> Binding<Bool> {
    Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
}
extension View {
    func problem(_ error: Binding<String?>) -> some View {
        alert("Око", isPresented: present(error)) {
            Button("Понятно", role: .cancel) {}
        } message: {
            Text(error.wrappedValue ?? "")
        }
    }
}
struct ModelCheck: View {
    @State private var results = [String]()
    @State private var failure: String?
    var body: some View {
        List {
            Section("Распознавание на iPhone") {
                Text("По фотографиям Око находит автомобиль и госномер, предлагает марку и модель, распознаёт признаки такси. По снимку салона определяет тип отделки, расположение руля и тип коробки передач. VIN и текст документов распознаёт Apple Vision.")
                Text("Анализ выполняется на устройстве локальными моделями. Автоматические результаты нужно проверить перед формированием акта.")
                    .foregroundStyle(.secondary)
            }
            Section("Состояние распознавания") {
                if let failure {
                    Text(failure).foregroundStyle(.orange)
                } else if results.isEmpty {
                    ProgressView("Проверяю локальное распознавание…")
                } else {
                    SwiftUI.Label("Локальное распознавание готово", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.mint)
                }
            }
            Text(
                "Проверка использует тестовый кадр без личных данных. Она подтверждает запуск локального распознавания, но не оценивает точность на фотографиях автомобиля."
            ).font(.footnote)
            if !Inference().damageAvailable {
                Text("Автоматическая проверка повреждений пока недоступна: в доступном комплекте нет обученной модели для этой функции.")
                    .font(.footnote)
            }
        }
        .scrollContentBackground(.hidden)
        .background { OkoGlassBackground() }
        .navigationTitle("Проверка распознавания").navigationBarTitleDisplayMode(.inline)
            .task {
                do {
                    results = try await Task.detached(priority: .userInitiated) { try Inference().selfTest() }
                        .value
                    #if DEBUG
                        if CommandLine.arguments.contains("--check-oko-models") {
                            let check = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                                .appendingPathComponent("oko-check.json")
                            try Disk.save(results, check)
                        }
                    #endif
                } catch { failure = error.localizedDescription }
            }
    }
}

private struct InspectionRow: View {
    let item: Record
    let statusText: String

    private var cover: UIImage? {
        guard let file = item.sectors.first?.photo else { return nil }
        return UIImage(contentsOfFile: item.dir.appendingPathComponent(file).path)
    }

    var body: some View {
        let color: Color = item.stage == "done" ? .mint : .orange
        let title: String = item.title.isEmpty ? "Осмотр автомобиля" : item.title
        HStack {
            if let cover {
                Image(uiImage: cover).resizable().scaledToFill().frame(width: 68, height: 74).clipped()
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: stamp(item.startedAt)).font(.caption).foregroundStyle(.secondary)
                Text(verbatim: title).font(.headline)
                Text(verbatim: statusText).font(.caption).foregroundStyle(color)
            }
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(.secondary)
        }
    }
}


private struct PrivacyPolicyView: View {
    var body: some View {
        List {
            Section("Какие данные использует Око") {
                Text("Для осмотра приложение использует фото и видео автомобиля, распознанные значения документов и номера, а также геопозицию, если она разрешена. Камера, микрофон и геопозиция запрашиваются у iOS в момент использования соответствующих функций.")
            }
            Section("Обработка и хранение") {
                Text("В текущей версии распознавание выполняется на iPhone локальными моделями ONNX и Apple Vision. Материалы осмотра и сформированные отчёты сохраняются в приложении на устройстве. Приложение не отправляет их на сервер разработчика.")
            }
            Section("Экспорт и удаление") {
                Text("Фото, видео и отчёты передаются за пределы приложения только по вашему действию через системное меню «Поделиться». Удалите осмотр в кабинете, чтобы удалить его материалы и отчёт из хранилища приложения.")
            }
            Section("Контакты") {
                Text("В этой сборке нет сетевой учётной записи или формы связи. Адрес опубликованной политики и контакт разработчика должны быть добавлены в карточку приложения до публикации в App Store.")
            }
        }
        .scrollContentBackground(.hidden)
        .background { OkoGlassBackground() }
        .navigationTitle("Конфиденциальность")
        .navigationBarTitleDisplayMode(.inline)
    }
}
