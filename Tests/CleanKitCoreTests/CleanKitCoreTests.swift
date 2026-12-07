import Foundation
import Testing
import Observation
@_spi(HostBinding) @testable import CleanKitCore

// A concrete, protocol-conforming view model — the shape library consumers are expected to write.
private enum TestDestination: Equatable {
    case details(Int)
}

private struct TestError: Error {}

@Observable
@MainActor
private final class TestViewModel: NavigableViewModel {
    var navigation: NavigationIntent<TestDestination>?

    // Screen-specific state added directly on the leaf class (the case that failed under inheritance).
    var title = ""
    var feed: Loadable<[Int]> = .idle
}

@MainActor
private final class CountingInteractor: Interactor<TestViewModel> {
    private(set) var prepareCount = 0
    override func prepare() {
        super.prepare()
        prepareCount += 1
    }
}

private final class Flag: @unchecked Sendable {
    var value = false
}

private final class Counter: @unchecked Sendable {
    var value = 0
}

private final class ResultBox: @unchecked Sendable {
    var value: Interactor<TestViewModel>.CompletionResult?
}

private final class BusyLog: @unchecked Sendable {
    var values: [Bool] = []
}

@MainActor
@Test func customStateOnLeafClassIsObserved() {
    let vm = TestViewModel()
    let fired = Flag()
    withObservationTracking { _ = vm.title } onChange: { fired.value = true }
    vm.title = "Home"
    #expect(fired.value, "A stored property declared on the @Observable leaf class must be tracked")
}

@MainActor
@Test func navigationIsObservedAndConsumable() {
    let vm = TestViewModel()
    let interactor = Interactor(viewModel: vm)

    let fired = Flag()
    withObservationTracking { _ = vm.navigation } onChange: { fired.value = true }

    let token = interactor.navigate(to: .details(42))
    #expect(fired.value, "Emitting a navigation intent must invalidate observers of `navigation`")
    #expect(vm.navigation?.token == token)
    #expect(vm.navigation?.destination == .details(42))

    interactor.consumeNavigation(token: token)
    #expect(vm.navigation == nil)
}

@MainActor
@Test func prepareRunsOnlyOncePerInteractor() {
    let interactor = CountingInteractor(viewModel: TestViewModel())

    interactor.prepareIfNeeded()
    interactor.prepareIfNeeded()
    interactor.prepareIfNeeded()

    #expect(interactor.prepareCount == 1, "prepare() must run exactly once regardless of re-appearances")
}

@MainActor
@Test func didAppearAndDidDisappearObserversFire() {
    let interactor = Interactor(viewModel: TestViewModel())
    let token = interactor.navigate(to: .details(1))

    let presented = Flag()
    let dismissed = Flag()
    interactor.observeNavigation(token: token, .didAppear) { presented.value = true }
    interactor.observeNavigation(token: token, .didDisappear) { dismissed.value = true }

    interactor.handleNavigationEvent(.didAppear, for: token)
    #expect(presented.value)
    #expect(!dismissed.value, "didDisappear must not fire on appearance")

    interactor.handleNavigationEvent(.didDisappear, for: token)
    #expect(dismissed.value)
}

@MainActor
@Test func observersAreReleasedAfterDismiss() {
    let interactor = Interactor(viewModel: TestViewModel())
    let token = interactor.navigate(to: .details(1))

    let count = Counter()
    interactor.observeNavigation(token: token, .didAppear) { count.value += 1 }

    interactor.handleNavigationEvent(.didAppear, for: token) // fires (1)
    interactor.handleNavigationEvent(.didDisappear, for: token) // releases the one-shot rules
    interactor.handleNavigationEvent(.didAppear, for: token) // observers gone → no-op

    #expect(count.value == 1)
}

