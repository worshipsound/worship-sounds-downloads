import AVFoundation
import Foundation

/// Convierte un audio (WAV) a MP3 con LAME, que viaja dentro de la app (Contents/Frameworks, ver ThirdParty/lame).
/// Se abre con `dlopen` recién al exportar: si falta, solo el MP3 deja de estar disponible.
enum MP3Encoder {
    enum Failure: LocalizedError {
        case unavailable
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .unavailable: tr("La exportación MP3 no está disponible en esta Mac (falta el codificador LAME).")
            case .failed(let reason): String(format: tr("No se pudo crear el MP3: %@"), reason)
            }
        }
    }

    private typealias Init = @convention(c) () -> OpaquePointer?
    private typealias SetInt = @convention(c) (OpaquePointer?, Int32) -> Int32
    private typealias Params = @convention(c) (OpaquePointer?) -> Int32
    private typealias EncodeFloat = @convention(c) (OpaquePointer?, UnsafePointer<Float>?, UnsafePointer<Float>?,
                                                    Int32, UnsafeMutablePointer<UInt8>?, Int32) -> Int32
    private typealias Flush = @convention(c) (OpaquePointer?, UnsafeMutablePointer<UInt8>?, Int32) -> Int32
    private typealias LameTag = @convention(c) (OpaquePointer?, UnsafeMutablePointer<UInt8>?, Int) -> Int
    private typealias SetText = @convention(c) (OpaquePointer?, UnsafePointer<CChar>?) -> Void
    private typealias Close = @convention(c) (OpaquePointer?) -> Int32

    private struct API {
        let initialize: Init, channels: SetInt, sampleRate: SetInt, bitRate: SetInt, quality: SetInt
        let params: Params, encode: EncodeFloat, flush: Flush, close: Close
        let lameTag: LameTag?, id3Init: ((OpaquePointer?) -> Void)?, title: SetText?, artist: SetText?
    }

    private static let api: API? = {
        var candidates: [String] = []
        if let frameworks = Bundle.main.privateFrameworksPath {
            candidates.append((frameworks as NSString).appendingPathComponent("libmp3lame.0.dylib"))
        }
        guard let handle = candidates.lazy.compactMap({ dlopen($0, RTLD_NOW | RTLD_LOCAL) }).first else { return nil }
        func sym<T>(_ name: String, _: T.Type) -> T? {
            guard let p = dlsym(handle, name) else { return nil }
            return unsafeBitCast(p, to: T.self)
        }
        guard let initialize = sym("lame_init", Init.self),
              let channels = sym("lame_set_num_channels", SetInt.self),
              let sampleRate = sym("lame_set_in_samplerate", SetInt.self),
              let bitRate = sym("lame_set_brate", SetInt.self),
              let quality = sym("lame_set_quality", SetInt.self),
              let params = sym("lame_init_params", Params.self),
              let encode = sym("lame_encode_buffer_ieee_float", EncodeFloat.self),
              let flush = sym("lame_encode_flush", Flush.self),
              let close = sym("lame_close", Close.self) else { return nil }
        typealias ID3Init = @convention(c) (OpaquePointer?) -> Void
        let id3 = sym("id3tag_init", ID3Init.self)
        return API(initialize: initialize, channels: channels, sampleRate: sampleRate, bitRate: bitRate, quality: quality,
                   params: params, encode: encode, flush: flush, close: close,
                   lameTag: sym("lame_get_lametag_frame", LameTag.self),
                   id3Init: id3.map { f in { f($0) } },
                   title: sym("id3tag_set_title", SetText.self), artist: sym("id3tag_set_artist", SetText.self))
    }()

    static var isAvailable: Bool { api != nil }

    /// Codifica `source` (cualquier audio que lea AVAudioFile) a MP3 estéreo de 320 kbps.
    /// Corre en segundo plano; `progress` va de 0 a 1.
    static func encode(_ source: URL, to destination: URL, title: String,
                       progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        guard let api else { throw Failure.unavailable }
        try await Task.detached(priority: .userInitiated) {
            let file = try AVAudioFile(forReading: source)
            let format = file.processingFormat
            guard let lame = api.initialize() else { throw Failure.failed("lame_init") }
            defer { _ = api.close(lame) }
            _ = api.channels(lame, 2)
            _ = api.sampleRate(lame, Int32(format.sampleRate))
            _ = api.bitRate(lame, 320)
            _ = api.quality(lame, 2)     // 2 = alta calidad (más lento que el normal, igual es rápido)
            if let id3Init = api.id3Init, let setTitle = api.title {
                id3Init(lame)
                title.withCString { setTitle(lame, $0) }
                if let setArtist = api.artist { "Worship DAW".withCString { setArtist(lame, $0) } }
            }
            guard api.params(lame) >= 0 else { throw Failure.failed("lame_init_params") }

            FileManager.default.createFile(atPath: destination.path, contents: nil)
            let out = try FileHandle(forWritingTo: destination)
            defer { try? out.close() }
            let chunk: AVAudioFrameCount = 8192
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { throw Failure.failed("sin memoria") }
            // Tamaño recomendado por LAME: 1,25 × muestras + 7200.
            var mp3 = [UInt8](repeating: 0, count: Int(chunk) * 5 / 4 + 7200)
            let total = max(1, file.length)
            while file.framePosition < file.length {
                try file.read(into: buffer, frameCount: chunk)
                let n = Int32(buffer.frameLength)
                guard n > 0, let data = buffer.floatChannelData else { break }
                let left = data[0], right = format.channelCount > 1 ? data[1] : data[0]
                let written = mp3.withUnsafeMutableBufferPointer {
                    api.encode(lame, left, right, n, $0.baseAddress, Int32($0.count))
                }
                guard written >= 0 else { throw Failure.failed("código \(written)") }
                if written > 0 { try out.write(contentsOf: mp3[0..<Int(written)]) }
                progress(Double(file.framePosition) / Double(total))
            }
            let tail = mp3.withUnsafeMutableBufferPointer { api.flush(lame, $0.baseAddress, Int32($0.count)) }
            if tail > 0 { try out.write(contentsOf: mp3[0..<Int(tail)]) }
            // Encabezado con la duración exacta (los reproductores muestran bien el largo).
            if let lameTag = api.lameTag {
                var tag = [UInt8](repeating: 0, count: 2880)
                let size = tag.withUnsafeMutableBufferPointer { lameTag(lame, $0.baseAddress, $0.count) }
                if size > 0, size <= tag.count, let firstFrame = try? firstAudioFrameOffset(destination) {
                    try out.seek(toOffset: firstFrame)
                    try out.write(contentsOf: tag[0..<size])
                }
            }
        }.value
    }

    /// Dónde empieza el primer cuadro de audio (después de la etiqueta ID3v2, si hay).
    private static func firstAudioFrameOffset(_ url: URL) throws -> UInt64 {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let head = try handle.read(upToCount: 10) ?? Data()
        guard head.count == 10, head.prefix(3) == Data("ID3".utf8) else { return 0 }
        let size = head[6...9].reduce(0) { ($0 << 7) | UInt64($1 & 0x7F) }
        return 10 + size + ((head[5] & 0x10) != 0 ? 10 : 0)
    }
}
