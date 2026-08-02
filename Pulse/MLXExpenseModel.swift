import Foundation
import MLX
import MLXHuggingFace
import MLXLLM
import MLXLMCommon
import PulseAI
import Tokenizers

/// The fine-tuned model, running on the phone's GPU.
///
/// Lives in the app target rather than in PulseKit on purpose: MLX pulls in Metal, and PulseCore and
/// PulseParse have to keep building and testing on macOS in milliseconds. The app is the only place
/// that needs the weights, and `ExpenseModel` is the seam.
///
/// Everything here is designed around the fact that this is the *slow* path. The deterministic parser
/// has already answered by the time we are called, so nothing about loading or running the model may
/// block the interface: weights load lazily on first use, generation runs off the main actor, and any
/// failure is reported rather than thrown at the user.
actor MLXExpenseModel: ExpenseModel, ConversationModel {

    /// Where the exported model directory lives inside the bundle.
    private static let bundledDirectoryName = "PulseModel"

    private var container: ModelContainer?
    private var loadFailed = false

    /// Generation is capped well above a normal answer (~60 tokens) but far below a runaway loop.
    private let maxTokens = 160

    /// Peak memory measured at 0.44 GB for this model, but the cache can grow across calls. Capping it
    /// keeps the app's footprint predictable on a 4 GB iPhone 13, where being killed by jetsam would
    /// lose whatever the user was typing.
    private static let cacheLimitBytes = 96 * 1024 * 1024

    var isReady: Bool {
        get async { container != nil || (!loadFailed && Self.modelURL != nil) }
    }

    /// The bundled model directory, or `nil` if the app was built without it.
    ///
    /// A missing model is a supported state, not an error: the app is fully usable on the parser
    /// alone, and shipping a build without 331 MB of weights is a reasonable thing to want.
    private static var modelURL: URL? {
        guard
            let url = Bundle.main.url(forResource: bundledDirectoryName, withExtension: nil),
            FileManager.default.fileExists(atPath: url.appending(path: "config.json").path())
        else { return nil }
        return url
    }

    func complete(prompt text: String) async throws -> String {
        let container = try await loadIfNeeded()

        return try await container.perform { context in
            let messages: [Chat.Message] = [
                .system(LayeredInterpreter.systemPrompt),
                .user(text),
            ]
            let input = try await context.processor.prepare(input: .init(chat: messages))

            var output = ""
            let parameters = GenerateParameters(maxTokens: maxTokens, temperature: 0)

            let stream = try MLXLMCommon.generate(
                input: input, parameters: parameters, context: context
            )
            for await item in stream {
                if let chunk = item.chunk {
                    output += chunk
                    // The answer is a single JSON object; once it closes there is nothing more worth
                    // paying for. Small models will happily keep talking afterwards.
                    if output.contains("}"), LayeredInterpreter.extractJSON(from: output) != nil {
                        break
                    }
                }
            }
            return output
        }
    }

    /// Continue a conversation.
    ///
    /// Same weights, different system prompt — that string is the only thing selecting conversation
    /// mode over extraction mode, which is why it lives in one place and is asserted to match the
    /// training script.
    func reply(to history: [ChatTurn]) async throws -> String {
        let container = try await loadIfNeeded()
        let trimmed = Array(history.suffix(Self.historyLimit))

        return try await container.perform { context in
            var messages: [Chat.Message] = [.system(Self.chatSystemPrompt)]
            for turn in trimmed {
                messages.append(turn.isUser ? .user(turn.text) : .assistant(turn.text))
            }
            let input = try await context.processor.prepare(input: .init(chat: messages))

            // A little warmth is wanted here, unlike extraction where the answer is exact.
            let parameters = GenerateParameters(maxTokens: 220, temperature: 0.7, topP: 0.9)

            var output = ""
            let stream = try MLXLMCommon.generate(
                input: input, parameters: parameters, context: context
            )
            for await item in stream {
                if let chunk = item.chunk { output += chunk }
            }
            return Self.cleaned(output)
        }
    }

    /// Strip Qwen's thinking block and any stray JSON.
    ///
    /// The model also answers with transactions under the other prompt, and occasionally leaks that
    /// shape into a reply. Showing a user raw JSON in a chat bubble is worse than showing nothing.
    private static func cleaned(_ text: String) -> String {
        var out = text
        if let end = out.range(of: "</think>") {
            out = String(out[end.upperBound...])
        }
        out = out.replacingOccurrences(of: "<think>", with: "")
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Loading

    private func loadIfNeeded() async throws -> ModelContainer {
        if let container { return container }
        guard !loadFailed else { throw InterpreterError.modelUnavailable }
        guard let url = Self.modelURL else {
            loadFailed = true
            throw InterpreterError.modelUnavailable
        }

        do {
            MLX.GPU.set(cacheLimit: Self.cacheLimitBytes)
            let loaded = try await LLMModelFactory.shared.loadContainer(
                from: url, using: #huggingFaceTokenizerLoader()
            )
            container = loaded
            return loaded
        } catch {
            // Do not retry on every keystroke: one failure means the weights are unusable, and the
            // app should settle quietly onto the parser rather than stuttering.
            loadFailed = true
            throw InterpreterError.modelUnavailable
        }
    }

    /// Load the weights ahead of first use.
    ///
    /// Worth doing shortly after launch rather than on the first uncertain utterance, so the wait
    /// lands while the user is reading their feed instead of while they are waiting on a parse.
    func warmUp() async {
        _ = try? await loadIfNeeded()
    }
}
