import AVFoundation
import CoreImage
import CoreLocation
import CoreMotion
import SwiftUI

final class GPS: NSObject, CLLocationManagerDelegate, ObservableObject {
    private let manager = CLLocationManager()
    @Published var authorized = false
    @Published var decided = false
    @Published var fix: GeoPoint?
    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
    }
    func start() {
        manager.requestWhenInUseAuthorization()
        locationManagerDidChangeAuthorization(manager)
    }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        decided = manager.authorizationStatus != .notDetermined
        let ok = [.authorizedAlways, .authorizedWhenInUse].contains(manager.authorizationStatus)
        authorized = ok && manager.accuracyAuthorization == .fullAccuracy
        if ok { manager.startUpdatingLocation() }
    }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let l = locations.last, l.horizontalAccuracy >= 0, abs(l.timestamp.timeIntervalSinceNow) < 120 else {
            return
        }
        fix = GeoPoint(
            lat: l.coordinate.latitude, lon: l.coordinate.longitude, accuracyM: l.horizontalAccuracy,
            time: Int64(l.timestamp.timeIntervalSince1970 * 1000))
    }
    func stop() { manager.stopUpdatingLocation() }
}

struct CameraPreview: UIViewRepresentable {
    let capture: AVCaptureSession
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    }
    func makeUIView(context: Context) -> Surface {
        let v = Surface()
        let l = v.layer as! AVCaptureVideoPreviewLayer
        l.session = capture
        l.videoGravity = .resizeAspect
        if let c = l.connection, c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
        return v
    }
    func updateUIView(_ uiView: Surface, context: Context) {}
}

struct FrameState {
    var hint = "Наведите камеру на автомобиль целиком"
    var boxes = [Detection]()
    var main: Detection?
    var plate: String?
    var warning = false
    var started = false, canBegin = false
    var position: Sector?
    var taken = [Sector]()
    var aspect: CGFloat = 0.75
    var ms: Int64 = 0
}

