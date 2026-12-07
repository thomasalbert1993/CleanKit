#if canImport(SwiftUI)
import Foundation
import Testing
import Observation
import SwiftUI
import Combine
import CleanKit

private struct TestError: Error {}

@Observable
@MainActor
private final class TestViewModel: ViewModel {
    var feed: Loadable<[Int]> = .idle
}

private final class Counter: @unchecked Sendable {
    var value = 0
}

@MainActor
@Test func loadableViewResolvesForAllVariants() {
    // Collection, with the empty: override (only available where Value: Collection).
    let list: Loadable<[Int]> = .loaded([1, 2, 3])
    _ = LoadableView(list) { items in Text("\(items.count)") } empty: { Text("empty") }.body

    // Collection, relying on default loading/failed and no empty:.
    _ = LoadableView(list) { items in Text("\(items.count)") }.body

    // Single element (no empty: available), failed state.
    let single: Loadable<Int> = .failed(TestError())
    _ = LoadableView(single) { value in Text("\(value)") }.body

    // Idle with fully custom chrome.
    let idle: Loadable<Int> = .idle
    _ = LoadableView(idle) { Text("\($0)") } loading: { Text("…") } failed: { _ in Text("err") }.body
}

@MainActor
@Test func publishersAreObservedWhileTheInteractorLives() async {
    let subject = PassthroughSubject<Int, Never>()
    let received = Counter()

    do {
        let interactor = Interactor(viewModel: TestViewModel())
        interactor.observe(subject, dropFirst: false) { received.value += $0 }

        subject.send(1)
        for _ in 0..<50 where received.value == 0 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(received.value == 1)
        // `interactor` leaves scope here → its subscription must end.
    }

    subject.send(10)
    try? await Task.sleep(for: .milliseconds(100))
    #expect(received.value == 1, "A released interactor must no longer observe its publishers")
}
#endif
