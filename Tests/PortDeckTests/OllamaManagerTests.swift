import Foundation
import Testing
@testable import PortDeck

@Suite struct OllamaManagerTests {
    @Test func decodeTags_supportsMissingOptionalFields() throws {
        let data = Data(#"{"models":[{"name":"qwen3:8b","model":"qwen3:8b","size":123,"digest":"abc","modified_at":"2026-09-21T10:20:30Z","details":{"family":"qwen3","parameter_size":"8B"}}]}"#.utf8)
        let models = try OllamaHTTPManager.decodeTags(data)
        #expect(models.count == 1)
        #expect(models[0].name == "qwen3:8b")
        #expect(models[0].size == 123)
        #expect(models[0].details?.family == "qwen3")
        #expect(models[0].details?.quantizationLevel == nil)
    }

    @Test func decodeShow_mergesDetails() throws {
        let data = Data(#"{"model":"llama3.2:3b","size":456,"digest":"sha","details":{"format":"gguf","family":"llama","families":["llama"],"parameter_size":"3B","quantization_level":"Q4_K_M"}}"#.utf8)
        let model = try OllamaHTTPManager.decodeShow(data, name: "llama3.2:3b")
        #expect(model.details?.format == "gguf")
        #expect(model.details?.quantizationLevel == "Q4_K_M")
        #expect(model.digest == "sha")
    }
}
