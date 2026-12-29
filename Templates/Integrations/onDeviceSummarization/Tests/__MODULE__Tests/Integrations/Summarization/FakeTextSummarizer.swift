import __MODULE__Core
import Foundation
import os

actor FakeTextSummarizer: TextSummarizing {
    struct RecordedRequest: Sendable, Equatable {
        let text: String
        let localeIdentifier: String
    }

    private enum RequestSlot {
        case waiting(CheckedContinuation<SummaryProposal, any Error>)
        case resolved(Result<SummaryProposal, any Error>)
    }

    nonisolated let configuration: SummarizationConfiguration
    private let ignoreCancellation: Bool
    nonisolated private let availabilityResolver: OSAllocatedUnfairLock<@Sendable (Locale) -> SummarizationAvailability>

    private(set) var receivedRequests: [RecordedRequest] = []
    private(set) var cancelledRequestIndices: Set<Int> = []

    private var slots: [Int: RequestSlot] = [:]
    private var requestWaiters: [Int: [CheckedContinuation<Void, Never>]] = [:]
    private var cancellationWaiters: [Int: [CheckedContinuation<Void, Never>]] = [:]

    init(
        configuration: SummarizationConfiguration = SummarizationConfiguration(),
        availability: SummarizationAvailability = .available,
        ignoreCancellation: Bool = false
    ) {
        self.configuration = configuration
        self.ignoreCancellation = ignoreCancellation
        self.availabilityResolver = OSAllocatedUnfairLock(
            initialState: { _ in availability }
        )
    }

    init(
        configuration: SummarizationConfiguration = SummarizationConfiguration(),
        availabilityResolver: @escaping @Sendable (Locale) -> SummarizationAvailability,
        ignoreCancellation: Bool = false
    ) {
        self.configuration = configuration
        self.ignoreCancellation = ignoreCancellation
        self.availabilityResolver = OSAllocatedUnfairLock(initialState: availabilityResolver)
    }

    nonisolated func checkAvailability(for locale: Locale) -> SummarizationAvailability {
        availabilityResolver.withLock { resolver in
            resolver(locale)
        }
    }

    nonisolated func setAvailability(_ availability: SummarizationAvailability) {
        availabilityResolver.withLock { resolver in
            resolver = { _ in availability }
        }
    }

    var requestCount: Int {
        receivedRequests.count
    }

    func request(at index: Int) -> RecordedRequest? {
        guard receivedRequests.indices.contains(index) else { return nil }
        return receivedRequests[index]
    }

    func waitForRequest(index: Int) async {
        if receivedRequests.count > index {
            return
        }
        await withCheckedContinuation { continuation in
            requestWaiters[index, default: []].append(continuation)
        }
    }

    func waitForCancellation(requestIndex index: Int) async {
        if cancelledRequestIndices.contains(index) {
            return
        }
        await withCheckedContinuation { continuation in
            cancellationWaiters[index, default: []].append(continuation)
        }
    }

    func resume(
        requestIndex index: Int,
        with result: Result<SummaryProposal, any Error>
    ) {
        switch slots[index] {
        case .waiting(let continuation):
            slots[index] = .resolved(result)
            continuation.resume(with: result)
        case .resolved:
            return
        case nil:
            slots[index] = .resolved(result)
        }
    }

    func summarize(_ text: String, locale: Locale) async throws -> SummaryProposal {
        let index = registerRequest(text: text, locale: locale)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.attachContinuation(continuation, for: index)
            }
        } onCancel: {
            Task {
                await self.handleCancellation(for: index)
            }
        }
    }

    private func registerRequest(text: String, locale: Locale) -> Int {
        let index = receivedRequests.count
        receivedRequests.append(
            RecordedRequest(text: text, localeIdentifier: locale.identifier)
        )
        if let waiters = requestWaiters.removeValue(forKey: index) {
            for waiter in waiters {
                waiter.resume()
            }
        }
        return index
    }

    private func attachContinuation(
        _ continuation: CheckedContinuation<SummaryProposal, any Error>,
        for index: Int
    ) {
        switch slots[index] {
        case .resolved(let result):
            continuation.resume(with: result)
        case .waiting:
            return
        case nil:
            if Task.isCancelled && !ignoreCancellation {
                let failure: Result<SummaryProposal, any Error> = .failure(CancellationError())
                slots[index] = .resolved(failure)
                continuation.resume(with: failure)
            } else {
                slots[index] = .waiting(continuation)
            }
        }
    }

    private func handleCancellation(for index: Int) {
        cancelledRequestIndices.insert(index)
        if let waiters = cancellationWaiters.removeValue(forKey: index) {
            for waiter in waiters {
                waiter.resume()
            }
        }

        guard !ignoreCancellation else { return }

        let failure: Result<SummaryProposal, any Error> = .failure(CancellationError())
        switch slots[index] {
        case .waiting(let continuation):
            slots[index] = .resolved(failure)
            continuation.resume(with: failure)
        case .resolved:
            return
        case nil:
            slots[index] = .resolved(failure)
        }
    }
}