@MainActor
@Test func minimumExposureFiresAfterThreshold() async {
    let interactor = Interactor(viewModel: TestViewModel())
    let token = interactor.navigate(to: .details(1))

    let fired = Flag()
    interactor.observeNavigation(token: token, .minimumExposure(0.05)) { fired.value = true }
    interactor.handleNavigationEvent(.didAppear, for: token)

    try? await Task.sleep(for: .seconds(0.25))
    #expect(fired.value, "minimumExposure must fire once the destination stays long enough")
}

@MainActor
@Test func minimumExposureDoesNotFireIfDismissedEarly() async {
    let interactor = Interactor(viewModel: TestViewModel())
    let token = interactor.navigate(to: .details(1))

    let fired = Flag()
    interactor.observeNavigation(token: token, .minimumExposure(0.25)) { fired.value = true }
    interactor.handleNavigationEvent(.didAppear, for: token)
    interactor.handleNavigationEvent(.didDisappear, for: token) // leaves before the threshold

    try? await Task.sleep(for: .seconds(0.4))
    #expect(!fired.value, "minimumExposure must not fire when the destination leaves early")
}

@MainActor
@Test func asyncTaskIgnoresReentryWhileBusy() async {
    let interactor = Interactor(viewModel: TestViewModel())

    // The first task acquires the busy lock synchronously (before its body runs).
    interactor.asyncTask({ try await Task.sleep(for: .seconds(10)) })

    var result: Interactor<TestViewModel>.CompletionResult?
    interactor.asyncTask({ /* never runs */ }, finally: { result = $0 })

    #expect(result == .ignored)

    interactor.cancelTasks()
}

@MainActor
@Test func asyncTaskIgnoresReentryWhileGateClosed() {
    let interactor = Interactor(viewModel: TestViewModel())
    let gate = TaskGate()
    #expect(gate.tryClose()) // simulate a guarded task already in flight

    var result: Interactor<TestViewModel>.CompletionResult?
    interactor.asyncTask(gate: gate, task: { /* never runs */ }, finally: { result = $0 })

    #expect(result == .ignored)
    #expect(gate.isClosed)
}

@MainActor
@Test func loadDrivesLoadableThroughSuccess() async {
    let vm = TestViewModel()
    let interactor = Interactor(viewModel: vm)

    interactor.load(\.feed) { [1, 2, 3] }
    #expect(vm.feed.isLoading)

    while vm.feed.isLoading { await Task.yield() }
    #expect(vm.feed.value == [1, 2, 3])
}

@MainActor
@Test func loadCapturesErrorInLoadableNotAmbientChannel() async {
    let vm = TestViewModel()
    let interactor = Interactor(viewModel: vm)
    let ambientCalled = Flag()
    interactor.ambientErrorHandler = { _ in ambientCalled.value = true }

    interactor.load(\.feed) { throw TestError() }
    while vm.feed.isLoading { await Task.yield() }

    #expect(vm.feed.error is TestError)
    #expect(!ambientCalled.value, "A Loadable failure must not leak into the interactor's error-handling chain")
}

@MainActor
@Test func loadIgnoresReentryWhileLoading() async {
    let vm = TestViewModel()
    let interactor = Interactor(viewModel: vm)
    let secondRan = Flag()

    interactor.load(\.feed) {
        try await Task.sleep(for: .seconds(10)) // keeps the first load in flight
        return [1]
    }
    interactor.load(\.feed) {
        secondRan.value = true
        return [999]
    }

    await Task.yield()
    #expect(vm.feed.isLoading)
    #expect(!secondRan.value, "A reload must be ignored while a load for the same key path is in flight")

    interactor.cancelTasks()
}

@MainActor
@Test func cancelledLoadResetsToIdle() async {
    let vm = TestViewModel()
    let interactor = Interactor(viewModel: vm)
    let started = Flag()

    interactor.load(\.feed) {
        started.value = true
        try await Task.sleep(for: .seconds(10))
        return [1]
    }
    while !started.value { await Task.yield() }
    #expect(vm.feed.isLoading)

    interactor.cancelTasks()
    while vm.feed.isLoading { await Task.yield() }

    if case .idle = vm.feed {} else {
        Issue.record("A cancelled load must reset the Loadable to .idle")
    }
}

