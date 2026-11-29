import SwiftUI
import ScreenCaptureKit
import AVFoundation
import Vision
import ImageIO

// Experimental local-only capture. No frames are saved or transmitted.
struct RootView: View {
    @State private var mode = 0
    var body: some View {
        VStack(spacing: 0) {
            Picker("Режим", selection: $mode) {
                Text("Камера").tag(0)
                Text("Remote Play").tag(1)
            }.pickerStyle(.segmented).padding()
            if mode == 0 { Home() } else { RemoteHome() }
        }
    }
}

final class RemoteEngine: NSObject, ObservableObject, SCContentSharingPickerObserver, SCStreamOutput, SCStreamDelegate {
    @Published var status = "Выбери захват всего экрана"
    @Published var running = false
    @Published var recognized = ""
    @Published var bottom = 0.06
    @Published var height = 0.25
    @Published var frames = 0
    let speech = Engine()
    private var stream: SCStream?
    private let picker = SCContentSharingPicker.shared
    private let queue = DispatchQueue(label: "gamevoice.screen.ocr", qos: .userInitiated)
    private let request = VNRecognizeTextRequest()
    private var roi = CGRect(x: 0.10, y: 0.06, width: 0.80, height: 0.25)
    private var lastFrame = 0.0
    private var observing = false
    private var wanted = false
    private var generation = 0
    override init() {
        super.init()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        if let ru = (try? request.supportedRecognitionLanguages())?.first(where: { $0.hasPrefix("ru") }) {
            request.recognitionLanguages = [ru]
        }
    }
    func select() {
        guard speech.russian else { status = "Русский OCR недоступен"; return }
        wanted = true
        var config = SCContentSharingPickerConfiguration()
        config.showsMicrophoneControl = false
        picker.defaultConfiguration = config
        if !observing { picker.add(self); observing = true }
        picker.isActive = true
        status = "Подтверди захват всего экрана"
        picker.present()
    }
    func updateROI() {
        let rect = CGRect(x: 0.10, y: bottom, width: 0.80, height: min(height, 0.95-bottom))
        queue.async { self.roi = rect }
    }
    func stop() {
        wanted = false
        generation += 1
        running = false
        if speech.active { speech.toggle() }
        if let old = stream {
            stream = nil
            Task { try? await old.stopCapture() }
        }
        if observing { picker.remove(self); observing = false }
        picker.isActive = false
        status = "Захват остановлен"
    }
    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        DispatchQueue.main.async { if !self.running { self.wanted = false; self.status = "Захват отменён" } }
    }
    func contentSharingPickerStartDidFailWithError(_ error: Error) {
        DispatchQueue.main.async { self.status = "Ошибка выбора: " + error.localizedDescription }
    }
    func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        DispatchQueue.main.async {
            guard self.wanted else { return }
            Task { @MainActor in await self.start(filter) }
        }
    }
    @MainActor private func start(_ filter: SCContentFilter) async {
        generation += 1
        let ticket = generation
        if let old = stream {
            stream = nil
            try? await old.stopCapture()
        }
        guard wanted, ticket == generation else { return }
        do {
            let config = SCStreamConfiguration()
            config.minimumFrameInterval = CMTime(value: 1, timescale: 4)
            config.queueDepth = 3
            let newStream = SCStream(filter: filter, configuration: config, delegate: self)
            try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            stream = newStream
            if !speech.active { speech.toggle() }
            try await newStream.startCapture()
            guard wanted, ticket == generation else { try? await newStream.stopCapture(); return }
            frames = 0
            running = true
            status = "Захват активен. Открой Remote Play."
        } catch {
            guard ticket == generation else { return }
            stop()
            status = "Ошибка захвата: " + error.localizedDescription
        }
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async {
            guard self.stream === stream else { return }
            self.stop()
            self.status = "Захват завершён: " + error.localizedDescription
        }
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let pixel = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now-lastFrame >= 0.30 else { return }
        lastFrame = now
        var orientation = CGImagePropertyOrientation.up
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let raw = attachments.first?[.videoOrientation] as? NSNumber,
           let value = CGImagePropertyOrientation(rawValue: raw.uint32Value) {
            orientation = value
        }
        let rotated = [.left, .right, .leftMirrored, .rightMirrored].contains(orientation)
        let w = rotated ? CVPixelBufferGetHeight(pixel) : CVPixelBufferGetWidth(pixel)
        let h = rotated ? CVPixelBufferGetWidth(pixel) : CVPixelBufferGetHeight(pixel)
        // Only scan landscape gameplay; skip app UI while portrait.
        guard w > h else { return }
        request.regionOfInterest = roi
        do {
            try VNImageRequestHandler(cvPixelBuffer: pixel, orientation: orientation).perform([request])
            let line = (request.results ?? []).sorted { $0.boundingBox.midY > $1.boundingBox.midY }
                .compactMap { $0.topCandidates(1).first }
                .filter { $0.confidence >= 0.50 }
                .map { $0.string }.joined(separator: " ")
            let isRussian = line.range(of: "[А-Яа-яЁё]", options: .regularExpression) != nil
            DispatchQueue.main.async {
                guard self.stream === stream, self.running else { return }
                self.frames += 1
                self.recognized = isRussian ? line : ""
                self.speech.receive(self.recognized)
            }
        } catch {
            DispatchQueue.main.async { self.status = "Ошибка OCR: " + error.localizedDescription }
        }
    }
}