final class Camera: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate,
    AVCaptureFileOutputRecordingDelegate
{
    let capture = AVCaptureSession()
    private let movie = AVCaptureMovieFileOutput()
    private let output = AVCaptureVideoDataOutput()
    private let motion = CMMotionManager()
    private let ci = CIContext(options: [.cacheIntermediates: false])
    private let queue = DispatchQueue(label: "oko.camera", qos: .userInitiated)
    private let ml = Inference()
    private var record: Record!
    private var microphone: AVCaptureDeviceInput?
    private var imageAspect: CGFloat = 9 / 16
    private var session: InspectionSession?
    private var reader = PlateReader()
    private var votes = [(Int64, [String: Double])]()
    private var reads = [(Int64, String)]()
    private var lastOCR: Int64 = 0, lastSeen: Int64 = 0, lastView: Int64 = 0, lastCheck: Int64 = 0,
        lastFrame: Int64 = 0
    private var speed = 0.0
    private var warned = false
    private var current: Step?
    private var manual = false, paused = false, stopped = false, configured = false
    private var requestStart = false
    private var startCandidate: (side: Sector, heading: Double, time: Int64)?
    private var location: GeoPoint?
    @Published var status = FrameState()
    @Published var error: String?
    @Published var review: Evidence?
    @Published var step: Step?
    @Published var recording = false
    @Published var busy: String?
    @Published var result: Record?
    @Published var ready = false
    private func fail(_ message: String) {
        DispatchQueue.main.async {
            self.error = message
            self.busy = nil
            self.recording = false
        }
    }
    func start(_ item: Record, mic: Bool) {
        queue.async { [self] in
            guard !configured, !stopped else { return }
            configured = true
            record = item
            if item.stage == "steps" {
                current = Step.allCases.first { item.steps[$0.rawValue] == nil } ?? .STS_BACK
                DispatchQueue.main.async { self.step = self.current }
            }
            do {
                guard
                    let device = AVCaptureDevice.default(
                        current == nil ? .builtInUltraWideCamera : .builtInWideAngleCamera, for: .video,
                        position: .back)
                        ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
                else {
                    fail("Задняя камера недоступна.")
                    return
                }
                let input = try AVCaptureDeviceInput(device: device)
                guard capture.canAddInput(input) else {
                    fail("Камера занята.")
                    return
                }
                capture.addInput(input)
                if mic, let audio = AVCaptureDevice.default(for: .audio) {
                    microphone = try? AVCaptureDeviceInput(device: audio)
                }
                if capture.canSetSessionPreset(.hd1920x1080) { capture.sessionPreset = .hd1920x1080 }
                output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                output.alwaysDiscardsLateVideoFrames = true
                output.setSampleBufferDelegate(self, queue: queue)
                guard capture.canAddOutput(output) else {
                    fail("Поток кадров недоступен.")
                    return
                }
                capture.addOutput(output)
                configurePhotoStream(device)
                rotate()
                if let current { advance(to: current) }
                if motion.isDeviceMotionAvailable {
                    motion.deviceMotionUpdateInterval = 1 / 50
                    motion.startDeviceMotionUpdates(using: .xArbitraryZVertical)
                }
                capture.automaticallyConfiguresApplicationAudioSession = false
                let audioSession = AVAudioSession.sharedInstance()
                try audioSession.setCategory(.playAndRecord, mode: .default,
                    options: [.defaultToSpeaker, .allowBluetoothHFP, .allowBluetoothA2DP])
                try audioSession.setActive(true)
                capture.startRunning()
                DispatchQueue.main.async { self.ready = true }
            } catch { fail(error.localizedDescription) }
        }
    }
    func update(_ point: GeoPoint?) {
        queue.async { [self] in
            location = point
            if session != nil && record?.startLocation == nil { record?.startLocation = point }
        }
    }
    func stop() {
        queue.async { [self] in
            stopped = true
            if movie.isRecording { movie.stopRecording() }
            capture.stopRunning()
            motion.stopDeviceMotionUpdates()
        }
    }
    func begin() {
        queue.async { [self] in
            guard !stopped, !paused, current == nil, session == nil else { return }
            requestStart = true
            let now = Int64(ProcessInfo.processInfo.systemUptime * 1000)
            if let candidate = startCandidate, now - candidate.time <= 1500 {
                startWalk(side: candidate.side, heading: candidate.heading, now: now)
            }
        }
    }
    private var attemptedAutomaticFinish = false

    func finish() { queue.async { self.finishWalk() } }

    private func finishWalk() {
        guard !stopped, let s = session, !s.shots.isEmpty, !paused else { return }
        attemptedAutomaticFinish = true
        paused = true
        DispatchQueue.main.async { self.busy = "Анализ снимков…" }
        do {
            record.vehicleType = s.vehicleType
            try record.analyze(ml, live: s.plate)
            record.stage = "steps"
            try record.save()
            motion.stopDeviceMotionUpdates()
            session = nil
            switchToMainCamera()
            advance(to: .VIN)
        } catch {
            paused = false
            fail(error.localizedDescription)
        }
    }

    @Published private(set) var torchOn = false
    @Published private(set) var vinLocation: String?

    private var videoDevice: AVCaptureDevice? {
        capture.inputs.compactMap { ($0 as? AVCaptureDeviceInput)?.device }
            .first { $0.hasMediaType(.video) }
    }

    func toggleTorch() {
        queue.async { [self] in
            guard !stopped else { return }
            if videoDevice?.hasTorch != true, current == nil { switchToMainCamera() }
            guard let device = videoDevice, device.hasTorch, device.isTorchAvailable else {
                DispatchQueue.main.async { self.error = "Фонарик сейчас недоступен." }
                return
            }
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                device.torchMode = device.torchMode == .on ? .off : .on
                let enabled = device.torchMode == .on
                DispatchQueue.main.async { self.torchOn = enabled }
            } catch {
                DispatchQueue.main.async { self.error = "Не удалось переключить фонарик." }
            }
        }
    }

    func acknowledgeVINLocation() {
        queue.async { [self] in
            guard current == .VIN, paused else { return }
            DispatchQueue.main.async { self.vinLocation = nil }
            paused = false
        }
    }

    private func vinLocationHint() -> String {
        let fallback = "Начните с VIN под лобовым стеклом у панели приборов, таблички в дверном проёме или маркировки под капотом/на раме. Дополнительные места зависят от автомобиля. Сверьте номер с документами и руководством нужного года."
        guard let match = record.makeModel.first, match.conf >= 0.6 else {
            return "Модель не удалось уверенно определить. " + fallback + " Источник общих мест поиска: AAMVA."
        }
        let catalogURL = Bundle.main.bundleURL
            .appendingPathComponent("Models", isDirectory: true)
            .appendingPathComponent("vin_locations.json")
        if let data = try? Data(contentsOf: catalogURL),
           let catalog = try? JSONDecoder().decode(VINLocationCatalog.self, from: data),
           let entry = catalog.models[match.label] {
            return "\(match.label): \(entry.hint)\nИсточник: \(entry.source)"
        }
        return "\(match.label). \(fallback) Источник общих мест поиска: AAMVA."
    }

    private struct VINLocationCatalog: Decodable {
        let models: [String: VINLocationEntry]
    }

    private struct VINLocationEntry: Decodable {
        let hint: String
        let source: String
    }
    // Match the Android still/analysis aspect ratio when the lens provides a 4:3 video format.
    private func configurePhotoStream(_ camera: AVCaptureDevice) {
        imageAspect = 9 / 16
        let formats = camera.formats.filter { f in
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return d.width * 3 == d.height * 4 && d.width >= 1280 && d.width <= 2592
                && f.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= 30 && $0.maxFrameRate >= 30 }
        }
        func distance(_ f: AVCaptureDevice.Format) -> Int32 {
            abs(CMVideoFormatDescriptionGetDimensions(f.formatDescription).width - 1920)
        }
        guard let best = formats.min(by: { distance($0) < distance($1) }) else { return }
        do {
            try camera.lockForConfiguration()
            defer { camera.unlockForConfiguration() }
            camera.activeFormat = best
            camera.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
            camera.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 30)
            imageAspect = 3 / 4
        } catch { return }
    }
    private func switchToMainCamera() {
        guard
            let old = capture.inputs.compactMap({ $0 as? AVCaptureDeviceInput }).first(where: {
                $0.device.hasMediaType(.video)
            }),
            old.device.deviceType != .builtInWideAngleCamera,
            let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
            let new = try? AVCaptureDeviceInput(device: camera)
        else { return }
        capture.beginConfiguration()
        capture.removeInput(old)
        if capture.canAddInput(new) { capture.addInput(new) } else { capture.addInput(old) }
        capture.commitConfiguration()
        if capture.inputs.contains(new) {
            configurePhotoStream(camera)
            DispatchQueue.main.async { self.torchOn = camera.torchMode == .on }
        }
        rotate()
    }
    private func rotate() {
        for c in [output.connection(with: .video), movie.connection(with: .video)].compactMap({ $0 })
        where c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
    }
    private func advance(to next: Step) {
        current = next
        reads = []
        manual = false
        paused = next == .VIN
        let vinHint = next == .VIN ? vinLocationHint() : nil
        if next == .ENGINE_VIDEO {
            capture.beginConfiguration()
            capture.removeOutput(output)
            if let microphone, capture.canAddInput(microphone) { capture.addInput(microphone) }
            if capture.canSetSessionPreset(.hd1280x720) { capture.sessionPreset = .hd1280x720 }
            if capture.canAddOutput(movie) { capture.addOutput(movie) }
            capture.commitConfiguration()
        } else if !capture.outputs.contains(output) {
            capture.beginConfiguration()
            if capture.outputs.contains(movie) { capture.removeOutput(movie) }
            if let microphone, capture.inputs.contains(microphone) { capture.removeInput(microphone) }
            if capture.canSetSessionPreset(.hd1920x1080) { capture.sessionPreset = .hd1920x1080 }
            if capture.canAddOutput(output) { capture.addOutput(output) }
            capture.commitConfiguration()
            if let device = capture.inputs.compactMap({ $0 as? AVCaptureDeviceInput }).first(where: {
                $0.device.hasMediaType(.video)
            })?.device {
                configurePhotoStream(device)
            }
        }
        rotate()
        DispatchQueue.main.async {
            self.vinLocation = vinHint
            self.step = next
            self.review = nil
            self.busy = nil
            self.status = FrameState(hint: next.hint, aspect: next == .ENGINE_VIDEO ? 9 / 16 : self.imageAspect)
        }
    }
    func shutter() {
        queue.async { [self] in
            guard !paused, let current else { return }
            if current != .ENGINE_VIDEO {
                manual = true
                return
            }
            guard movie.connection(with: .video) != nil else {
                fail("Не удалось включить видеозапись.")
                return
            }
            paused = true
            movie.maxRecordedDuration = CMTime(seconds: 8, preferredTimescale: 600)
            movie.startRecording(
                to: record.dir.appendingPathComponent("engine_video_\(millis()).mov"), recordingDelegate: self)
            DispatchQueue.main.async { self.recording = true }
        }
    }
    func fileOutput(
        _ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
        from connections: [AVCaptureConnection], error: Error?
    ) {
        queue.async { [self] in
            guard !stopped else { return }
            if let error, (error as NSError).userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool != true {
                paused = false
                fail(error.localizedDescription)
                return
            }
            let mp4 = outputFileURL.deletingPathExtension().appendingPathExtension("mp4")
            guard
                let export = AVAssetExportSession(
                    asset: AVURLAsset(url: outputFileURL), presetName: AVAssetExportPresetPassthrough)
            else {
                paused = false
                fail("Не удалось подготовить видео.")
                return
            }
            export.outputFileType = .mp4
            export.outputURL = mp4
            export.exportAsynchronously {
                let success = export.status == .completed
                if success { try? FileManager.default.removeItem(at: outputFileURL) }
                let item = Evidence(file: (success ? mp4 : outputFileURL).lastPathComponent)
                DispatchQueue.main.async {
                    self.recording = false
                    self.review = item
                }
            }
        }
    }
    func retake(_ e: Evidence) {
        queue.async { [self] in
            try? FileManager.default.removeItem(at: record.dir.appendingPathComponent(e.file))
            reads = []
            paused = false
            DispatchQueue.main.async { self.review = nil }
        }
    }
    func accept(_ item: Evidence?) {
        queue.async { [self] in
            guard let s = current, item != nil || s.document else { return }
            paused = true
            do {
                if let item {
                    record.steps[s.rawValue] = item
                    if let text = item.text, s == .VIN || s == .DASHBOARD {
                        let stable = reads.filter { $0.1 == text }.count >= 2
                        record.fields.offer(
                            s == .VIN ? .VIN : .MILEAGE, FieldValue(text, .OCR, stable ? 0.95 : 0.8, item.file))
                    }
                }
                try record.save()
                if s.index + 1 < Step.allCases.count && !(s == .STS && item == nil) {
                    advance(to: Step.allCases[s.index + 1])
                    return
                }
                DispatchQueue.main.async { self.busy = "Заполнение формы…" }
                record.finishLocation = location
                try record.fill(ml)
                try record.save()
                let done = record!
                DispatchQueue.main.async {
                    self.result = done
                    self.busy = nil
                }
            } catch { fail(error.localizedDescription) }
        }
    }
    private static func qualityHint(_ image: CGImage, step: Step, value: String?) -> String? {
        guard step.auto || step.document else { return nil }
        let size = 160
        var pixels = [UInt8](repeating: 0, count: size * size)
        let sampled = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let ctx = CGContext(data: bytes.baseAddress, width: size, height: size, bitsPerComponent: 8,
                bytesPerRow: size, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
            return true
        }
        guard sampled else { return nil }
        var clipped = 0, edges = 0
        for y in 24..<136 {
            for x in 16..<144 {
                let i = y * size + x, p = Int(pixels[i])
                if p >= 251 { clipped += 1 }
                edges += abs(p - Int(pixels[i-1])) + abs(p - Int(pixels[i-size]))
            }
        }
        if clipped > 4300 { return "Много пересвеченных участков. Измените угол и проверьте текст." }
        if edges < 86000 { return "Мало чётких деталей. Сфокусируйтесь на тексте и переснимите." }
        if step.auto && value == nil { return "Значение не прочитано. Приблизьте текст или заполните поле вручную." }
        return nil
    }
    private func persist(_ image: CGImage, _ name: String) throws -> String {
        let file = "\(name.lowercased())_\(millis()).jpg"
        guard let data = UIImage(cgImage: image).jpegData(compressionQuality: 0.92) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try data.write(to: record.dir.appendingPathComponent(file), options: .atomic)
        return file
    }
    func captureOutput(
        _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection
    ) {
        guard !paused, !stopped, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let now = Int64(ProcessInfo.processInfo.systemUptime * 1000)
        guard now - lastFrame >= 90 else { return }
        lastFrame = now
        if let current, !current.auto && !manual { return }
        let ciImage = CIImage(cvPixelBuffer: buffer)
        guard let image = ci.createCGImage(ciImage, from: ciImage.extent) else { return }
        do {
            if let s = current {
                let raw = s.auto || s.document ? image.ocr(rows: s.document) : nil
                let value = raw.flatMap { s.read($0) }
                reads.removeAll { now - $0.0 > 3000 }
                if let value { reads.append((now, value)) }
                let stable = value.map { v in reads.filter { $0.1 == v }.count >= 2 } ?? false
                guard manual || stable else {
                    DispatchQueue.main.async { self.status.hint = value.map { "Прочитано • " + $0 } ?? s.hint }
                    return
                }
                manual = false
                let file = try persist(image, s.id)
                paused = true
                let evidence = Evidence(file: file, text: value, raw: s.document ? raw : nil, qualityHint: Self.qualityHint(image, step: s, value: value))
                DispatchQueue.main.async {
                    self.review = evidence
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
            } else {
                try walk(image, now)
            }
        } catch {
            paused = true
            fail("Ошибка обработки кадра. " + error.localizedDescription)
        }
    }
    private func startWalk(side: Sector, heading: Double, now: Int64) {
        do {
            requestStart = false
            let s = InspectionSession(startHeading: StartSide.frontHeading(heading, side))
            for side in record.sectors {
                if let original = try? record.image(side.photo),
                   let reference = try? ml.scores("make_model", original.crop(side.rect, 0.03)) {
                    s.lock.addShot(probs: reference, now: now)
                }
                s.record(Shot(sector: side.sector, file: side.photo, score: 1, conf: 1, box: side.rect, takenAt: now))
            }
            if let recent = record.plate ?? reader.recent(now: now) {
                s.plate = recent
                s.lock.lockPlate(recent)
            }
            if record.sectors.isEmpty { record.startedAt = millis() }
            record.startLocation = record.startLocation ?? location
            try record.save()
            session = s
            let taken = Array(s.shots.keys)
            DispatchQueue.main.async {
                self.status.started = true
                self.status.canBegin = false
                self.status.taken = taken
                self.status.hint = "Осмотр начат"
            }
        } catch {
            fail("Не удалось сохранить начало осмотра. " + error.localizedDescription)
        }
    }
    private var lastOrbitFrame: Int64 = 0

    private func captureOrbitFrame(_ image: CGImage, position: Double, now: Int64) {
        guard now - lastOrbitFrame >= 140 else { return }
        let slot = Int((position / 5).rounded()) % 72
        let folder = record.dir.appendingPathComponent("orbit", isDirectory: true)
        let file = folder.appendingPathComponent("\(slot).jpg")
        guard !FileManager.default.fileExists(atPath: file.path) else { return }
        lastOrbitFrame = now
        let width = max(1, image.width * 640 / image.height)
        let reduced = image.resize(width, 640)
        guard let data = UIImage(cgImage: reduced).jpegData(compressionQuality: 0.72) else { return }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        } catch {
            // An optional preview frame must not interrupt inspection capture.
        }
    }

    private func walk(_ image: CGImage, _ now: Int64) throws {
        var f = FrameState()
        f.aspect = CGFloat(image.width) / CGFloat(image.height)
        let frame = image.resize(image.width * 1280 / image.height, 1280)
        f.boxes = try ml.vehicles(frame)
        f.ms = Int64(ProcessInfo.processInfo.systemUptime * 1000) - now
        func score(_ d: Detection) -> Double {
            InspectionSession.score(box: d.rect, conf: d.conf, isMoto: d.type == "Мотоцикл")
        }
        let biggest = f.boxes.max { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }
        f.main =
            session == nil ? biggest : (f.boxes.filter { score($0) > 0 }.max { score($0) < score($1) } ?? biggest)
        votes.removeAll { now - $0.0 > 2000 }
        if let d = f.main {
            lastSeen = now
            if now - lastOCR > 300 {
                lastOCR = now
                if let read = try ml.plates(frame, car: d.rect, file: "").first, let body = read.body,
                    let region = read.region, let plate = PlateParser.parse(body + region)
                {
                    reader.vote(plate, now: now)
                }
            }
            if session == nil && now - lastView > 400 {
                lastView = now
                let p = try ml.scores("view", frame.crop(d.rect, 0.04))
                votes.append((now, Dictionary(uniqueKeysWithValues: zip(try ml.names("view"), p))))
            }
        } else if session == nil && now - lastSeen > 1500 {
            reader.reset()
        }
        var heading: Double?
        if let m = motion.deviceMotion {
            let r = m.attitude.rotationMatrix
            let v = m.rotationRate
            if hypot(r.m31, r.m32) > 0.3 { heading = atan2(-r.m31, -r.m32) * 180 / Double.pi }
            speed = 0.8 * speed + 0.2 * sqrt(v.x * v.x + v.y * v.y + v.z * v.z) * 180 / Double.pi
        }
        let start = StartSide.resolve(votes.map { $0.1 })
        let recent = reader.recent(now: now)
        f.canBegin = start != nil && heading != nil && f.main != nil
        if session == nil, let start, let heading, f.main != nil {
            startCandidate = (start, heading, now)
            if requestStart { startWalk(side: start, heading: heading, now: now) }
        }
        f.hint =
            heading == nil
            ? "Держите телефон вертикально"
            : start.map { "Начальный ракурс • " + $0.title } ?? "Покажите автомобиль целиком, удерживайте ракурс"
        if let s = session {
            f.started = true
            if let heading {
                let pos = s.position(heading)
                let sector = Sector.of(pos)
                f.position = sector
                f.hint = "Наведите камеру на автомобиль"
                if let d = f.main {
                    let quality = score(d)
                    let take = speed < 40 && s.shouldCapture(sector: sector, score: quality, now: now)
                    var probs: [Double]?
                    var verdict = TargetLock.Verdict.unknown
                    if take || now - lastCheck > 700 {
                        lastCheck = now
                        probs = try ml.scores("make_model", frame.crop(d.rect, 0.03))
                        verdict = s.lock.check(probs: probs, recentPlate: recent, now: now)
                    }
                    f.warning = s.lock.warning
                    if f.warning || verdict == .other {
                        f.hint = "Другой автомобиль. Вернитесь к осматриваемому."
                    } else {
                        if s.plate == nil, verdict == .same || !s.lock.hasReference, let recent {
                            s.plate = recent
                            s.lock.lockPlate(recent)
                        }
                        if quality > 0 && s.vehicleType == nil { s.vehicleType = d.type }
                        if quality > 0 && speed < 40 {
                            captureOrbitFrame(frame, position: pos, now: now)
                        }
                        if take {
                            s.markCapturing(now: now)
                            let file = try persist(image, sector.id)
                            s.lock.addShot(probs: probs, now: now)
                            let old = s.record(
                                Shot(
                                    sector: sector, file: file, score: quality, conf: d.conf, box: d.rect,
                                    takenAt: now))
                            record.sectors = Sector.allCases.compactMap {
                                s.shots[$0].map { Side($0.sector, $0.file, $0.box) }
                            }
                            record.plate = s.plate
                            try record.save()
                            if let old {
                                try? FileManager.default.removeItem(at: record.dir.appendingPathComponent(old))
                            }
                            DispatchQueue.main.async {
                                UINotificationFeedbackGenerator().notificationOccurred(.success)
                            }
                        }
                        if s.complete && !attemptedAutomaticFinish {
                            f.taken = Array(s.shots.keys)
                            let completedFrame = f
                            DispatchQueue.main.async { self.status = completedFrame }
                            finishWalk()
                            return
                        }
                        if quality <= 0 {
                            f.hint =
                                d.rect.width * d.rect.height < 0.12
                                ? "Подойдите ближе" : "Держите автомобиль в центре"
                        } else if speed >= 40 {
                            f.hint = "Поворачивайте телефон медленнее"
                        } else {
                            f.hint = s.missing.contains(sector)
                                ? "Удерживайте ракурс"
                                : "Перейдите к любому неснятому ракурсу"
                        }
                    }
                }
            }
            f.taken = Array(s.shots.keys)
        }
        f.plate = (session?.plate ?? reader.current)?.text
        if f.warning && !warned {
            DispatchQueue.main.async { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
        }
        warned = f.warning
        let snapshot = f
        DispatchQueue.main.async { self.status = snapshot }
    }
}