@MainActor
@Test func loadableAccessors() {
    let emptyList: Loadable<[Int]> = .loaded([])
    #expect(emptyList.isLoaded)
    #expect(emptyList.isEmpty)

    let fullList: Loadable<[Int]> = .loaded([1])
    #expect(!fullList.isEmpty)

    let single: Loadable<Int> = .loaded(7)
    #expect(single.value == 7)

    let failed: Loadable<Int> = .failed(TestError())
    #expect(failed.error is TestError)
    #expect(!failed.isLoaded)
}

@MainActor
@Test func cancelTasksCancelsInFlightWork() async {
    let interactor = Interactor(viewModel: TestViewModel())
    let outcome = ResultBox()

    await withCheckedContinuation { (finished: CheckedContinuation<Void, Never>) in
        let started = Flag()
        interactor.asyncTask(gate: TaskGate(), task: {
            started.value = true
            try await Task.sleep(for: .seconds(10)) // long-running; must be cancelled
        }, finally: { result in
            outcome.value = result
            finished.resume()
        })

        Task { @MainActor in
            while !started.value { await Task.yield() }
            interactor.cancelTasks()
        }
    }

    #expect(outcome.value == .cancelled)
}

@MainActor
@Test func releasingInteractorCancelsInFlightWork() async {
    let outcome = ResultBox()
    let started = Flag()

    do {
        let interactor = Interactor(viewModel: TestViewModel())
        interactor.asyncTask(gate: TaskGate(), task: {
            started.value = true
            try await Task.sleep(for: .seconds(10))
        }, finally: { outcome.value = $0 })

        while !started.value { await Task.yield() }
        // `interactor` leaves scope here → deinit must cancel the in-flight task.
    }

    try? await Task.sleep(for: .seconds(0.3))
    #expect(outcome.value == .cancelled)
}

//---------------------
// MARK: Error handling
//---------------------

// The resolution chain is exercised entirely on the interactor's own state (`onError` /
// `ambientErrorHandler`), so these tests carry no shared state and are safe to run in parallel.
@MainActor
private struct ErrorHandlingTests {

    @Test func handleErrorIsNoOpWhenNoHandlersInstalled() {
        let interactor = Interactor(viewModel: TestViewModel())

        // With neither a per-bind nor an ambient handler, the error is dropped — this must be a
        // safe no-op and never trap.
        interactor.handleError(TestError())
    }

    @Test func perBindHandlerTakesPriorityAndShortCircuits() {
        let interactor = Interactor(viewModel: TestViewModel())

        var caught: Error?
        interactor.onError = { caught = $0; return true }
        var ambientCalled = false
        interactor.ambientErrorHandler = { _ in ambientCalled = true }

        interactor.handleError(TestError())

        #expect(caught is TestError, "The per-bind handler must receive the error")
        #expect(!ambientCalled, "A handled per-bind error must not fall through to the ambient handler")
    }

    @Test func perBindHandlerCanDeclineAndFallThroughToAmbient() {
        let interactor = Interactor(viewModel: TestViewModel())

        interactor.onError = { _ in false } // declines: not handled
        var ambientCaught: Error?
        interactor.ambientErrorHandler = { ambientCaught = $0 }

        interactor.handleError(TestError())

        #expect(ambientCaught is TestError, "A declined per-bind error must fall through to the ambient handler")
    }

    @Test func ambientHandlerUsedWhenNoPerBindHandler() {
        let interactor = Interactor(viewModel: TestViewModel())

        var ambientCaught: Error?
        interactor.ambientErrorHandler = { ambientCaught = $0 }

        interactor.handleError(TestError())

        #expect(ambientCaught is TestError)
    }

    @Test func declinedErrorWithNoAmbientHandlerIsDropped() {
        let interactor = Interactor(viewModel: TestViewModel())

        var consulted = false
        interactor.onError = { _ in consulted = true; return false } // declines, and no ambient handler installed

        // The declined error has nowhere left to go; this must be a safe no-op.
        interactor.handleError(TestError())

        #expect(consulted, "The per-bind handler must still be consulted even when it declines")
    }

