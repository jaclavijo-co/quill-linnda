import Foundation

/// One meeting recording: a timestamped folder holding two independent tracks
/// (mic = you, system = them) plus a meta.json written on clean stop. Tracks
/// are separate on purpose — whisper does better on clean single-source audio,
/// and two tracks give free two-party diarization.
final class RecordingSession {
    let dir: URL
    let startedAt = Date()

    private let mic = MicRecorder()
    private let system = SystemAudioRecorder()

    private static let folderFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy.MM.dd-HHmm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    /// Create the session folder under `root` (yyyy.MM.dd-HHmm, suffixed on
    /// collision) without starting capture yet.
    init(root: URL) throws {
        let base = Self.folderFormat.string(from: startedAt)
        var candidate = root.appendingPathComponent(base, isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = root.appendingPathComponent("\(base)-\(n)", isDirectory: true)
            n += 1
        }
        try FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: true)
        dir = candidate
    }

    /// Qué pasó con el micrófono: nil si arrancó bien.
    private(set) var micError: String?
    /// "predeterminado" o "ninguno".
    private(set) var micDevice = "predeterminado"
    private(set) var systemError: String?
    var micOK: Bool { micDevice != "ninguno" }
    var systemOK: Bool { systemError == nil }

    /// Segundos máximos para que arranque el micrófono antes de seguir sin él.
    private static let micStartTimeout: TimeInterval = 6
    private let micBox = MicStartResult()

    /// Arranca las dos pistas por separado. Antes, si el micrófono fallaba
    /// (p. ej. audífonos Bluetooth en modo llamada: error '!dev'), se tumbaba
    /// TODA la sesión y se perdía la llamada. Ahora, si el micrófono no
    /// arranca, se graba solo el audio de la llamada. Solo falla si no arranca
    /// ninguna de las dos pistas.
    ///
    /// El micrófono arranca fuera del hilo principal y con tiempo límite:
    /// AVAudioEngine.start() puede quedarse esperando a Core Audio para
    /// siempre (pasó al forzar el micrófono interno, 2-dic-2026) y eso
    /// congelaba la pluma entera. NO forzar el micrófono interno como
    /// respaldo: es justo lo que se colgaba.
    func start() throws {
        var sysFailure: Error?
        do {
            try system.start(writingTo: dir.appendingPathComponent("system.caf"))
        } catch {
            sysFailure = error
            systemError = "\(error)"
            FileHandle.standardError.write(Data("system: no arrancó el audio del sistema (\(error))\n".utf8))
        }

        let micURL = dir.appendingPathComponent("mic.caf")
        let done = DispatchSemaphore(value: 0)
        let box = micBox
        let mic = self.mic
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try mic.start(writingTo: micURL)
                // Arrancó tarde y la sesión ya terminó: apagarlo.
                if box.stopped { mic.stop() }
            } catch { box.error = error }
            done.signal()
        }
        if done.wait(timeout: .now() + Self.micStartTimeout) == .timedOut {
            micDevice = "ninguno"
            micError = "el micrófono no respondió en \(Int(Self.micStartTimeout)) s"
            FileHandle.standardError.write(Data("mic: no respondió en \(Int(Self.micStartTimeout)) s — grabo sin micrófono\n".utf8))
        } else if let error = box.error {
            micDevice = "ninguno"
            micError = "\(error)"
            try? FileManager.default.removeItem(at: micURL)
            FileHandle.standardError.write(Data("mic: no arrancó (\(error)) — grabo sin micrófono\n".utf8))
        }

        if let sysFailure, !micOK {
            throw sysFailure  // no arrancó nada
        }
    }

    /// Stop both tracks and write meta.json.
    func stop() {
        micBox.stopped = true
        mic.stop()
        system.stop()

        let ended = Date()
        let iso = ISO8601DateFormatter()

        // The tracks don't start on the same buffer; record how far each
        // lags the earliest so transcript timestamps share one clock.
        let micStart = mic.firstBufferAt ?? startedAt
        let systemStart = system.firstBufferAt ?? startedAt
        let earliest = min(micStart, systemStart)

        var files: [String: String] = [:]
        if micOK { files["mic"] = "mic.caf" }
        if systemOK { files["system"] = "system.caf" }
        var meta: [String: Any] = [
            "started": iso.string(from: startedAt),
            "ended": iso.string(from: ended),
            "duration_seconds": Int(ended.timeIntervalSince(startedAt)),
            "files": files,
            "mic_device": micDevice,
            "start_offset_ms": [
                "mic": Int(micStart.timeIntervalSince(earliest) * 1000),
                "system": Int(systemStart.timeIntervalSince(earliest) * 1000),
            ],
        ]
        if let micError { meta["mic_error"] = micError }
        if let systemError { meta["system_error"] = systemError }
        if let data = try? JSONSerialization.data(
            withJSONObject: meta,
            options: [.prettyPrinted, .sortedKeys]
        ) {
            try? data.write(to: dir.appendingPathComponent("meta.json"))
        }
    }
}

/// Resultado del arranque del micrófono en segundo plano.
private final class MicStartResult: @unchecked Sendable {
    var error: Error?
    var stopped = false
}
