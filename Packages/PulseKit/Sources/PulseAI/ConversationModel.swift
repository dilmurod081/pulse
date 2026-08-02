import Foundation

/// One turn of a conversation, as the model sees it.
public struct ChatTurn: Sendable, Hashable {
    public let isUser: Bool
    public let text: String

    public init(isUser: Bool, text: String) {
        self.isUser = isUser
        self.text = text
    }
}

/// A model that can hold a conversation, as opposed to extracting a transaction.
///
/// Separate from ``ExpenseModel`` because they are genuinely different jobs with different failure
/// modes, even when the same weights serve both. Extraction is graded on exactness; conversation is
/// graded on not being wrong about things it cannot know.
public protocol ConversationModel: Sendable {
    var isReady: Bool { get async }

    /// Continue the conversation. `history` is oldest-first and ends with the user's message.
    func reply(to history: [ChatTurn]) async throws -> String
}

extension ConversationModel {

    /// The instruction that selects conversation mode.
    ///
    /// Must match `CHAT_SYSTEM` in `ml/scripts/build_mixed_dataset.py` exactly. The same weights also
    /// answer with JSON under the extraction prompt, and the *only* thing distinguishing the two modes
    /// is this string — a mismatch silently puts the model in the wrong one.
    ///
    /// Kept short deliberately: every token is re-read on every reply, on a phone, and the behaviour
    /// comes from the fine-tuning rather than from instructions.
    public static var chatSystemPrompt: String {
        """
        You are Pulse, a calm and concrete money companion inside a personal finance app. \
        Keep replies short — usually two to four sentences. Never invent the user's spending figures; \
        the app computes those exactly, so point them to it instead of guessing.
        """
    }

    /// How much history to send.
    ///
    /// Context is the dominant cost of on-device inference: prefill grows with every token, and a long
    /// transcript makes each reply slower than the last until the app feels broken. Six turns is
    /// enough for a coherent exchange about a purchase and cheap enough to stay responsive.
    public static var historyLimit: Int { 6 }
}
