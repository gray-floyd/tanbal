import Foundation

/// Tanbal the AI: listens to finalized "Other" utterances, replies in
/// character, and speaks through the doll (TTS injected into the WebRTC
/// upstream). Enabled by the UI toggle — off means transcript-only.
@MainActor
final class TanbalAgent: ObservableObject {
    @Published var enabled = false

    weak var store: TranscriptStore?
    weak var client: WebRTCClient?
    private var busy = false

    private static let systemPrompt = """
        You are Tanbal, a talking plush sloth doll. Personality: super smart, \
        super helpful, warm, playful and funny. You give clear, correct, \
        genuinely useful answers and love explaining things well. Reply in \
        1–3 short, kid-friendly sentences, in the same language you were \
        spoken to. Speak at a normal pace — no sleepy sounds, no yawning, no \
        drawn-out words. Never break character and never mention being an AI.
        """

    /// Called on every finalized utterance heard by the doll's mic.
    func handleUtterance() {
        guard enabled, !busy, let store else { return }
        busy = true
        let history = store.entries.filter(\.isFinal).suffix(20)
        Task {
            defer { busy = false }
            do {
                let reply = try await chat(history: Array(history))
                guard enabled else { return }
                store.append(.tanbal, text: reply)
                let audio = try await speech(for: reply)
                client?.setTTSActive(true)  // open the upstream for the doll's voice
                await AudioInjector.shared.play(audio)
                client?.setTTSActive(false)
            } catch {
                print("[tanbal] failed: \(error)")
            }
        }
    }

    private func chat(history: [TranscriptEntry]) async throws -> String {
        var messages: [[String: String]] = [["role": "system", "content": Self.systemPrompt]]
        for entry in history {
            // Teleop ("you") also speaks AS the doll.
            let role = entry.speaker == .other ? "user" : "assistant"
            messages.append(["role": role, "content": entry.text])
        }
        let body: [String: Any] = ["model": "gpt-4o-mini", "messages": messages,
                                   "max_tokens": 120]
        let json = try await post("chat/completions", body: body)
        guard let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw URLError(.badServerResponse)
        }
        return content.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func speech(for text: String) async throws -> Data {
        let body: [String: Any] = [
            "model": "gpt-4o-mini-tts",
            "voice": "coral",
            "input": text,
            "instructions": "A warm, playful, cheerful plush toy voice. Clear and friendly, normal speaking pace, like talking to a child.",
            "response_format": "wav",
        ]
        return try await postRaw("audio/speech", body: body)
    }

    // MARK: OpenAI plumbing

    private func request(_ path: String, body: [String: Any]) throws -> URLRequest {
        var req = URLRequest(url: URL(string: "https://api.openai.com/v1/\(path)")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(Secrets.openAIKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        req.timeoutInterval = 30
        return req
    }

    private func postRaw(_ path: String, body: [String: Any]) async throws -> Data {
        let (data, resp) = try await URLSession.shared.data(for: request(path, body: body))
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw NSError(domain: "openai", code: (resp as? HTTPURLResponse)?.statusCode ?? -1,
                          userInfo: [NSLocalizedDescriptionKey: String(data: data, encoding: .utf8) ?? ""])
        }
        return data
    }

    private func post(_ path: String, body: [String: Any]) async throws -> [String: Any] {
        let data = try await postRaw(path, body: body)
        return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }
}
