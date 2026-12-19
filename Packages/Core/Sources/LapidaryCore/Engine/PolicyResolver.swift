/// Picks the most specific rule for a model. The wire-family default fills in what a rule omits.
public enum PolicyResolver {
    public static func resolve(wire: WireFamily, provider: ProviderKind, model: String, rules: [PolicyRule]) -> ModelPolicy {
        let family = rules.last { $0.wire == wire && $0.provider == nil && $0.model == "*" }
        var policy = ModelPolicy(
            tokenLimitKey: family?.tokenLimitKey ?? .maxTokens,
            maxOutputTokensCap: family?.maxOutputTokensCap ?? 4096,
            bodyPatch: family?.bodyPatch ?? [:],
            headers: family?.headers ?? [:]
        )

        let candidates = rules.filter {
            $0.wire == wire && ($0.provider == nil || $0.provider == provider) && matches(glob: $0.model, model)
        }
        // Later rules win ties, so the override file beats the bundled data.
        guard let best = candidates.enumerated().max(by: { specificity($0) < specificity($1) })?.element else {
            return policy
        }
        policy.tokenLimitKey = best.tokenLimitKey ?? policy.tokenLimitKey
        policy.maxOutputTokensCap = best.maxOutputTokensCap ?? policy.maxOutputTokensCap
        policy.bodyPatch = best.bodyPatch ?? policy.bodyPatch
        policy.headers = best.headers ?? policy.headers
        return policy
    }

    /// `*` matches any run of characters, `?` exactly one.
    public static func matches(glob: String, _ text: String) -> Bool {
        matches(Array(glob)[...], Array(text)[...])
    }

    private static func matches(_ glob: ArraySlice<Character>, _ text: ArraySlice<Character>) -> Bool {
        guard let head = glob.first else { return text.isEmpty }
        if head == "*" {
            let rest = glob.dropFirst()
            return text.indices.contains { matches(rest, text[$0...]) } || matches(rest, [])
        }
        guard let first = text.first, head == "?" || head == first else { return false }
        return matches(glob.dropFirst(), text.dropFirst())
    }

    private static func specificity(_ entry: (offset: Int, element: PolicyRule)) -> (Int, Int, Int) {
        let literals = entry.element.model.filter { $0 != "*" && $0 != "?" }.count
        return (entry.element.provider == nil ? 0 : 1, literals, entry.offset)
    }
}