struct RemoteHome: View {
    @StateObject private var remote = RemoteEngine()
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("REMOTE PLAY").font(.title.bold())
                Text("ЭКСПЕРИМЕНТ • iOS 27+").font(.caption.monospaced()).foregroundStyle(.mint)
                Text("Нажми «Захват экрана», выбери весь экран в системном меню, затем открой PS Remote Play в горизонтальном положении. В игре включи русские субтитры.")
                    .font(.subheadline)
                Text(remote.status).foregroundStyle(.mint)
                Button {
                    if remote.running { remote.stop() } else { remote.select() }
                } label: {
                    Label(remote.running ? "Остановить" : "Захват экрана", systemImage: remote.running ? "stop.fill" : "rectangle.on.rectangle")
                        .frame(maxWidth: .infinity).padding(10)
                }.buttonStyle(.borderedProminent).tint(remote.running ? .red : .mint)
                Button("Сбросить захват") { remote.stop() }.font(.caption)
                GroupBox("Область субтитров") {
                    VStack(alignment: .leading) {
                        Text("Отступ снизу: \(Int(remote.bottom*100))%")
                        Slider(value: $remote.bottom, in: 0...0.40).onChange(of: remote.bottom) { _,_ in remote.updateROI() }
                        Text("Высота: \(Int(remote.height*100))%")
                        Slider(value: $remote.height, in: 0.10...0.45).onChange(of: remote.height) { _,_ in remote.updateROI() }
                        GeometryReader { g in
                            ZStack(alignment: .bottom) {
                                RoundedRectangle(cornerRadius: 8).fill(Color.gray.opacity(0.25))
                                Rectangle().stroke(.mint, lineWidth: 2)
                                    .frame(width: g.size.width*0.80, height: g.size.height*remote.height)
                                    .padding(.bottom, g.size.height*remote.bottom)
                            }
                        }.aspectRatio(16.0/9.0, contentMode: .fit)
                    }
                }
                VoiceControls(engine: remote.speech)
                Text("Обработано кадров: \(remote.frames)").font(.caption)
                Text(remote.recognized.isEmpty ? "Ожидание субтитров…" : remote.recognized).font(.subheadline)
                Text("Кадры обрабатываются на устройстве, не сохраняются и не отправляются. Если игра запрещает захват или фоновой звук, режим может не работать.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding()
        }.onDisappear { remote.stop() }
    }
}
struct VoiceControls: View {
    @ObservedObject var engine: Engine
    var body: some View {
        GroupBox("Озвучка") {
            VStack(alignment: .leading) {
                voice("Джейсон", $engine.male)
                voice("Лусия", $engine.female)
                voice("Остальные", $engine.other)
                Text("Скорость"); Slider(value: $engine.speed, in: 0.3...0.65)
                Text("Громкость"); Slider(value: $engine.volume, in: 0...1)
                Button("Проверить голос") { engine.speak("Привет. Проверяем русскую озвучку.") }
                Text("Улучшенные голоса нужно загрузить в настройках iOS. Это пока системный синтез, не отдельная нейросеть.").font(.caption)
            }
        }
    }
    func voice(_ label: String, _ selection: Binding<String>) -> some View {
        Picker(label, selection: selection) {
            Text("Системный").tag("")
            ForEach(engine.voices, id: \.identifier) { v in
                Text(v.name + (v.quality == .premium ? " • Premium" : v.quality == .enhanced ? " • Enhanced" : "")).tag(v.identifier)
            }
        }
    }
}
