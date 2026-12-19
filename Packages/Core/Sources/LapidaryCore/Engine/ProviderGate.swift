import Foundation

/// A semaphore per account. Waiting honors cancellation.
public actor ProviderGate {
    public nonisolated let limit: Int

    private var inUse = 0
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, any Error>)] = []

    public init(limit: Int) {
        self.limit = max(1, limit)
    }

    public func acquire() async throws {
        try Task.checkCancellation()
        if inUse < limit {
            inUse += 1
            return
        }

        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                enqueue(id, continuation)
            }
        } onCancel: {
            Task { await self.removeWaiter(id) }
        }
    }

    /// A woken waiter inherits the slot, so `inUse` does not change.
    public func release() {
        if waiters.isEmpty {
            inUse -= 1
        } else {
            waiters.removeFirst().continuation.resume()
        }
    }

    private func enqueue(_ id: UUID, _ continuation: CheckedContinuation<Void, any Error>) {
        // The cancellation handler may already have run and found nothing to remove.
        if Task.isCancelled {
            continuation.resume(throwing: CancellationError())
        } else {
            waiters.append((id, continuation))
        }
    }

    private func removeWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }
}
