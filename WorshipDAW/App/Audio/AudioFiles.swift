import AVFoundation
import Foundation
import WorshipDAWCore

enum AudioFileError: LocalizedError {
    case unreadable(String)
    case conversionFailed(String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let name): String(format: tr("No se pudo leer el archivo %@."), "\(name)")
        case .conversionFailed(let reason): String(format: tr("No se pudo convertir el audio: %@"), tr(reason))
        }
    }
}

/// Formato interno de trabajo: 48 kHz, estéreo, float32 no intercalado.
/// Todo el audio importado o grabado se convierte a este formato para que
/// los `AVAudioPlayerNode` puedan reproducir cualquier clip sin conversión.
enum AudioFormats {
    static func project(sampleRate: Double = 48_000) -> AVAudioFormat {
        AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
    }
}

enum AudioConverterService {

    /// Convierte cualquier archivo legible por Core Audio (wav, aiff, mp3, m4a, caf…)
    /// a un .caf en el formato del proyecto. Devuelve la duración en segundos.
    static func convert(source: URL, destination: URL, format: AVAudioFormat,
                        channelMap: [Int]? = nil) throws -> TimeInterval {
        let input: AVAudioFile
        do {
            input = try AVAudioFile(forReading: source)
        } catch {
            throw AudioFileError.unreadable(source.lastPathComponent)
        }
        let inFormat = input.processingFormat
        guard let converter = AVAudioConverter(from: inFormat, to: format) else {
            throw AudioFileError.conversionFailed("formato no soportado")
        }
        if let channelMap {
            // Extraer canales concretos de una grabación multicanal (entrada de la pista).
            let maxChannel = Int(inFormat.channelCount) - 1
            converter.channelMap = channelMap.map { NSNumber(value: min($0, maxChannel)) }
        } else if inFormat.channelCount == 1 && format.channelCount == 2 {
            // Mono → estéreo: duplicar el canal en ambos lados.
            converter.channelMap = [0, 0]
        } else if inFormat.channelCount > 2 && format.channelCount == 2 {
            converter.channelMap = [0, 1]
        }
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue

        let output = try AVAudioFile(forWriting: destination, settings: format.settings,
                                     commonFormat: .pcmFormatFloat32, interleaved: false)

        let chunk: AVAudioFrameCount = 16_384
        guard let inBuffer = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: chunk) else {
            throw AudioFileError.conversionFailed("sin memoria")
        }
        let ratio = format.sampleRate / inFormat.sampleRate
        let outCapacity = AVAudioFrameCount(Double(chunk) * ratio) + 4096
        var reachedEnd = false
        // Cuadros escritos: `output.length` no cuenta lo que el archivo todavía tiene en memoria sin guardar
        // (antes se perdían los últimos ~75 ms de cada audio importado o grabado).
        var written: AVAudioFramePosition = 0

        while true {
            guard let outBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: outCapacity) else {
                throw AudioFileError.conversionFailed("sin memoria")
            }
            var conversionError: NSError?
            let status = converter.convert(to: outBuffer, error: &conversionError) { _, inputStatus in
                if reachedEnd {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                do {
                    try input.read(into: inBuffer, frameCount: chunk)
                } catch {
                    reachedEnd = true
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                if inBuffer.frameLength == 0 {
                    reachedEnd = true
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                inputStatus.pointee = .haveData
                return inBuffer
            }
            if status == .error {
                throw AudioFileError.conversionFailed(conversionError?.localizedDescription ?? "error desconocido")
            }
            if outBuffer.frameLength > 0 {
                try output.write(from: outBuffer)
                written += AVAudioFramePosition(outBuffer.frameLength)
            }
            if status == .endOfStream { break }
            if status == .inputRanDry && reachedEnd { break }
        }
        return Double(max(written, output.length)) / format.sampleRate
    }
}

/// Picos de forma de onda precalculados (un valor máximo absoluto cada `framesPerPeak` frames).
struct WaveformPeaks: Sendable {
    static let framesPerPeak = 512

    let peaks: [Float]
    let sampleRate: Double

    var peaksPerSecond: Double { sampleRate / Double(Self.framesPerPeak) }

