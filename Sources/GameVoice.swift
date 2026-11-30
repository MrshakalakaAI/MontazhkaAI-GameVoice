import SwiftUI
import AVFoundation
import Vision
import UIKit

@main struct GameVoiceApp: App {
    var body: some Scene { WindowGroup { RootView().preferredColorScheme(.dark) } }
}

final class Engine: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVSpeechSynthesizerDelegate {
    let session = AVCaptureSession()
    let queue = DispatchQueue(label: "gamevoice.camera")
    let scan = DispatchQueue(label: "gamevoice.ocr")
    let request = VNRecognizeTextRequest()
    let synth = AVSpeechSynthesizer()
    let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("ru") }.sorted { $0.quality.rawValue > $1.quality.rawValue }
    @Published var status = "Подключение камеры"
    @Published var recognized = ""
    @Published var spoken = ""
    @Published var active = false
    @Published var male = ""
    @Published var female = ""
    @Published var other = ""
    @Published var speed = 0.48
    @Published var volume = 1.0
    @Published var russian = false
    private var configured = false
    private var enabled = false
    private var lastFrame = 0.0
    private var roi = CGRect(x: 0.05, y: 0.68, width: 0.9, height: 0.24)
    private var previous = ""
    private var lastKey = ""
    private var lastTime = 0.0
    private var pending: String?
    private var neuralBusy = false
    private var speechEpoch = UUID()
    override init() {
        super.init()
        synth.delegate = self
        male = voices.first(where: {$0.gender == .male})?.identifier ?? ""
        female = voices.first(where: {$0.gender == .female})?.identifier ?? ""
        other = male
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let langs = (try? request.supportedRecognitionLanguages()) ?? []
        if let ru = langs.first(where: {$0.hasPrefix("ru")}) {
            request.recognitionLanguages = [ru]
            russian = true
        }
    }
    func startCamera() {
        AVCaptureDevice.requestAccess(for: .video) { [weak self] allowed in
            guard let self else { return }
            guard allowed else { DispatchQueue.main.async { self.status = "Разреши камеру в настройках" }; return }
            self.queue.async {
                if !self.configured {
                    self.session.beginConfiguration()
                    self.session.sessionPreset = .hd1280x720
                    let output = AVCaptureVideoDataOutput()
                    guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                          let input = try? AVCaptureDeviceInput(device: device),
                          self.session.canAddInput(input), self.session.canAddOutput(output) else {
                        self.session.commitConfiguration()
                        DispatchQueue.main.async { self.status = "Камера недоступна" }; return
                    }
                    self.session.addInput(input)
                    self.session.addOutput(output)
                    output.alwaysDiscardsLateVideoFrames = true
                    output.setSampleBufferDelegate(self, queue: self.scan)
                    if let c = output.connection(with: .video), c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
                    self.session.commitConfiguration()
                    self.configured = true
                }
                if !self.session.isRunning { self.session.startRunning() }
                DispatchQueue.main.async { self.status = self.russian ? "Камера готова" : "Русский Vision OCR недоступен" }
            }
        }
    }
    func setROI(_ value: CGRect) { scan.async { self.roi = value } }
    func toggle() {
        active.toggle()
        let value = active
        scan.async { self.enabled = value }
        if !value { pending = nil; previous = ""; lastKey = ""; cancelSpeech() }
    }
    func stop() {
        if active { toggle() }
        cancelSpeech()
        queue.async { if self.session.isRunning { self.session.stopRunning() } }
    }
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = ProcessInfo.processInfo.systemUptime
        guard russian, enabled, now-lastFrame >= 0.35, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastFrame = now
        request.regionOfInterest = CGRect(x: roi.minX, y: 1-roi.maxY, width: roi.width, height: roi.height)
        do {
            try VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up).perform([request])
            let line = (request.results ?? []).sorted { $0.boundingBox.midY > $1.boundingBox.midY }
                .compactMap { $0.topCandidates(1).first }.filter { $0.confidence > 0.45 }.map { $0.string }.joined(separator: " ")
            DispatchQueue.main.async { self.recognized = line; self.receive(line) }
        } catch { DispatchQueue.main.async { self.status = error.localizedDescription } }
    }
    func receive(_ line: String) {
        guard active else { return }
        let key = line.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter {!$0.isEmpty}.joined(separator: " ")
        guard key.count > 2 else { previous = ""; return }
        guard previous == key else { previous = key; return }
        let now = ProcessInfo.processInfo.systemUptime
        guard lastKey != key || now-lastTime > 12 else { return }
        lastKey = key; lastTime = now
        if synth.isSpeaking || neuralBusy { pending = line } else { speak(line) }
    }
    func speak(_ line: String) {
        let parts = line.split(separator: ":", maxSplits: 1).map(String.init)
        let name = parts.count == 2 ? parts[0].lowercased() : ""
        let f = ["лусия","люсия","lucia"].contains(where: {name.contains($0)})
        let m = ["джейсон","джейсан","jason"].contains(where: {name.contains($0)})
        let text = (f || m) && parts.count == 2 ? parts[1].trimmingCharacters(in: .whitespaces) : line
        if NeuralSpeech.shared.enabled && NeuralSpeech.shared.ready {
            if neuralBusy || synth.isSpeaking { pending = line; return }
            neuralBusy = true
            let epoch = speechEpoch
            spoken = line
            NeuralSpeech.shared.speak(text, role: f ? "female" : m ? "male" : "other", volume: Float(volume)) { [weak self] success in
                guard let self, self.speechEpoch == epoch else { return }
                self.neuralBusy = false
                if success { self.nextSpeech() }
                else { self.speakSystem(line, text: text, voiceID: f ? self.female : m ? self.male : self.other) }
            }
            return
        }
        speakSystem(line, text: text, voiceID: f ? female : m ? male : other)
    }
    private func cancelSpeech() {
        speechEpoch = UUID()
        neuralBusy = false
        NeuralSpeech.shared.stop()
        synth.stopSpeaking(at: .immediate)
    }
    private func nextSpeech() {
        if active, let next = pending { pending = nil; speak(next) }
    }
    private func speakSystem(_ line: String, text: String, voiceID: String) {
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(identifier: voiceID) ?? AVSpeechSynthesisVoice(language: "ru-RU")
        u.rate = Float(speed); u.volume = Float(volume); u.pitchMultiplier = 1.0
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: [.mixWithOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        spoken = line; synth.speak(u)
    }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { self.nextSpeech() }
    }
}
struct Camera: UIViewRepresentable {
    let session: AVCaptureSession
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        override func layoutSubviews() {
            super.layoutSubviews()
            if let c = preview.connection, c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
        }
    }
    func makeUIView(context: Context) -> Surface {
        let v = Surface(); v.preview.session = session; v.preview.videoGravity = .resize; return v
    }
    func updateUIView(_ v: Surface, context: Context) {}
}
struct Home: View {
    @StateObject private var engine = Engine()
    @State private var roi = CGRect(x: 0.05, y: 0.68, width: 0.9, height: 0.24)
    @State private var settings = false
    @Environment(\.scenePhase) private var phase
    var body: some View {
        GeometryReader { outer in
            VStack(spacing: 10) {
                HStack {
                    VStack(alignment: .leading) {
                        Text("GAMEVOICE").font(.title2.bold())
                        Text("OFFLINE • 0.3").font(.caption.monospaced()).foregroundStyle(.mint)
                    }
                    Spacer()
                    Button { settings = true } label: { Image(systemName: "slider.horizontal.3").font(.title2) }
                }
                GeometryReader { g in
                    let w = g.size.width, h = g.size.height
                    ZStack {
                        Camera(session: engine.session)
                        Rectangle().stroke(.mint, style: StrokeStyle(lineWidth: 2, dash: [7,4]))
                            .frame(width: roi.width*w, height: roi.height*h)
                            .position(x: roi.midX*w, y: roi.midY*h)
                        Color.clear.contentShape(Rectangle()).gesture(DragGesture().onEnded { d in
                            let x = max(0,min(1,d.startLocation.x/w)), xx = max(0,min(1,d.location.x/w))
                            let y = max(0,min(1,d.startLocation.y/h)), yy = max(0,min(1,d.location.y/h))
                            if abs(x-xx)>0.05 && abs(y-yy)>0.05 {
                                roi = CGRect(x:min(x,xx),y:min(y,yy),width:abs(x-xx),height:abs(y-yy))
                                engine.setROI(roi)
                            }
                        })
                    }
                }.aspectRatio(9.0/16.0, contentMode: .fit).frame(maxHeight: outer.size.height*0.57).clipShape(RoundedRectangle(cornerRadius: 14))
                Text("Выдели субтитры пальцем по диагонали").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text(engine.status).font(.caption)
                    Spacer()
                    Button("Сброс") { roi = CGRect(x:0.05,y:0.68,width:0.9,height:0.24); engine.setROI(roi) }.font(.caption)
                }
                Text(engine.recognized.isEmpty ? "Ожидание текста…" : engine.recognized).font(.subheadline).lineLimit(2)
                Text(engine.spoken).font(.caption).foregroundStyle(.mint).lineLimit(2)
                Button { engine.toggle() } label: {
                    Text(engine.active ? "Остановить" : "Начать озвучку").font(.headline).frame(maxWidth:.infinity).padding()
                }.buttonStyle(.borderedProminent).tint(engine.active ? .red : .mint).disabled(!engine.russian)
                Spacer(minLength: 0)
            }.padding()
        }.onAppear { engine.startCamera(); engine.setROI(roi); UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { engine.stop(); UIApplication.shared.isIdleTimerDisabled = false }
        .onChange(of: phase) { _, new in
            if new == .active { engine.startCamera(); UIApplication.shared.isIdleTimerDisabled = true }
            else { engine.stop(); UIApplication.shared.isIdleTimerDisabled = false }
        }.sheet(isPresented: $settings) {
            NavigationStack {
                Form {
                    Section("Нейросеть") { NeuralControls() }
                    Section("Русские голоса") {
                        picker("Джейсон", $engine.male)
                        picker("Лусия", $engine.female)
                        picker("Остальные", $engine.other)
                        Text("Имена персонажей должны отображаться в субтитрах.")
                    }
                    Section("Звук") {
                        Text("Скорость"); Slider(value: $engine.speed, in: 0.3...0.65)
                        Text("Громкость"); Slider(value: $engine.volume, in: 0...1)
                        Button("Проверить голос") { engine.speak("Джейсон: Нам нужно убираться отсюда.") }
                    }
                }.navigationTitle("Настройки").toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { settings = false } } }
            }
        }
    }
    func picker(_ title: String, _ selection: Binding<String>) -> some View {
        Picker(title, selection: selection) {
            Text("Системный").tag("")
            ForEach(engine.voices, id: \.identifier) { v in Text(v.name).tag(v.identifier) }
        }
    }
}
