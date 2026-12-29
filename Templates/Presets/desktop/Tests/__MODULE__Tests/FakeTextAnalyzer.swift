import __MODULE__Core
import Foundation

actor FakeTextAnalyzer: TextAnalyzing {
    nonisolated let configuration: TextAnalysisConfiguration
    private let ignoreCancellation: Bool

    private enum RequestSlot {
        case waiting(CheckedContinuation<TextAnalysisResult, any Error>)
        case resolved(Result<TextAnalysisResult, any Error>)
    }

    private(set) var receivedInputs: [String] = []
    private(set) var cancelledRequestIndices: Set<Int> = []

    private var slots: [Int: RequestSlot] = [:]
    private var requestWaiters: [Int: [CheckedContinuation<Void, Never>]] = [:]
    private var cancellationWaiters: [Int: [CheckedContinuation<Void, Never>]] = [:]

    init(
        configuration: TextAnalysisConfiguration = TextAnalysisConfiguration(),
        ignoreCancellation: Bool = false
    ) {
        self.configuration = configuration
        self.ignoreCancellation = ignoreCancellation
    }

    var requestCount: Int {
        receivedInputs.count
    }

    func input(at index: Int) -> String? {
        guard receivedInputs.indices.contains(index) else { return nil }
        return receivedInputs[index]
    }

    func waitForRequest(index: Int) async {
        if receivedInputs.count > index {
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
        with result: Result<TextAnalysisResult, any Error>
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

    func analyze(_ text: String) async throws -> TextAnalysisResult {
        let index = registerRequest(text)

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

    private func registerRequest(_ text: String) -> Int {
        let index = receivedInputs.count
        receivedInputs.append(text)
        if let waiters = requestWaiters.removeValue(forKey: index) {
            for waiter in waiters {
                waiter.resume()
            }
        }
        return index
    }

    private func attachContinuation(
        _ continuation: CheckedContinuation<TextAnalysisResult, any Error>,
        for index: Int
    ) {
        switch slots[index] {
        case .resolved(let result):
            continuation.resume(with: result)
        case .waiting:
            return
        case nil:
            if Task.isCancelled && !ignoreCancellation {
                let failure: Result<TextAnalysisResult, any Error> = .failure(CancellationError())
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

        let failure: Result<TextAnalysisResult, any Error> = .failure(CancellationError())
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
