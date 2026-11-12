import Foundation

public extension Project {
    /// Cambia el tempo.
    ///
    /// Con `adjustTracks` todo queda en el mismo compás y tiempo: notas MIDI, ítems, secciones, marcadores,
    /// la selección de tiempo y los clips de audio (que se marcan para estirarse al nuevo tempo).
    /// Sin `adjustTracks` solo cambian el BPM y la grilla; las pistas quedan donde están.
    mutating func setTempo(_ newBPM: Double, adjustTracks: Bool) {
        let target = min(300, max(20, newBPM))
        guard abs(target - bpm) > 1e-9 else { return }
        let factor = bpm / target          // segundos nuevos = segundos viejos × factor
        bpm = target
        guard adjustTracks else { return }
        for i in sections.indices {
            sections[i].start *= factor
            sections[i].length *= factor
        }
        for i in markers.indices { markers[i].time *= factor }
        loop.start *= factor
        loop.end *= factor
        for t in tracks.indices {
            tracks[t].volumeEnvelope.scaleTimes(by: factor)
            for c in tracks[t].clips.indices {
                var clip = tracks[t].clips[c]
                if clip.sourceFileName == nil { clip.sourceFileName = clip.fileName }
                clip.start *= factor
                clip.offset *= factor
                clip.duration *= factor
                clip.sourceDuration *= factor
                clip.stretch *= factor
                tracks[t].clips[c] = clip
            }
            for m in tracks[t].midiClips.indices {
                tracks[t].midiClips[m].start *= factor
                tracks[t].midiClips[m].duration *= factor
                for n in tracks[t].midiClips[m].notes.indices {
                    tracks[t].midiClips[m].notes[n].start *= factor
                    tracks[t].midiClips[m].notes[n].duration *= factor
                }
            }
        }
    }

    /// Clips cuyo audio todavía no está listo (estirado al tempo actual, en mono, al revés…): qué archivo crear y cómo.
    var pendingStretches: [AudioRenderJob] {
        var seen = Set<String>()
        var jobs: [AudioRenderJob] = []
        for track in tracks {
            for clip in track.clips where clip.fileName != clip.requiredFileName {
                let target = clip.requiredFileName
                if seen.insert(target).inserted {
                    jobs.append(AudioRenderJob(original: clip.originalFileName, stretch: clip.stretch,
                                               channelMode: clip.channelMode, reversed: clip.isReversed, target: target))
                }
            }
        }
        return jobs
    }

    /// Usa los archivos procesados que ya existen (los que `isReady` confirma).
    mutating func applyStretchedFiles(isReady: (String) -> Bool) {
        for t in tracks.indices {
            for c in tracks[t].clips.indices {
                let target = tracks[t].clips[c].requiredFileName
                if tracks[t].clips[c].fileName != target, isReady(target) { tracks[t].clips[c].fileName = target }
            }
        }
    }
}

/// Archivo de audio a crear a partir del original: canales, reversa y estiramiento al tempo.
public struct AudioRenderJob: Hashable, Sendable {
    public var original: String
    public var stretch: Double
    public var channelMode: ClipChannelMode
    public var reversed: Bool
    public var target: String

    public init(original: String, stretch: Double, channelMode: ClipChannelMode = .normal, reversed: Bool = false,
                target: String) {
        self.original = original
        self.stretch = stretch
        self.channelMode = channelMode
        self.reversed = reversed
        self.target = target
    }
}