    @Test func asyncTaskFailureRoutesThroughErrorHierarchy() async {
        let vm = TestViewModel()
        let interactor = Interactor(viewModel: vm)

        let caught = Flag()
        interactor.onError = { _ in caught.value = true; return true }

        await withCheckedContinuation { continuation in
            interactor.asyncTask(gate: TaskGate(), task: { throw TestError() }, finally: { result in
                #expect(result == .failed)
                continuation.resume()
            })
        }

        #expect(caught.value, "An asyncTask failure with no explicit onFailure must route through handleError")
    }
}


//--------------------
// MARK: Busy handling
//--------------------

// Like the error tests, the resolution chain runs entirely on the interactor's own state
// (`onBusy` / `ambientBusyHandler`), so these carry no shared state and are parallel-safe.
@MainActor
private struct BusyHandlingTests {

    @Test func handleBusyIsNoOpWhenNoHandlersInstalled() {
        let interactor = Interactor(viewModel: TestViewModel())

        // With neither handler set, the transition is simply not surfaced — must be a safe no-op.
        interactor.handleBusy(true)
    }

    @Test func perBindBusyHandlerTakesPriority() {
        let interactor = Interactor(viewModel: TestViewModel())

        var perBind: Bool?
        interactor.onBusy = { perBind = $0 }
        var ambientCalled = false
        interactor.ambientBusyHandler = { _ in ambientCalled = true }

        interactor.handleBusy(true)

        #expect(perBind == true, "The per-bind busy handler must receive the state")
        #expect(!ambientCalled, "The per-bind handler must take priority over the ambient one")
    }

    @Test func ambientBusyHandlerUsedWhenNoPerBind() {
        let interactor = Interactor(viewModel: TestViewModel())

        var received: Bool?
        interactor.ambientBusyHandler = { received = $0 }

        interactor.handleBusy(true)

        #expect(received == true)
    }

    @Test func asyncTaskReportsBusyTrueThenFalse() async {
        let interactor = Interactor(viewModel: TestViewModel())
        let log = BusyLog()
        interactor.ambientBusyHandler = { log.values.append($0) }

        interactor.asyncTask({ /* quick no-op */ })
        while log.values.count < 2 { await Task.yield() }

        #expect(log.values == [true, false], "A task must flip the interactor busy while it runs, then idle")
        #expect(!interactor.isBusy, "The interactor must no longer be busy once the task finishes")
    }
}

@MainActor
@Test func asyncTaskRunsAndReopensGate() async {
    let interactor = Interactor(viewModel: TestViewModel())
    let gate = TaskGate()
    let didRun = Flag()

    await withCheckedContinuation { continuation in
        interactor.asyncTask(gate: gate, task: { didRun.value = true }, finally: { result in
            #expect(result == .succeed)
            continuation.resume()
        })
    }

    #expect(didRun.value)
    #expect(!gate.isClosed, "The gate must reopen once the task finishes")
}

@MainActor
private final class IsolatedInteractor: Interactor<TestViewModel> {
    let center = NotificationCenter()
    override var notificationCenter: NotificationCenter { center }
}

@MainActor
@Test func notificationsAreObservedOnTheInteractorsCenter() async {
    let interactor = IsolatedInteractor(viewModel: TestViewModel())
    let name = Notification.Name("CleanKitTests.isolated")
    let received = Counter()
    interactor.observe(name) { _ in received.value += 1 }

    NotificationCenter.default.post(name: name, object: nil)
    interactor.center.post(name: name, object: nil)
    // Delivered asynchronously on the main actor: let it run, then a little more for a stray delivery.
    for _ in 0..<50 where received.value == 0 {
        try? await Task.sleep(for: .milliseconds(10))
    }
    try? await Task.sleep(for: .milliseconds(50))

    #expect(received.value == 1, "Only the interactor's own center is observed")
}

