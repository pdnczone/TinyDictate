import Foundation

@main
struct AdapterSmoke {
    static func main() async throws {
        let engine = TinyASREngine(supportDir: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .deletingLastPathComponent())
        try await engine.preload()
        let text = TinyASREngine.postProcess("گیت‌هاب و تیتریکود", customWords: DictationSettings().customWords,
                                            persianCleanup: true)
        precondition(text == "GitHub و T3 Code")
        engine.warm(mode: .persian)
        engine.startStreamingSession(mode: .persian, customWords: [])
        engine.pushStreamingAudio(Array(repeating: 0, count: 1600)) { _ in }
        engine.endStreamingSession()
        let result = try await engine.transcribe(samples: Array(repeating: 0, count: 16000), mode: .persian,
                                                beamWidth: 4, customWords: [], persianCleanup: true)
        precondition(result.detectedLang == "fa" && result.text.isEmpty)
        print("Swift adapter linked and executed successfully")
    }
}