    static func compute(from url: URL) throws -> WaveformPeaks {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let chunk: AVAudioFrameCount = AVAudioFrameCount(framesPerPeak * 64)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else {
            return WaveformPeaks(peaks: [], sampleRate: format.sampleRate)
        }
        var peaks: [Float] = []
        peaks.reserveCapacity(Int(file.length) / framesPerPeak + 1)
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: chunk)
            let frames = Int(buffer.frameLength)
            if frames == 0 { break }
            guard let channels = buffer.floatChannelData else { break }
            var i = 0
            while i < frames {
                let end = min(i + framesPerPeak, frames)
                var peak: Float = 0
                for c in 0..<Int(format.channelCount) {
                    let data = channels[c]
                    for f in i..<end {
                        let v = abs(data[f])
                        if v > peak { peak = v }
                    }
                }
                peaks.append(min(1, peak))
                i = end
            }
        }
        return WaveformPeaks(peaks: peaks, sampleRate: format.sampleRate)
    }

    func write(to url: URL) throws {
        let data = peaks.withUnsafeBufferPointer { Data(buffer: $0) }
        try data.write(to: url, options: .atomic)
    }

    static func read(from url: URL, sampleRate: Double) throws -> WaveformPeaks {
        let data = try Data(contentsOf: url)
        let count = data.count / MemoryLayout<Float>.size
        let peaks = data.withUnsafeBytes { raw in
            Array(raw.bindMemory(to: Float.self).prefix(count))
        }
        return WaveformPeaks(peaks: peaks, sampleRate: sampleRate)
    }

    /// Valor máximo en el rango de tiempo [from, to) del archivo fuente.
    func peak(from: TimeInterval, to: TimeInterval) -> Float {
        guard !peaks.isEmpty else { return 0 }
        let a = max(0, Int(from * peaksPerSecond))
        let b = min(peaks.count, max(a + 1, Int(to * peaksPerSecond)))
        guard a < b else { return 0 }
        var m: Float = 0
        for i in a..<b where peaks[i] > m { m = peaks[i] }
        return m
    }
}

/// Caché en memoria + disco de formas de onda por archivo.
@MainActor
final class WaveformCache {
    private var cache: [String: WaveformPeaks] = [:]
    private var loading: Set<String> = []
    var onLoaded: (() -> Void)?

    func peaks(for fileName: String, projectURL: URL, sampleRate: Double) -> WaveformPeaks? {
        if let cached = cache[fileName] { return cached }
        guard !loading.contains(fileName) else { return nil }
        loading.insert(fileName)
        let audioURL = ProjectStore.audioDirectory(of: projectURL).appendingPathComponent(fileName)
        let peaksURL = ProjectStore.peaksDirectory(of: projectURL).appendingPathComponent(fileName + ".peaks")
        Task.detached(priority: .utility) {
            let result: WaveformPeaks?
            if let stored = try? WaveformPeaks.read(from: peaksURL, sampleRate: sampleRate), !stored.peaks.isEmpty {
                result = stored
            } else if let computed = try? WaveformPeaks.compute(from: audioURL) {
                try? computed.write(to: peaksURL)
                result = computed
            } else {
                result = nil
            }
            await MainActor.run {
                self.loading.remove(fileName)
                if let result {
                    self.cache[fileName] = result
                    self.onLoaded?()
                }
            }
        }
        return nil
    }

    func store(_ peaks: WaveformPeaks, for fileName: String) {
        cache[fileName] = peaks
    }

    func clear() {
        cache.removeAll()
        loading.removeAll()
    }
}

/// Estira (o comprime) un audio en el tiempo sin cambiar la afinación, para que siga un tempo nuevo.
/// Render sin conexión con el estirador de Apple (AVAudioUnitTimePitch); no toca la placa de sonido.
enum TempoStretcher {
    /// `stretch` = duración nueva ÷ duración original (2 = el doble de largo, a la mitad del tempo).
    static func render(source: URL, destination: URL, stretch: Double) throws {
        let file = try AVAudioFile(forReading: source)
        let format = file.processingFormat
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let timePitch = AVAudioUnitTimePitch()
        timePitch.rate = Float(max(1.0 / 32, min(32, 1 / stretch)))
        timePitch.overlap = 16                       // mejor calidad (más análisis por bloque)
        engine.attach(player)
        engine.attach(timePitch)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        engine.connect(player, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)
        try engine.start()
        defer { engine.stop() }
        player.scheduleFile(file, at: nil)
        player.play()

        let total = AVAudioFramePosition((Double(file.length) * stretch).rounded())
        let skip = AVAudioFramePosition((timePitch.auAudioUnit.latency * format.sampleRate).rounded())
        try? FileManager.default.removeItem(at: destination)
        let output = try AVAudioFile(forWriting: destination, settings: format.settings,
                                     commonFormat: .pcmFormatFloat32, interleaved: format.isInterleaved)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096) else {
            throw EngineError.exportFailed("sin memoria")
        }
        var rendered: AVAudioFramePosition = 0
        var written: AVAudioFramePosition = 0
        while written < total {
            let status = try engine.renderOffline(4096, to: buffer)
            guard status == .success else {
                if status == .error { throw EngineError.exportFailed("error al estirar el audio") }
                continue
            }
            // Descartar el retardo del estirador (si lo tiene) y escribir solo hasta el largo pedido.
            let frames = AVAudioFramePosition(buffer.frameLength)
            let from = max(0, skip - rendered)
            rendered += frames
            guard from < frames else { continue }
            let count = min(frames - from, total - written)
            if from == 0 && count == frames {
                try output.write(from: buffer)
            } else if let slice = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: AVAudioFrameCount(count)),
                      let src = buffer.floatChannelData, let dst = slice.floatChannelData {
                slice.frameLength = AVAudioFrameCount(count)
                for c in 0..<Int(buffer.format.channelCount) {
                    dst[c].update(from: src[c] + Int(from), count: Int(count))
                }
                try output.write(from: slice)
            }
            written += count
        }
    }
}

