import Foundation
import LapidaryCore

let usage = """
    lapidary: rewrite text from stdin with several presets at once.

    Usage: lapidary [--preset NAME]... [--lang TAG] [--provider NAME] [--model ID] [--json]

      --preset NAME     Preset to run, repeatable. Default: all five.
      --lang TAG        Output language as a BCP-47 tag, such as pt-BR. Default: keep the input's.
      --provider NAME   anthropic, openai, gemini, xai, groq, mistral, deepseek, openrouter,
                        ollama or custom. Default: the first one with a key set.
      --model ID        Model ID. Default: the provider's default.
      --json            Print JSON.
      -h, --help        Show this help.

    Keys come from the environment only: ANTHROPIC_API_KEY, OPENAI_API_KEY, GEMINI_API_KEY or
    LAPIDARY_<PROVIDER>_API_KEY.

    """

struct Options {
    var presets: [String] = [], language: String?, provider: String?, model: String?, json = false
}

struct CLIError: Error {
    let message: String
}

func parseArguments(_ arguments: [String]) throws -> Options? {
    var options = Options()
    var remaining = arguments[...]

    func value(of flag: String) throws -> String {
        guard let value = remaining.popFirst() else { throw CLIError(message: "\(flag) needs a value.") }
        return value
    }

    while let flag = remaining.popFirst() {
        switch flag {
        case "-h", "--help": return nil
        case "--json": options.json = true
        case "--preset": options.presets.append(try value(of: flag))
        case "--lang": options.language = try value(of: flag)
        case "--provider": options.provider = try value(of: flag)
        case "--model": options.model = try value(of: flag)
        default: throw CLIError(message: "Unknown option \(flag). Try --help.")
        }
    }
    return options
}

func chooseAccount(_ options: Options, secrets: EnvSecretStore, catalog: ModelCatalog) throws -> ProviderAccount {
    let kind: ProviderKind? = if let name = options.provider {
        ProviderKind(rawValue: name.lowercased())
    } else {
        ProviderKind.allCases.first(where: secrets.hasKey)
    }
    guard let kind else {
        throw CLIError(message: options.provider.map { "Unknown provider \($0). Try --help." }
            ?? "No API key found. Set ANTHROPIC_API_KEY, OPENAI_API_KEY, GEMINI_API_KEY or LAPIDARY_<PROVIDER>_API_KEY.")
    }
    if catalog.provider(kind)?.auth != ProviderDefaults.Auth.none, !secrets.hasKey(for: kind) {
        let names = EnvSecretStore.variableNames(for: kind.rawValue).joined(separator: " or ")
        throw CLIError(message: "No API key for \(kind.rawValue). Set \(names).")
    }
    guard let account = catalog.makeAccount(kind: kind, model: options.model) else {
        throw CLIError(message: "\(kind.rawValue) has no default model. Pass --model.")
    }
    return account
}

func choosePresets(_ names: [String]) throws -> [Preset] {
    let seeds = try PresetDocument.bundledSeeds()
    if names.isEmpty { return seeds.filter(\.runsByDefault) }
    return try names.map { name in
        guard let preset = seeds.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw CLIError(message: "Unknown preset \(name). Presets: \(seeds.map(\.name).joined(separator: ", ")).")
        }
        return preset
    }
}

func readInput() throws -> String {
    let text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
    if text.allSatisfy(\.isWhitespace) { throw CLIError(message: "No input. Pipe the text to rewrite into stdin.") }
    return text
}

func report(_ job: RunJob, result: CardResult?, error: LapidaryError?) -> JSONValue {
    var fields: [String: JSONValue] = ["preset": .string(job.preset.name), "model": .string(job.account.model)]
    if let error { fields["error"] = .string(error.userMessage) }
    if let result {
        fields["text"] = .string(result.text)
        fields["attempts"] = .int(result.attempts)
        if result.finish == .truncated { fields["truncated"] = true }
        if case .refused(let detail) = result.finish { fields["refused"] = detail.map(JSONValue.string) ?? true }
        if let diff = result.diff { fields["changeRatio"] = .double(diff.changeRatio) }
        if let input = result.usage?.input { fields["inputTokens"] = .int(input) }
        if let output = result.usage?.output { fields["outputTokens"] = .int(output) }
    }
    return .object(fields)
}

func printCard(_ job: RunJob, result: CardResult?, error: LapidaryError?) {
    print("== \(job.preset.name) ==")
    if let error { print("error: \(error.userMessage)") }
    if case .refused(let detail)? = result?.finish { print("refused: \(detail ?? "no reason given")") }
    if let result, !result.text.isEmpty { print(result.text) }
    if result?.finish == .truncated { print("[truncated]") }
    print()
}

/// Returns the exit code.
func run(_ options: Options) async throws -> Int32 {
    let secrets = EnvSecretStore(environment: ProcessInfo.processInfo.environment)
    let catalog = try ModelCatalog.bundled()

    // Before stdin, so a missing key fails at once instead of waiting for input.
    let account = try chooseAccount(options, secrets: secrets, catalog: catalog)
    let jobs = try choosePresets(options.presets).map { RunJob(preset: $0, account: account) }
    let tag = options.language.map { LanguageTag($0) }
    let plan = RunPlan(text: try readInput(), language: tag.map(LanguageTarget.target) ?? .keepInput,
                       myLanguages: tag.map { [$0] } ?? [], jobs: jobs)

    let engine = RunEngine(transport: URLSessionTransport(), secrets: secrets, catalog: catalog)
    var results: [RunJob.ID: CardResult] = [:]
    var errors: [RunJob.ID: LapidaryError] = [:]
    for await event in await engine.run(plan).events {
        if case .finished(let id, let result) = event { results[id] = result }
        if case .failed(let id, let error) = event { errors[id] = error }
    }

    if options.json {
        let reports = jobs.map { report($0, result: results[$0.id], error: errors[$0.id]) }
        print(String(decoding: try JSONValue.array(reports).encoded(pretty: true), as: UTF8.self))
    } else {
        for job in jobs { printCard(job, result: results[job.id], error: errors[job.id]) }
    }
    return errors.isEmpty ? 0 : 1
}

do {
    guard let options = try parseArguments(Array(CommandLine.arguments.dropFirst())) else {
        print(usage, terminator: "")
        exit(0)
    }
    exit(try await run(options))
} catch {
    let message = (error as? CLIError)?.message ?? "could not start: \(error)"
    FileHandle.standardError.write(Data("lapidary: \(message)\n".utf8))
    exit(1)
}
