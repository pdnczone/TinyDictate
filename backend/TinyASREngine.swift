import Foundation

struct DictationFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

// All C handles and mutable recognition state are confined to queue.
final class TinyASREngine: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.pdnc.tinydictate.asr", qos: .userInitiated)
    private let directory: URL
    private let handle: OpaquePointer?

    static func resolveModelsDirectory(supportDir: URL) -> URL {
        let userDir = supportDir.appendingPathComponent("models")
        if FileManager.default.fileExists(atPath: userDir.appendingPathComponent("fa.tzf").path) {
            return userDir
        }
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("models"),
           FileManager.default.fileExists(atPath: bundled.appendingPathComponent("fa.tzf").path) {
            return bundled
        }
        return userDir
    }

    init(supportDir: URL) {
        let path = Self.resolveModelsDirectory(supportDir: supportDir)
        directory = path
        handle = td_engine_new(path.path, 4, 4, 90)
    }
    deinit { td_engine_free(handle) }

    func inspectModelFiles() -> [ModelFileStatus] {
        let files = [
            ("Persian", "fa.tzf", "Dedicated Persian recognition"),
            ("English + Persian", "en-fa.tzf", "Bilingual recognition"),
            ("Silero VAD", "silero_vad.onnx", "Speech detection"),
            ("TinyPar", "tinypar.tpar", "Paragraph formatting"),
            ("TinyLID", "tinylid.bin", "Language identification")
        ]
        return files.map { name, file, description in
            let values = try? directory.appendingPathComponent(file).resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            return ModelFileStatus(name: name, filename: file, sizeBytes: Int64(values?.fileSize ?? 0),
                                   isPresent: values?.isRegularFile == true, description: description)
        }
    }

    private func perform<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }

    func preload(threadCount: Int = 4, beamWidth: Int = 4, reload: Bool = false) async throws {
        try await perform { [self] in
            let count = max(1, min(threadCount, ProcessInfo.processInfo.activeProcessorCount))
            guard let handle else { throw DictationFailure("Cannot create recognition worker") }
            if reload { td_engine_unload(handle) }
            guard td_engine_configure(handle, UInt32(count), beamWidth == 1 ? 1 : 4, 90) == 1 else {
                throw DictationFailure("Cannot configure recognition worker")
            }
            var error = [CChar](repeating: 0, count: 512)
            guard td_engine_check_models(handle, &error, 512) == 1 else {
                throw DictationFailure(message(error))
            }
        }
    }

    private func message(_ buffer: [CChar]) -> String {
        String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func rules(_ words: [CustomWordEntry]) -> String {
        func field(_ value: String) -> String {
            value.components(separatedBy: CharacterSet(charactersIn: "\t\r\n\0")).joined(separator: " ")
        }
        return words.map { field($0.term) + "\t" + field($0.replacement) }.joined(separator: "\n")
    }

    func warm(mode: DictationLanguageMode) {
        queue.async { [self] in _ = td_engine_warm(handle, mode.rawValue) }
    }

    func startStreamingSession(mode: DictationLanguageMode, customWords: [CustomWordEntry]) {
        queue.async { [self] in
            _ = td_engine_stream_start(handle, mode.rawValue, Self.rules(customWords))
        }
    }

    func pushStreamingAudio(_ samples: [Float], onPartial: @escaping @MainActor @Sendable (String) -> Void) {
        guard !samples.isEmpty else { return }
        queue.async { [self] in
            var output: UnsafeMutablePointer<CChar>?
            guard td_engine_stream_push(handle, samples, samples.count, 1, &output) == 1, let output else { return }
            defer { td_string_free(output) }
            let preview = String(cString: output)
            DispatchQueue.main.async { onPartial(preview) }
        }
    }

    func endStreamingSession() { queue.async { [self] in td_engine_stream_end(handle) } }

    typealias Transcript = (text: String, detectedLang: String, transcribeMs: Int)
    func transcribe(samples: [Float], mode: DictationLanguageMode, beamWidth: Int,
                    customWords: [CustomWordEntry], persianCleanup: Bool) async throws -> Transcript {
        try await perform { [self] in
            var output: UnsafeMutablePointer<CChar>?
            var code = [CChar](repeating: 0, count: 16)
            var error = [CChar](repeating: 0, count: 512)
            var ms: Int32 = 0
            guard td_engine_transcribe(handle, samples, samples.count, mode.rawValue,
                    beamWidth == 1 ? 1 : 4, Self.rules(customWords), persianCleanup ? 1 : 0,
                    &output, &code, 16, &ms, &error, 512) == 1, let output else {
                throw DictationFailure(message(error))
            }
            defer { td_string_free(output) }
            return (String(cString: output), message(code), Int(ms))
        }
    }

    static func postProcess(_ input: String, customWords: [CustomWordEntry], persianCleanup: Bool) -> String {
        guard let output = td_post_process(input, rules(customWords), persianCleanup ? 1 : 0) else { return input }
        defer { td_string_free(output) }
        return String(cString: output)
    }
}
