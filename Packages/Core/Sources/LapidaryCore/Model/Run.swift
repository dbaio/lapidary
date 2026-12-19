import Foundation

public struct RunJob: Hashable, Sendable, Identifiable {
    public var id: UUID, preset: Preset, account: ProviderAccount, maxOutputTokens: Int?

    public init(id: UUID = UUID(), preset: Preset, account: ProviderAccount, maxOutputTokens: Int? = nil) {
        self.id = id
        self.preset = preset
        self.account = account
        self.maxOutputTokens = maxOutputTokens
    }
}

public struct RunPlan: Sendable {
    public var text: String, language: LanguageTarget, myLanguages: [LanguageTag], jobs: [RunJob]

    public init(text: String, language: LanguageTarget = .keepInput, myLanguages: [LanguageTag] = [], jobs: [RunJob]) {
        self.text = text
        self.language = language
        self.myLanguages = myLanguages
        self.jobs = jobs
    }
}

public enum RunEvent: Sendable {
    case started(RunJob.ID, attempt: Int)
    case text(RunJob.ID, snapshot: String)     // full text so far; a retry resets it to empty
    case retrying(RunJob.ID, after: Duration, reason: LapidaryError)
    case finished(RunJob.ID, CardResult), failed(RunJob.ID, LapidaryError)
    case runCompleted(cancelled: Bool)         // always last
}

public enum Finish: Hashable, Sendable {
    case complete, truncated, refused(String?)
}

public struct TokenUsage: Hashable, Sendable {
    public var input: Int?, output: Int?, reasoning: Int?

    public init(input: Int? = nil, output: Int? = nil, reasoning: Int? = nil) {
        self.input = input
        self.output = output
        self.reasoning = reasoning
    }
}

public enum CardNote: Hashable, Sendable {
    case servedByFallback(model: String)
    case outputCapRaised(to: Int)
}

public struct CardResult: Hashable, Sendable {
    public var text: String
    public var finish: Finish
    public var usage: TokenUsage?, attempts: Int, duration: Duration
    public var notes: [CardNote], diff: WordDiff?

    public init(
        text: String, finish: Finish, usage: TokenUsage? = nil, attempts: Int = 1,
        duration: Duration = .zero, notes: [CardNote] = [], diff: WordDiff? = nil
    ) {
        self.text = text
        self.finish = finish
        self.usage = usage
        self.attempts = attempts
        self.duration = duration
        self.notes = notes
        self.diff = diff
    }
}