@MainActor
@Test func notificationsAreDeliveredAfterThePostReturns() async {
    let interactor = IsolatedInteractor(viewModel: TestViewModel())
    let name = Notification.Name("CleanKitTests.deferred")
    let received = Counter()
    interactor.observe(name) { _ in received.value += 1 }

    interactor.center.post(name: name, object: nil)
    #expect(received.value == 0, "A notification posted on the main actor must not be handled before the post returns")

    for _ in 0..<50 where received.value == 0 {
        try? await Task.sleep(for: .milliseconds(10))
    }
    #expect(received.value == 1)
}

@MainActor
@Test func releasingInteractorRemovesItsNotificationObservers() async {
    let center = NotificationCenter()
    let name = Notification.Name("CleanKitTests.released")
    let received = Counter()

    do {
        let interactor = CenterInteractor(viewModel: TestViewModel(), center: center)
        interactor.observe(name) { _ in received.value += 1 }
        // `interactor` leaves scope here → its observer must leave the center.
    }

    center.post(name: name, object: nil)
    try? await Task.sleep(for: .milliseconds(100))
    #expect(received.value == 0, "A released interactor must no longer observe notifications")
}

@MainActor
@Test func asyncSequenceElementsAreHandled() async {
    let interactor = Interactor(viewModel: TestViewModel())
    let (stream, continuation) = AsyncStream.makeStream(of: Int.self)
    var received = [Int]()
    interactor.observe(stream) { received.append($0) }

    continuation.yield(1)
    continuation.yield(2)
    continuation.finish()
    for _ in 0..<50 where received.count < 2 {
        try? await Task.sleep(for: .milliseconds(10))
    }
    #expect(received == [1, 2])
}

@MainActor
@Test func cancelTasksStopsAsyncSequenceObservation() async {
    let interactor = Interactor(viewModel: TestViewModel())
    let (stream, continuation) = AsyncStream.makeStream(of: Int.self)
    var received = [Int]()
    interactor.observe(stream) { received.append($0) }

    continuation.yield(1)
    for _ in 0..<50 where received.isEmpty {
        try? await Task.sleep(for: .milliseconds(10))
    }
    interactor.cancelTasks()
    await Task.yield()
    continuation.yield(2)
    try? await Task.sleep(for: .milliseconds(100))

    #expect(received == [1], "No element must be handled once the observation is cancelled")
}

@MainActor
@Test func releasingInteractorStopsAsyncSequenceObservation() async {
    let (stream, continuation) = AsyncStream.makeStream(of: Int.self)
    let terminated = Flag()
    continuation.onTermination = { _ in terminated.value = true }

    do {
        let interactor = Interactor(viewModel: TestViewModel())
        interactor.observe(stream) { _ in }
        await Task.yield()
        // `interactor` leaves scope here → deinit must cancel the iteration.
    }

    for _ in 0..<50 where !terminated.value {
        try? await Task.sleep(for: .milliseconds(10))
    }
    #expect(terminated.value, "A released interactor must stop iterating its sequences")
}

@MainActor
@Test func asyncSequenceFailureRoutesThroughErrorHierarchy() async {
    let interactor = Interactor(viewModel: TestViewModel())
    let (stream, continuation) = AsyncThrowingStream.makeStream(of: Int.self)
    let caught = Flag()
    interactor.onError = { _ in caught.value = true; return true }
    interactor.observe(stream) { _ in }

    continuation.finish(throwing: TestError())
    for _ in 0..<50 where !caught.value {
        try? await Task.sleep(for: .milliseconds(10))
    }
    #expect(caught.value, "An error thrown by an observed sequence must route through handleError")
}

@MainActor
private final class CenterInteractor: Interactor<TestViewModel> {
    let center: NotificationCenter
    init(viewModel: TestViewModel, center: NotificationCenter) {
        self.center = center
        super.init(viewModel: viewModel)
    }
    override var notificationCenter: NotificationCenter { center }
}
