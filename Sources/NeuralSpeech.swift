import SwiftUI
import AVFoundation
import Supertonic

// One model shared by both capture modes; all UI and playback state on the main queue.
final class NeuralSpeech: ObservableObject {
    static let shared = NeuralSpeech()
    @Published var enabled = false
    @Published var ready = false
    @Published var loading = false
    @Published var status = "Модель ещё не загружена"
    @Published var progress = 0.0
    @Published var male = "M1"
    @Published var female = "F1"
    @Published var other = "M2"
    @Published var quality = "Быстро"
    @Published var speed = 1.05
    private var model: Supertonic?
    private var downloadTask: Task<Void, Never>?
    private var playbackTask: Task<Void, Never>?
    private var player: AVAudioPlayer?
    private var token = UUID()
    private init() {}

    func load() {
        guard !loading, !ready else { return }
        loading = true
        progress = 0
        status = "Загрузка модели (около 400 МБ)"
        downloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.loading = false; self.downloadTask = nil }
            do {
                let assets = try await ModelAssets.download { p in
                    let fraction = Double(p.downloadedBytes) / max(1, Double(p.totalBytes))
                    DispatchQueue.main.async { [weak self] in
                        self?.progress = min(1, max(0, fraction))
                    }
                }
                try Task.checkCancellation()
                self.status = "Инициализация модели…"
                self.model = try Supertonic(assets: assets)
                self.ready = true
                self.enabled = true
                self.progress = 1
                self.status = "Supertonic 3 готов • офлайн"
            } catch is CancellationError {
                self.status = "Загрузка отменена"
            } catch {
                self.status = "Ошибка загрузки: " + error.localizedDescription
            }
        }
    }
    func cancelDownload() { downloadTask?.cancel() }

    func stop() {
        token = UUID()
        playbackTask?.cancel()
        playbackTask = nil
        player?.stop()
        player = nil
    }
    func speak(_ text: String, role: String, volume: Float, completion: @escaping (Bool) -> Void) {
        guard let model, enabled, ready else { completion(false); return }
        stop()
        let id = UUID()
        token = id
        let name = role == "female" ? female : role == "male" ? male : other
        let voice: Voice
        switch name {
        case "M1": voice = .male1
        case "M2": voice = .male2
        case "M3": voice = .male3
        case "M4": voice = .male4
        case "M5": voice = .male5
        case "F2": voice = .female2
        case "F3": voice = .female3
        case "F4": voice = .female4
        case "F5": voice = .female5
        default: voice = .female1
        }
        let options = SynthesisOptions(quality: quality == "Качество" ? .balanced : .fast, speed: Float(speed))
        playbackTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var file: URL?
            defer { if let file { try? FileManager.default.removeItem(at: file) } }
            do {
                let audio = try await model.synthesize(text, in: .russian, with: voice, options: options)
                try Task.checkCancellation()
                guard self.token == id else { return }
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("gamevoice-" + id.uuidString + ".wav")
                file = url
                try audio.write(to: url)
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .spokenAudio, options: [.mixWithOthers])
                try session.setActive(true)
                let p = try AVAudioPlayer(contentsOf: url)
                p.volume = volume
                self.player = p
                guard p.play() else { throw NSError(domain: "GameVoice", code: 1) }
                while p.isPlaying {
                    try await Task.sleep(nanoseconds: 50_000_000)
                    guard self.token == id else { return }
                }
                guard self.token == id else { return }
                self.player = nil
                self.playbackTask = nil
                completion(true)
            } catch {
                guard self.token == id else { return }
                self.player = nil
                self.playbackTask = nil
                self.status = "Ошибка озвучки: " + error.localizedDescription
                completion(false)
            }
        }
    }
}

struct NeuralControls: View {
    @ObservedObject private var neural = NeuralSpeech.shared
    private let voices = ["M1","M2","M3","M4","M5","F1","F2","F3","F4","F5"]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Supertonic 3 • нейроголоса").font(.headline)
            Text(neural.status).font(.caption)
            if neural.loading {
                ProgressView(value: neural.progress)
                Button("Отменить загрузку") { neural.cancelDownload() }
            } else if !neural.ready {
                Button("Загрузить модель / открыть кеш (~400 МБ)") { neural.load() }
                Text("Нужен интернет только для загрузки. Лицензия модели OpenRAIL-M.").font(.caption)
            }
            Toggle("Нейросетевая озвучка", isOn: $neural.enabled).disabled(!neural.ready)
            Picker("Джейсон", selection: $neural.male) { ForEach(voices, id: \.self) { Text($0).tag($0) } }
            Picker("Лусия", selection: $neural.female) { ForEach(voices, id: \.self) { Text($0).tag($0) } }
            Picker("Остальные", selection: $neural.other) { ForEach(voices, id: \.self) { Text($0).tag($0) } }
            Picker("Синтез", selection: $neural.quality) { Text("Быстро").tag("Быстро"); Text("Качество").tag("Качество") }
            Text("Скорость: " + String(format: "%.2f", neural.speed))
            Slider(value: $neural.speed, in: 0.8...1.5)
        }
    }
}
