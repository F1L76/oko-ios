import AVFoundation
import AVKit
import CoreLocation
import QuickLook
import SwiftUI

struct CaptureView: View {
    @Environment(\.dismiss) var dismiss
    let existing: Record?
    let done: (Record) -> Void
    @StateObject private var cam = Camera()
    @StateObject private var gps = GPS()
    @State private var active: Record?
    @State private var role: String?
    @State private var mic = false
    @State private var camera = false
    @State private var exit = false
    @State private var waiting = false
    @State private var video: URL?
    @State private var permissionError: String?
    @AppStorage("spokenWalkHints") private var spokenHints = false
    @State private var speaker = AVSpeechSynthesizer()
    private var frame: FrameState { cam.status }
    func request(_ who: String) {
        role = who
        waiting = true
        Task {
            camera = await AVCaptureDevice.requestAccess(for: .video)
            guard camera else {
                waiting = false
                permissionError = "Разрешите доступ к камере в настройках iPhone."
                return
            }
            mic = await AVCaptureDevice.requestAccess(for: .audio)
            gps.start()
            go()
        }
    }
    func go() {
        guard active == nil, let role, camera, gps.decided else { return }
        waiting = false
        if role == "CLIENT" && !gps.authorized {
            permissionError = "Для самоосмотра включите точную геопозицию в настройках Око."
            return
        }
        let item =
            existing
            ?? Record(
                role: role, device: UIDevice.current.model + " • iOS " + UIDevice.current.systemVersion, plan: nil
            )
        active = item
        cam.start(item, mic: mic)
        cam.update(gps.fix)
        UIApplication.shared.isIdleTimerDisabled = true
    }
    var body: some View {
        NavigationStack {
            mainContent
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline).toolbar {
                if active != nil && cam.step == nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { spokenHints.toggle() } label: {
                            Image(systemName: spokenHints ? "speaker.wave.2.fill" : "speaker.slash")
                        }
                        .accessibilityLabel(spokenHints ? "Выключить озвучку" : "Включить озвучку")
                    }
                }
                if cam.ready {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { cam.toggleTorch() } label: {
                            Image(systemName: cam.torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                        }
                        .accessibilityLabel(cam.torchOn ? "Выключить фонарик" : "Включить фонарик")
                        .disabled(cam.busy != nil || cam.recording)
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { if active == nil { dismiss() } else { exit = true } }.disabled(
                        cam.recording || cam.busy != nil)
                }
            }
        }
        .onAppear {
            // Older builds stored a selected system voice identifier. Voice choice is now
            // delegated to iOS so the app cannot pin an optional downloaded voice.
            UserDefaults.standard.removeObject(forKey: "spokenWalkVoiceIdentifier")
            request(existing?.role ?? "CLIENT")
        }
        .task {
            var lastSpokenHint: String?
            while !Task.isCancelled {
                guard spokenHints, cam.ready, active != nil, cam.step == nil, cam.busy == nil else {
                    if !spokenHints || active == nil { lastSpokenHint = nil }
                    do { try await Task.sleep(for: .milliseconds(250)) } catch { break }
                    continue
                }

                let candidate = frame.hint
                if candidate != lastSpokenHint && !speaker.isSpeaking {
                    do { try await Task.sleep(for: .milliseconds(650)) } catch { break }
                    guard spokenHints, cam.ready, active != nil, cam.step == nil, cam.busy == nil,
                        frame.hint == candidate, !speaker.isSpeaking
                    else { continue }

                    let phrase = AVSpeechUtterance(string: candidate)
                    phrase.voice = AVSpeechSynthesisVoice(language: "ru-RU")
                    phrase.rate = AVSpeechUtteranceDefaultSpeechRate
                    speaker.usesApplicationAudioSession = true
                    speaker.speak(phrase)
                    lastSpokenHint = candidate
                }
                do { try await Task.sleep(for: .milliseconds(200)) } catch { break }
            }
        }
        .onChange(of: spokenHints) { _, enabled in
            if !enabled {
                speaker.stopSpeaking(at: .immediate)
            }
        }
        .onChange(of: gps.decided) { _, _ in go() }
        .onChange(of: gps.fix?.time) { _, _ in cam.update(gps.fix) }
        .onChange(of: cam.result?.id) { _, _ in if let r = cam.result { done(r) } }
        .onDisappear {
            speaker.stopSpeaking(at: .immediate)
            cam.stop()
            gps.stop()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .alert("Закрыть осмотр?", isPresented: $exit) {
            Button("Выйти", role: .destructive) { dismiss() }
            Button("Остаться", role: .cancel) {}
        } message: {
            Text(
                cam.step == nil
                    ? "Снятые ракурсы сохранятся. Обход можно продолжить из кабинета." : "Подтверждённые материалы останутся в кабинете."
            )
        }
        .alert("Доступ к устройству", isPresented: present($permissionError)) {
            Button("Настройки") { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }
            Button("Закрыть", role: .cancel) {}
        } message: {
            Text(permissionError ?? "")
        }
        .problem($cam.error)
        .quickLookPreview($video)
    }
    @ViewBuilder private var mainContent: some View {
        if active == nil { setup } else { activeContent }
    }
    private var navigationTitle: String {
        if active == nil { return "Новый осмотр" }
        return cam.step == nil ? "Обход автомобиля" : "Материалы"
    }
    private var activeContent: some View {
        VStack(spacing: 10) {
            if let step = cam.step { stepBanner(step) } else { header }
            preview.overlay { detectedStartButton }
            activeDetails
        }
        .padding(.horizontal)
        .padding(.bottom, 10)
        .background(Color.black)
    }
    @ViewBuilder private var activeDetails: some View {
        if let busy = cam.busy {
            CaptureHintCard(title: "Идёт обработка", text: busy, symbol: "gearshape.2.fill")
        } else if let vinLocation = cam.vinLocation {
            CaptureHintCard(title: "Где искать VIN", text: vinLocation, symbol: "location.viewfinder")
            action("Перейти к съёмке VIN") { cam.acknowledgeVINLocation() }
        } else if let step = cam.step {
            stepControls(step)
        } else {
            walkControls
        }
    }
    @ViewBuilder private var walkControls: some View {
        CaptureHintCard(
            title: frame.warning ? "Внимание" : frame.started ? "Следующий ракурс" : "Подсказка",
            text: frame.hint,
            symbol: frame.warning ? "exclamationmark.triangle.fill" : "viewfinder",
            warning: frame.warning)
        if !frame.started, let existing, !existing.sectors.isEmpty {
            savedSectors(existing)
        }
        if frame.started {
            action("Завершить обход") { cam.finish() }.disabled(frame.taken.isEmpty)
        }
    }
    var setup: some View {
        Form {
            Section("Перед началом") {
                CaptureHintCard(
                    title: "Порядок осмотра",
                    text: "Обойдите автомобиль с камерой, затем снимите VIN, приборную панель, работу двигателя, салон, подкапотное пространство и СТС.",
                    symbol: "checklist")
                Text(
                    "Наведите камеру на автомобиль. Когда система его распознает, в центре появится кнопка начала осмотра. Для осмотра нужны камера и точная геопозиция; микрофон используется при проверке двигателя. Данные хранятся на iPhone."
                )
            }
            if waiting { ProgressView("Запрашиваю доступ…") }
        }
    }
    @ViewBuilder var detectedStartButton: some View {
        if cam.ready, !frame.started, frame.canBegin, cam.step == nil, cam.busy == nil {
            Button {
                cam.begin()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "viewfinder")
                    Text(startButtonTitle)
                }
                    .font(.headline.weight(.semibold))
                    .padding(.horizontal, 22)
                    .padding(.vertical, 16)
                    .foregroundStyle(.black)
                    .background(.mint, in: Capsule())
                    .shadow(color: .black.opacity(0.3), radius: 14, y: 6)
            }
        }
    }
    private var startButtonTitle: String {
        existing?.stage == "walk" ? "Продолжить осмотр" : "Начать осмотр"
    }
    private func stepBanner(_ step: Step) -> some View {
        let title = "ШАГ \(step.index + 1) ИЗ 7 / \(step.title.uppercased())"
        return Text(title)
            .font(.caption.bold())
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .okoGlass(cornerRadius: 16, tint: .mint.opacity(0.11))
    }
    private func savedSectors(_ record: Record) -> some View {
        let titles = record.sectors.map(\.title).joined(separator: ", ")
        return Text("Сохранено: \(titles)").font(.footnote)
    }
    var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(frame.plate ?? frame.main?.type ?? "Поиск автомобиля").font(.headline)
                Text(frame.started ? "Снято сторон  \(frame.taken.count) / 8" : "Детектор  \(frame.ms) мс").font(
                    .caption
                ).foregroundStyle(.secondary)
            }
            Spacer()
            if frame.started {
                VStack(spacing: 0) {
                    Text("Перед")
                    ZStack {
                        Capsule()
                            .fill(.white.opacity(0.25))
                            .overlay { Capsule().strokeBorder(.white.opacity(0.65)) }
                            .frame(width: 20, height: 39)
                        RoundedRectangle(cornerRadius: 3)
                            .fill(.black.opacity(0.55))
                            .frame(width: 14, height: 16)
                        VStack(spacing: 24) {
                            carLights(.yellow)
                            carLights(.red)
                        }
                        .accessibilityHidden(true)
                        ForEach(Sector.allCases) { s in
                            Circle().fill(frame.taken.contains(s) ? Color.mint : Color.gray.opacity(0.5)).frame(
                                width: 9, height: 9
                            )
                            .overlay {
                                if frame.position == s { Circle().stroke(Color.white, lineWidth: 2).padding(-2) }
                            }
                            .offset(x: 29 * sin(s.angle * .pi / 180), y: -29 * cos(s.angle * .pi / 180))
                        }
                    }
                    .frame(width: 76, height: 76)
                    Text("Зад")
                }
                .font(.caption2.weight(.semibold))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Ракурсы автомобиля. Перед вверху, зад внизу.")
                .accessibilityValue("Снято сторон: \(frame.taken.count) из 8")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .okoGlass(cornerRadius: 22, tint: .mint.opacity(0.10))
    }
    private func carLights(_ color: Color) -> some View {
        HStack(spacing: 6) {
            ForEach(0..<2, id: \.self) { _ in
                Capsule().fill(color).frame(width: 4, height: 3)
            }
        }
    }

    var preview: some View {
        GeometryReader { geo in
            let size = geo.size
            let w = min(size.width, size.height * frame.aspect)
            let h = w / frame.aspect
            ZStack {
                CameraPreview(capture: cam.capture)
                if let e = cam.review, let active {
                    Color.black
                    let url = active.dir.appendingPathComponent(e.file)
                    if cam.step == .ENGINE_VIDEO {
                        Button {
                            video = url
                        } label: {
                            Image(systemName: "play.circle.fill").font(.largeTitle).imageScale(.large).accessibilityLabel("Воспроизвести видео")
                        }
                    } else if let photo = UIImage(contentsOfFile: url.path) {
                        Image(uiImage: photo).resizable().scaledToFit()
                    }
                } else if cam.step == nil {
                    ForEach(frame.boxes.indices, id: \.self) { i in
                        let d = frame.boxes[i]
                        let r = d.rect
                        RoundedRectangle(cornerRadius: 8).stroke(
                            frame.warning ? Color.red : (d == frame.main ? .mint : .white), lineWidth: 2
                        )
                        .frame(width: r.width * w, height: r.height * h)
                        .overlay(alignment: .topLeading) {
                            Text(d.type + " \(Int(d.conf*100))%")
                                .font(.caption2).padding(5)
                                .okoGlass(cornerRadius: 9, tint: .black.opacity(0.25))
                        }
                        .position(x: (size.width - w) / 2 + r.midX * w, y: (size.height - h) / 2 + r.midY * h)
                    }
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
        }
    }
    @ViewBuilder func stepControls(_ s: Step) -> some View {
        if let item = cam.review {
            let resultText = item.text
                ?? (s == .ENGINE_VIDEO
                    ? "Видео записано" : s.auto ? "Не прочитано. Можно заполнить вручную." : "Снимок готов")
            CaptureHintCard(
                title: s.auto && item.text == nil ? "Проверьте снимок" : "Результат",
                text: [item.qualityHint, resultText].compactMap { $0 }.joined(separator: "\n"),
                symbol: s.auto && item.text == nil ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
                warning: item.qualityHint != nil || (s.auto && item.text == nil))
            HStack {
                Button("Переснять") { cam.retake(item) }
                action("Продолжить") { cam.accept(item) }
            }
        } else if cam.recording {
            CaptureHintCard(
                title: "Идёт запись • 8 секунд",
                text: "Держите приборную панель и тахометр в кадре.",
                symbol: "record.circle.fill",
                warning: true)
        } else {
            CaptureHintCard(
                title: "Что нужно снять",
                text: frame.hint,
                symbol: stepSymbol(s),
                warning: frame.warning)
            if s == .ENGINE_VIDEO && !mic {
                CaptureHintCard(
                    title: "Микрофон недоступен",
                    text: "Проверку двигателя по видео можно будет выполнить вручную.",
                    symbol: "mic.slash.fill",
                    warning: true)
            }
            HStack {
                if s.document { Button("Пропустить") { cam.accept(nil) } }
                action(s == .ENGINE_VIDEO ? "Записать видео" : "Сделать снимок") { cam.shutter() }
            }
        }
    }

    private func stepSymbol(_ step: Step) -> String {
        switch step {
        case .VIN: return "barcode.viewfinder"
        case .DASHBOARD: return "speedometer"
        case .ENGINE_VIDEO: return "video.fill"
        case .SALON: return "steeringwheel"
        case .ENGINE_BAY: return "car.side"
        case .STS, .STS_BACK: return "doc.text.viewfinder"
        }
    }
}

private struct CaptureHintCard: View {
    let title: String
    let text: String
    let symbol: String
    var warning = false

    private var accent: Color { warning ? .orange : .mint }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 18, style: .continuous) }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(warning ? Color.white : Color.black)
                .frame(width: 44, height: 44)
                .background(accent, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title.uppercased())
                    .font(.caption.weight(.bold))
                    .tracking(0.5)
                    .foregroundStyle(accent)
                Text(text)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accent.opacity(warning ? 0.20 : 0.15), in: shape)
        .overlay(shape.strokeBorder(accent.opacity(warning ? 0.75 : 0.55), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}

func action(_ title: String, _ block: @escaping () -> Void) -> some View {
    Button(action: block) {
        Text(title).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 12)
    }
    .buttonStyle(.plain)
    .foregroundStyle(.white)
    .okoGlass(cornerRadius: 20, tint: .mint.opacity(0.24))
}