/// Crea la versión procesada de un clip a partir de su archivo original: canales (mono, solo izquierdo,
/// ensanchar…), reversa y estiramiento al tempo, en ese orden. Sin conexión: no toca la placa de sonido.
enum ClipRenderer {
    static func render(source: URL, destination: URL, job: AudioRenderJob) throws {
        enum Step { case channels(ClipChannelMode), reverse, stretch(Double) }
        var steps: [Step] = []
        if job.channelMode != .normal { steps.append(.channels(job.channelMode)) }
        if job.reversed { steps.append(.reverse) }
        if abs(job.stretch - 1) >= 1e-4 { steps.append(.stretch(job.stretch)) }

        let fm = FileManager.default
        var temporary: [URL] = []
        defer { for url in temporary { try? fm.removeItem(at: url) } }
        var current = source
        for (index, step) in steps.enumerated() {
            let output: URL
            if index == steps.count - 1 {
                output = destination
            } else {
                output = destination.deletingLastPathComponent()
                    .appendingPathComponent(".procesando-\(UUID().uuidString).caf")
                temporary.append(output)
            }
            try? fm.removeItem(at: output)
            switch step {
            case .channels(let mode): try applyChannels(source: current, destination: output, mode: mode)
            case .reverse: try reverse(source: current, destination: output)
            case .stretch(let stretch): try TempoStretcher.render(source: current, destination: output, stretch: stretch)
            }
            current = output
        }
        if steps.isEmpty, source != destination {
            try? fm.removeItem(at: destination)
            try fm.copyItem(at: source, to: destination)
        }
    }

    private static let chunk: AVAudioFrameCount = 65_536

    private static func stereoFormat(of file: AVAudioFile) -> AVAudioFormat {
        AVAudioFormat(standardFormatWithSampleRate: file.processingFormat.sampleRate, channels: 2)!
    }

    private static func makeBuffers(input: AVAudioFile) throws -> (AVAudioPCMBuffer, AVAudioPCMBuffer, AVAudioFormat) {
        let outFormat = stereoFormat(of: input)
        guard let inBuffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: chunk),
              let outBuffer = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: chunk) else {
            throw AudioFileError.conversionFailed("sin memoria")
        }
        return (inBuffer, outBuffer, outFormat)
    }

    /// Mono, solo un canal, intercambiar o ensanchar (de mono a estéreo con un pequeño retardo en el derecho).
    static func applyChannels(source: URL, destination: URL, mode: ClipChannelMode) throws {
        let input = try AVAudioFile(forReading: source)
        let (inBuffer, outBuffer, outFormat) = try makeBuffers(input: input)
        let output = try AVAudioFile(forWriting: destination, settings: outFormat.settings,
                                     commonFormat: .pcmFormatFloat32, interleaved: false)
        let channels = Int(input.processingFormat.channelCount)
        // Ensanchar: el derecho llega 12 ms después (efecto Haas), suena abierto sin cambiar el tono.
        let delay = max(1, Int(input.processingFormat.sampleRate * 0.012))
        var history = [Float](repeating: 0, count: delay)
        var historyIndex = 0
        while input.framePosition < input.length {
            try input.read(into: inBuffer, frameCount: chunk)
            let n = Int(inBuffer.frameLength)
            guard n > 0, let src = inBuffer.floatChannelData, let dst = outBuffer.floatChannelData else { break }
            let l = src[0], r = src[min(1, channels - 1)]
            let outL = dst[0], outR = dst[1]
            for i in 0..<n {
                switch mode {
                case .normal:
                    outL[i] = l[i]; outR[i] = r[i]
                case .mono:
                    let m = (l[i] + r[i]) * 0.5
                    outL[i] = m; outR[i] = m
                case .left:
                    outL[i] = l[i]; outR[i] = l[i]
                case .right:
                    outL[i] = r[i]; outR[i] = r[i]
                case .swap:
                    outL[i] = r[i]; outR[i] = l[i]
                case .wide:
                    let m = channels > 1 ? (l[i] + r[i]) * 0.5 : l[i]
                    outL[i] = m
                    outR[i] = history[historyIndex]
                    history[historyIndex] = m
                    historyIndex = (historyIndex + 1) % delay
                }
            }
            outBuffer.frameLength = AVAudioFrameCount(n)
            try output.write(from: outBuffer)
        }
    }

    /// El audio al revés (se lee el archivo desde el final, por bloques).
    static func reverse(source: URL, destination: URL) throws {
        let input = try AVAudioFile(forReading: source)
        let (inBuffer, outBuffer, outFormat) = try makeBuffers(input: input)
        let output = try AVAudioFile(forWriting: destination, settings: outFormat.settings,
                                     commonFormat: .pcmFormatFloat32, interleaved: false)
        let channels = Int(input.processingFormat.channelCount)
        var end = input.length
        while end > 0 {
            let start = max(0, end - AVAudioFramePosition(chunk))
            input.framePosition = start
            try input.read(into: inBuffer, frameCount: AVAudioFrameCount(end - start))
            let n = Int(inBuffer.frameLength)
            guard n > 0, let src = inBuffer.floatChannelData, let dst = outBuffer.floatChannelData else { break }
            for c in 0..<2 {
                let from = src[min(c, channels - 1)], to = dst[c]
                for i in 0..<n { to[i] = from[n - 1 - i] }
            }
            outBuffer.frameLength = AVAudioFrameCount(n)
            try output.write(from: outBuffer)
            end = start
        }
    }
}

