import Foundation

public struct RunHandle: Sendable {
    public let events: AsyncStream<RunEvent>
    private let task: Task<Void, Never>

    init(events: AsyncStream<RunEvent>, task: Task<Void, Never>) {
        self.events = events
        self.task = task
    }

    public func cancel() { task.cancel() }
}

public actor RunEngine {
    private let transport: any HTTPTransport
    private let secrets: any SecretStore
    private let catalog: ModelCatalog
    private let clock: any Clock<Duration>
    private let retry: RetryPolicy
    private let timeouts: Timeouts
    private let log: Log
    private var gates: [UUID: ProviderGate] = [:]

    public init(transport: any HTTPTransport, secrets: any SecretStore, catalog: ModelCatalog,
                clock: any Clock<Duration> = ContinuousClock(), retry: RetryPolicy = RetryPolicy(),
                timeouts: Timeouts = Timeouts(), log: Log = .off) {
        self.transport = transport
        self.secrets = secrets
        self.catalog = catalog
        self.clock = clock
        self.retry = retry
        self.timeouts = timeouts
        self.log = log
    }

    public func run(_ plan: RunPlan) -> RunHandle {
        let (events, continuation) = AsyncStream.makeStream(of: RunEvent.self)
        let jobs = plan.jobs.map { (job: $0, gate: gate(for: $0.account)) }
        let runner = JobRunner(
            transport: transport, secrets: secrets, catalog: catalog, clock: clock, retry: retry,
            timeouts: timeouts, log: log, emit: { continuation.yield($0) }
        )

        // Detached so job work stays off this actor: jobs must not queue behind each other.
        let task = Task.detached(priority: Task.currentPriority) {
            await withTaskGroup(of: Void.self) { group in
                for (job, gate) in jobs {
                    group.addTask { await runner.run(job, plan: plan, gate: gate) }
                }
            }
            continuation.yield(.runCompleted(cancelled: Task.isCancelled))
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return RunHandle(events: events, task: task)
    }

    private func gate(for account: ProviderAccount) -> ProviderGate {
        if let gate = gates[account.id], gate.limit == account.maxConcurrent { return gate }
        let gate = ProviderGate(limit: account.maxConcurrent)
        gates[account.id] = gate
        return gate
    }
}
