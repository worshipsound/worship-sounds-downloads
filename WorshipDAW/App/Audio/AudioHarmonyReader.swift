import Accelerate
import AVFoundation
import Foundation
import WorshipDAWCore

/// Escucha el audio grabado o importado para el asistente de ideas: qué notas suenan en cada compás
/// (para deducir los acordes de una guitarra o un piano grabados) y dónde caen los golpes (la rítmica).
/// Corre fuera del hilo principal y no cambia nada del proyecto.
enum AudioHarmonyReader {
    struct Result: Sendable {
        /// Peso de cada nota (12 valores, Do … Si) por compás.
        var chroma: [Int: [Double]] = [:]
        /// Momentos (segundos de la canción) en que hay un golpe.
        var onsets: [Double] = []
    }

    /// Frecuencia a la que se analiza (se reduce el audio para que sea rápido).
    static let analysisRate = 12_000.0
    static let fftSize = 4096
    static let hop = 2048

    static func read(project: Project, projectURL: URL) async -> Result {
        let audioDir = ProjectStore.audioDirectory(of: projectURL)
        let secondsPerBar = project.timeline.secondsPerBar
        // Pistas de audio que suenan (no la guía hablada ni las de envío).
        let jobs = project.tracks
            .filter { $0.role == .audio && !$0.isMuted }
            .flatMap { track in track.clips.map { (clip: $0, harmonic: track.family != .drums) } }
        return await Task.detached(priority: .userInitiated) {
            var result = Result()
            for job in jobs {
                let url = audioDir.appendingPathComponent(job.clip.fileName)
                guard let samples = monoSamples(url: url, offset: job.clip.offset, duration: job.clip.duration) else { continue }
                if job.harmonic {
                    for (time, chroma) in chromaFrames(samples) {
                        let bar = Int((job.clip.start + time) / secondsPerBar)
                        guard bar >= 0 else { continue }
                        var acc = result.chroma[bar] ?? Array(repeating: 0, count: 12)
                        for i in 0..<12 { acc[i] += chroma[i] }
                        result.chroma[bar] = acc
                    }
                }
                result.onsets += onsets(samples).map { job.clip.start + $0 }
            }
            return result
        }.value
    }

    /// El tramo del clip, en mono y a 12 kHz.
    static func monoSamples(url: URL, offset: TimeInterval, duration: TimeInterval) -> [Float]? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let rate = file.processingFormat.sampleRate
        let start = AVAudioFramePosition(max(0, offset) * rate)
        let total = min(AVAudioFramePosition(duration * rate), file.length - start)
        guard total > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65_536) else { return nil }
        let factor = max(1, Int((rate / analysisRate).rounded()))
        var out: [Float] = []
        out.reserveCapacity(Int(total) / factor + 1)
        file.framePosition = start
        var remaining = total
        var accumulator: Float = 0
        var count = 0
        while remaining > 0 {
            let want = AVAudioFrameCount(min(AVAudioFramePosition(buffer.frameCapacity), remaining))
            guard (try? file.read(into: buffer, frameCount: want)) != nil, buffer.frameLength > 0,
                  let data = buffer.floatChannelData else { break }
            let n = Int(buffer.frameLength), channels = Int(buffer.format.channelCount)
            for i in 0..<n {
                var v: Float = 0
                for c in 0..<channels { v += data[c][i] }
                accumulator += v / Float(channels)
                count += 1
                if count == factor {
                    out.append(accumulator / Float(factor))
                    accumulator = 0
                    count = 0
                }
            }
            remaining -= AVAudioFramePosition(n)
        }
        return out
    }

    /// Perfil de notas (12 valores) cada ~170 ms, entre ~65 Hz y ~2 kHz (donde están los acordes).
    static func chromaFrames(_ samples: [Float]) -> [(time: Double, chroma: [Double])] {
        let log2n = vDSP_Length(log2(Double(fftSize)))
        guard samples.count >= fftSize, let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return [] }
        defer { vDSP_destroy_fftsetup(setup) }
        var window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
        // Clase de altura de cada banda de frecuencia (o -1 fuera del rango útil).
        let binHz = analysisRate / Double(fftSize)
        let bins = (0..<fftSize / 2).map { k -> Int in
            let f = Double(k) * binHz
            guard f >= 65, f <= 2_000 else { return -1 }
            let midi = 69 + 12 * log2(f / 440)
            return ((Int(midi.rounded()) % 12) + 12) % 12
        }
        var frames: [(Double, [Double])] = []
        var real = [Float](repeating: 0, count: fftSize / 2)
        var imag = [Float](repeating: 0, count: fftSize / 2)
        var windowed = [Float](repeating: 0, count: fftSize)
        var magnitudes = [Float](repeating: 0, count: fftSize / 2)
        var start = 0
        while start + fftSize <= samples.count {
            samples.withUnsafeBufferPointer { src in
                vDSP_vmul(src.baseAddress! + start, 1, window, 1, &windowed, 1, vDSP_Length(fftSize))
            }
            real.withUnsafeMutableBufferPointer { r in
                imag.withUnsafeMutableBufferPointer { i in
                    var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                    windowed.withUnsafeBufferPointer { w in
                        w.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: fftSize / 2) {
                            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(fftSize / 2))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvabs(&split, 1, &magnitudes, 1, vDSP_Length(fftSize / 2))
                }
            }
            var chroma = [Double](repeating: 0, count: 12)
            for k in 1..<(fftSize / 2) where bins[k] >= 0 { chroma[bins[k]] += Double(magnitudes[k]) }
            frames.append((Double(start + fftSize / 2) / analysisRate, chroma))
            start += hop
        }
        return frames
    }

    /// Golpes: subidas bruscas de volumen (bloques de ~21 ms), separadas al menos 90 ms.
    static func onsets(_ samples: [Float]) -> [Double] {
        let block = 256
        guard samples.count > block * 4 else { return [] }
        var energies: [Float] = []
        var i = 0
        while i + block <= samples.count {
            var rms: Float = 0
            samples.withUnsafeBufferPointer { vDSP_rmsqv($0.baseAddress! + i, 1, &rms, vDSP_Length(block)) }
            energies.append(rms)
            i += block
        }
        let peak = energies.max() ?? 0
        guard peak > 0.01 else { return [] }
        var result: [Double] = []
        var average = energies[0]
        var lastOnset = -1.0
        for (k, e) in energies.enumerated() {
            let t = Double(k * block) / analysisRate
            if e > average * 1.8, e > peak * 0.15, t - lastOnset > 0.09 {
                result.append(t)
                lastOnset = t
            }
            average = average * 0.9 + e * 0.1
        }
        return result
    }
}
