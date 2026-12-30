import Foundation

/// Answers a shared node's chat requests with the local HY-MT3 model.
///
/// PeekTran's own prompt (built by `TranslationPromptBuilder`) is recognised
/// and run through the same path the local backend uses — HY-MT's own
/// instruction, entity masking, output cleaning — so a node translates exactly
/// as the owner's Mac would. Any other chat request is passed to the model as
/// a single user turn.
public struct LocalModelChatHandler: Sendable {
    let runtime: LocalModelRuntime
    /// The model file to use right now; nil while it is not downloaded.
    let modelURL: @Sendable () async -> URL?

    public init(runtime: LocalModelRuntime, modelURL: @escaping @Sendable () async -> URL?) {
        self.runtime = runtime
        self.modelURL = modelURL
    }

    public func respond(to messages: [ChatMessage]) async throws -> String {
        try await respond(to: messages, onPartial: nil)
    }

    /// As `respond`, reporting the answer as it grows (the whole text so far,
    /// the same text the local backend would show).
    public func respondStreaming(
        to messages: [ChatMessage], onPartial: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        try await respond(to: messages, onPartial: onPartial)
    }

    private func respond(to messages: [ChatMessage], onPartial: (@Sendable (String) -> Void)?) async throws -> String {
        guard let url = await modelURL() else { throw TranslationError.modelNotDownloaded }
        do {
            let translator = try await runtime.translator(for: url)
            let output: String
            if let job = TranslationPromptBuilder.parseTranslation(messages) {
                let target = HYMT3Language.from(englishName: job.targetName)
                let sourceIsChinese = job.sourceName.map { HYMT3Language.from(englishName: $0).isChinese } ?? false
                output = try await translator.translateText(job.text, target: target, sourceIsChinese: sourceIsChinese, onPartial: onPartial)
            } else {
                guard let user = messages.last(where: { $0.role == "user" })?.content else {
                    throw TranslationError.emptyResponse
                }
                output = try await translator.chat(userText: user, onPartial: onPartial)
            }
            guard !output.isEmpty else { throw TranslationError.emptyResponse }
            return output
        } catch let error as LocalModelError {
            throw TranslationError.localModel(error.localizedDescription)
        }
    }
}