/// Pasa un tramo de audio por una cadena de plugins (instancias nuevas con el estado actual de los de la pista)
/// y lo guarda como archivo nuevo, del mismo largo. Render sin conexión: no se oye ni toca la placa de sonido.
enum TrackFXRenderer {
    @MainActor
    static func render(source: URL, offset: TimeInterval, duration: TimeInterval, plugins: [PluginRef],
                       destination: URL, sampleRate: Double) async throws {
        // Los plugins se crean en el hilo principal (algunos lo exigen); el render va en segundo plano.
        var units: [AVAudioUnit] = []
        for ref in plugins {
            var fresh = ref
            fresh.isBypassed = false
            units.append(try await PluginCatalog.instantiate(fresh))
        }
        let box = UnitsBox(units: units)
        try await Task.detached(priority: .userInitiated) {
            try renderChain(source: source, offset: offset, duration: duration, units: box.units,
                            destination: destination, sampleRate: sampleRate)
        }.value
    }

    private final class UnitsBox: @unchecked Sendable {
        let units: [AVAudioUnit]
        init(units: [AVAudioUnit]) { self.units = units }
    }

    private static func renderChain(source: URL, offset: TimeInterval, duration: TimeInterval, units: [AVAudioUnit],
                                    destination: URL, sampleRate: Double) throws {
        let file = try AVAudioFile(forReading: source)
        let format = AudioFormats.project(sampleRate: file.processingFormat.sampleRate)
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        for unit in units { engine.attach(unit) }
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        var previous: AVAudioNode = player
        for unit in units {
            engine.connect(previous, to: unit, format: format)
            previous = unit
        }
        engine.connect(previous, to: engine.mainMixerNode, format: format)
        try engine.start()
        defer { engine.stop() }

        let rate = format.sampleRate
        let startFrame = AVAudioFramePosition((offset * rate).rounded())
        let total = min(AVAudioFramePosition((duration * rate).rounded()), file.length - startFrame)
        guard total > 0 else { throw AudioFileError.conversionFailed("el clip está vacío") }
        player.scheduleSegment(file, startingFrame: startFrame, frameCount: AVAudioFrameCount(total), at: nil)
        player.play()

        // Latencia de los plugins: se descarta el comienzo para que el audio no quede corrido.
        let latency = units.reduce(0.0) { $0 + $1.auAudioUnit.latency }
        let skip = AVAudioFramePosition((latency * rate).rounded())
        try? FileManager.default.removeItem(at: destination)
        let output = try AVAudioFile(forWriting: destination, settings: format.settings,
                                     commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096) else {
            throw AudioFileError.conversionFailed("sin memoria")
        }
        var rendered: AVAudioFramePosition = 0
        var written: AVAudioFramePosition = 0
        while written < total {
            let status = try engine.renderOffline(4096, to: buffer)
            guard status == .success else {
                if status == .error { throw AudioFileError.conversionFailed("error al aplicar los efectos") }
                continue
            }
            let frames = AVAudioFramePosition(buffer.frameLength)
            let from = max(0, skip - rendered)
            rendered += frames
            guard from < frames else { continue }
            let count = min(frames - from, total - written)
            if from == 0 && count == frames {
                try output.write(from: buffer)
            } else if let slice = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: AVAudioFrameCount(count)),
                      let src = buffer.floatChannelData, let dst = slice.floatChannelData {
                slice.frameLength = AVAudioFrameCount(count)
                for c in 0..<Int(buffer.format.channelCount) {
                    dst[c].update(from: src[c] + Int(from), count: Int(count))
                }
                try output.write(from: slice)
            }
            written += count
        }
    }
}
