import Foundation

@MainActor
open class Interactor<V: ViewModel> {
    
    /// The associated view model.
    public let viewModel: V
    
    public init(viewModel: V) {
        self.viewModel = viewModel
    }

    deinit {
        cancellationBag.cancelAll()
    }
    
    /// Prepares the interactor. Override this function to perform any
    /// additional setup, initialize content...
    open func prepare() {
    }

    /// Calls `prepare()` once per interactor lifetime, ignoring subsequent invocations.
    /// Invoked by the host binding (e.g. on the bound view's `onAppear`).
    public func prepareIfNeeded() {
        guard !hasPrepared else { return }
        hasPrepared = true
        prepare()
    }
    
    
    //----------------------
    // MARK: Throwing tasks
    //----------------------
    
    /// Runs a synchronous throwing block, routing any thrown error through the interactor's
    /// error handling.
    ///
    /// If `block` throws, the error is forwarded to `handleError(_:)` (the interactor's error-handling
    /// chain) and then to `onFailure`, if provided. Use this to keep `do`/`catch` boilerplate out of
    /// views for synchronous work; for asynchronous work, use one of the `asyncTask(...)` functions
    /// instead.
    ///
    /// - Parameter block: The throwing work to perform.
    /// - Parameter onFailure: An optional closure called with the error after it has been handled.
    public func performThrowable(_ block: () throws -> Void, onFailure: ((Error) -> Void)? = nil) {
        do {
            try block()
        }
        catch {
            handleError(error)
            onFailure?(error)
        }
    }

    /// Handles an error by resolving it through the interactor's error-handling chain.
    ///
    /// This is the single funnel every error flows through when no explicit `onFailure` handler is
    /// provided (`performThrowable`, `asyncTask`, gated tasks…). Resolution happens in order:
    ///
    /// 1. The per-bind handler passed to `bind(_:onError:)`, if any. Returning `true` marks the error
    ///    as handled and stops here; returning `false` lets it fall through.
    /// 2. The ambient handler inherited from the environment, installed with `onInteractorError(_:)`
    ///    on an ancestor view, if any.
    ///
    /// If neither handles the error, it is dropped. Install at least one handler (or override this
    /// function) to surface errors.
    ///
    /// Override to customize how errors are handled — e.g. logging, mapping to domain-specific states,
    /// or routing to a different surface.
    ///
    /// - Parameter error: The error to handle.
    open func handleError(_ error: Error) {
        if let onError, onError(error) { return }
        ambientErrorHandler?(error)
    }

    /// The interactor's ambient busy state, driven by `asyncTask(_:onFailure:finally:)`.
    ///
    /// Doubles as the re-entrancy lock for that overload (a task is ignored while busy) and, on every
    /// change, notifies the busy handlers so a view can reflect it.
    public private(set) var isBusy = false

    /// Reports a busy transition through the interactor's busy-handling chain.
    ///
    /// Resolution mirrors `handleError(_:)`: the per-bind handler from `bind(_:onBusy:)` takes priority
    /// and, when absent, the ambient handler installed with `onInteractorBusy(_:)` on an ancestor view
    /// is used. If neither is set, the transition is simply not surfaced.
    ///
    /// - Parameter isBusy: Whether a task is now in flight.
    open func handleBusy(_ isBusy: Bool) {
        if let onBusy {
            onBusy(isBusy)
            return
        }
        ambientBusyHandler?(isBusy)
    }


    //-------------------
    // MARK: Async tasks
    //-------------------
    
    /// All asynchronous tasks (like API calls etc.) should always be implemented as synchronous
    /// functions in interactors, because we do not want to handle `async/await` or `Task` statements
    /// in views. You can implement them by calling one of the `asyncTask()` functions,
    /// that return immediately, in combination with a completion handler for legacy compatibility
    /// and testing purposes. These completion handlers should always be executed once (and only once),
    /// and contain a `CompletionResult` indicating the state of the task
    /// (`.succeed`, `.failed`, `.ignored` or `.cancelled`).
    ///
    /// Tasks are cancelled automatically when the interactor is torn down (or via `cancelTasks()`).
    /// Long-running work should check `Task.isCancelled` / use cancellation-aware APIs to stop early.
    public enum CompletionResult: Equatable, Sendable {
        /// The task has successfully completed.
        case succeed
        /// The task failed.
        case failed
        /// The task was ignored because another one was already running with the same gate.
        case ignored
        /// The task was cancelled before it could finish (e.g. the interactor was torn down).
        case cancelled
    }
    
    public typealias CompletionHandler = (CompletionResult) -> Void
    
    /// Performs an asynchronous task, locked by the interactor's ambient busy flag.
    ///
    /// While the task runs the interactor is marked busy; a second call is ignored until it finishes.
    /// Busy transitions are reported to the busy handlers (`bind(_:onBusy:)` and, failing that,
    /// `onInteractorBusy(_:)`) so a view can drive a spinner or overlay.
    ///
    /// - Parameter task: The task to perform.
    /// - Parameter onFailure: A closure performed when an error is encountered during
    /// the task execution. When this parameter is `nil` the error is forwarded to
    /// `handleError(_:)` (the interactor's error-handling chain).
    /// - Parameter finally: A closure performed when the task has completed or failed.
    ///
    /// - Note: The task won't be executed if the interactor is already busy.
    public func asyncTask(_ task: @escaping () async throws -> Void, onFailure: ((Error) -> Void)? = nil, finally: CompletionHandler? = nil) {
        asyncTask(
            lockGetter: { [weak self] in
                self?.isBusy ?? false
            },
            lockSetter: { [weak self] value in
                guard let self else { return }
                isBusy = value
                handleBusy(value)
            },
            task: task,
            onFailure: onFailure,
            finally: finally
        )
    }
    
    /// Performs an asynchronous task using a custom lock.
    ///
    /// - Parameter lockGetter: A closure returning the current lock value.
    /// - Parameter lockSetter: A closure for updating the lock value.
    /// - Parameter task: The task to perform.
    /// - Parameter onFailure: A closure performed when an error is encountered during
    /// the task execution. When this parameter is `nil` the error is forwarded to
    /// `handleError(_:)` (the interactor's error-handling chain).
    /// - Parameter finally: A closure performed when the task has completed or failed.
    ///
    /// - Note: The task won't be executed if the lock is already set.
    public func asyncTask(
        lockGetter: @escaping () -> Bool,
        lockSetter: @escaping (Bool) -> Void,
        task: @escaping () async throws -> Void,
        onFailure: ((Error) -> Void)? = nil,
        finally: CompletionHandler? = nil
    ) {
        guard !lockGetter() else {
            finally?(.ignored)
            return
        }
        lockSetter(true)

        let id = UUID()
        let handle = Task { @MainActor [weak self] in
            defer {
                lockSetter(false)
                self?.cancellationBag.remove(id)
            }

            do {
                try await task()
                finally?(.succeed)
            }
            catch {
                if Task.isCancelled {
                    finally?(.cancelled)
                } else if let onFailure {
                    onFailure(error)
                    finally?(.failed)
                } else {
                    self?.handleError(error)
                    finally?(.failed)
                }
            }
        }
        cancellationBag.insert(id, handle)
    }
    
    /// Performs an asynchronous task guarded by a custom gate.
    ///
    /// - Parameter gate: The `TaskGate` guarding the task.
    /// - Parameter task: The task to perform.
    /// - Parameter finally: A closure performed when the task has completed or failed.
    ///
    /// - Note: The task won't be executed if the gate is already closed.
    public func asyncTask(gate: TaskGate, task: @escaping () async throws -> Void, finally: CompletionHandler? = nil) {

        guard gate.tryClose() else {
            finally?(.ignored)
            return
        }

        let id = UUID()
        let handle = Task { @MainActor [weak self] in
            defer {
                gate.open()
                self?.cancellationBag.remove(id)
            }

            do {
                try await task()
                finally?(.succeed)
            }
            catch {
                if Task.isCancelled {
                    finally?(.cancelled)
                } else {
                    self?.handleError(error)
                    finally?(.failed)
                }
            }
        }
        cancellationBag.insert(id, handle)
    }

    /// Performs an asynchronous task guarded by a gate identified by a given key.
    ///
    /// - Parameter gateKey: The key identifying the gate to use.
    /// - Parameter task: The task to perform.
    /// - Parameter finally: A closure performed when the task has completed or failed.
    ///
    /// - Note: The task won't be executed if the gate is already closed.
    public func asyncTask(gateKey: String, task: @escaping () async throws -> Void, finally: CompletionHandler? = nil) {
        asyncTask(gate: keyedGates[gateKey], task: task, finally: finally)
    }
    
    /// Cancels every in-flight task started via `asyncTask`.
    public func cancelTasks() {
        cancellationBag.cancelAll()
    }


    //------------------------
    // MARK: Loadable content
    //------------------------

    /// Loads a single piece of content into a `Loadable` property of the view model.
    ///
    /// Drives the state machine automatically: `.loading` → `.loaded` on success, `.failed` on error.
    /// Unlike `asyncTask`, the error is captured in the `Loadable` itself and is **not** forwarded to
    /// the interactor's error-handling chain. Each `Loadable` property is gated independently, so a reload while a
    /// load for the same key path is already in flight is ignored; different properties load in parallel.
    /// If cancelled (e.g. the interactor is torn down), the property is reset to `.idle`.
    ///
    /// - Parameter keyPath: The view model's `Loadable` property to drive.
    /// - Parameter task: The asynchronous work producing the content.
    public func load<T>(_ keyPath: ReferenceWritableKeyPath<V, Loadable<T>>, task: @escaping () async throws -> T) {
        let gate = loadGates[keyPath]
        guard gate.tryClose() else { return }

        viewModel[keyPath: keyPath] = .loading

        let id = UUID()
        let handle = Task { @MainActor [weak self] in
            guard let self else { return }
            
            defer {
                gate.open()
                cancellationBag.remove(id)
            }

            do {
                let value = try await task()
                viewModel[keyPath: keyPath] = .loaded(value)
            }
            catch {
                viewModel[keyPath: keyPath] = Task.isCancelled ? .idle : .failed(error)
            }
        }
        cancellationBag.insert(id, handle)
    }
    
    
    //---------------------------------------------
    // MARK: Observing notifications & sequences
    //---------------------------------------------

    /// The center the notifications are observed on: `.default`, unless a subclass gives its
    /// own — a test isolating the notifications its app posts.
    open var notificationCenter: NotificationCenter {
        .default
    }

    /// Observes a given notification, on `notificationCenter`.
    ///
    /// The observation lasts as long as the interactor.
    ///
    /// - Parameter name: The notification name to observe.
    /// - Parameter object: The filtering target object.
    /// - Parameter handler: The callback to perform.
    ///
    /// - Note: The `handler` is always performed on the main actor, asynchronously — even for a
    /// notification posted on the main actor, it runs after the post returns.
    public func observe(_ name: Notification.Name, for object: AnyObject? = nil, handler: @escaping @MainActor (Notification) -> Void) {
        let center = notificationCenter
        let token = center.addObserver(forName: name, object: object, queue: nil) { notification in
            // `Notification` is not `Sendable` (its `userInfo` holds `Any`); it is handed over to
            // the main actor once, and never touched again on the posting thread.
            nonisolated(unsafe) let notification = notification
            Task { @MainActor in
                handler(notification)
            }
        }
        retain(NotificationObservation(center: center, token: token))
    }

    /// Observes a set of notifications, on `notificationCenter`.
    ///
    /// - Parameter names: The notification names to observe.
    /// - Parameter object: The filtering target object.
    /// - Parameter handler: The callback to perform.
    ///
    /// - Note: The `handler` is always performed on the main actor, asynchronously.
    public func observe(_ names: Notification.Name..., for object: AnyObject? = nil, handler: @escaping @MainActor (Notification) -> Void) {
        for name in names {
            observe(name, for: object, handler: handler)
        }
    }

    /// Observes an asynchronous sequence, performing `handler` with each of its elements.
    ///
    /// The iteration is an interactor task: it stops with `cancelTasks()` and when the interactor
    /// is torn down. An error thrown by the sequence is forwarded to `handleError(_:)`.
    ///
    /// - Parameter sequence: The sequence to observe.
    /// - Parameter handler: The callback to perform, on the main actor, with each element.
    public func observe<S: AsyncSequence & Sendable>(_ sequence: S, handler: @escaping @MainActor (S.Element) -> Void) {
        let id = UUID()
        let handle = Task { @MainActor [weak self] in
            defer { self?.cancellationBag.remove(id) }
            do {
                for try await element in sequence {
                    handler(element)
                }
            }
            catch {
                if !Task.isCancelled {
                    self?.handleError(error)
                }
            }
        }
        cancellationBag.insert(id, handle)
    }


    //-------------------
    // MARK: Host binding
    //-------------------

    // Used by the layer binding the interactor to a UI (`bind(_:)`, another platform's bridge, a
    // test), not by the interactor itself: `bind(_:)` resets the handlers each time the view appears.

    /// Keeps a subscription alive as long as the interactor: the subscription is released — and so
    /// expected to end itself — when the interactor is. Lets a platform layer add its own kinds of
    /// observation (e.g. Combine publishers) without storage in the core.
    ///
    /// - Parameter subscription: The object ending the subscription on its release.
    public func retain(_ subscription: AnyObject) {
        subscriptions.append(subscription)
    }

    /// The per-bind error handler, consulted first by `handleError(_:)`. Return `true` to mark an
    /// error as handled, `false` to let it fall through to `ambientErrorHandler`.
    public var onError: ((Error) -> Bool)?

    /// The ambient error handler (installed on an ancestor by the host), the last of the chain.
    public var ambientErrorHandler: ((Error) -> Void)?

    /// The per-bind busy handler. When set, it takes priority over `ambientBusyHandler`.
    public var onBusy: ((Bool) -> Void)?

    /// The ambient busy handler (installed on an ancestor by the host).
    public var ambientBusyHandler: ((Bool) -> Void)?

    /// Delivers a lifecycle event of a presented destination, firing the observers registered with
    /// `observeNavigation(token:_:_:)`. Called by the host as it presents and dismisses destinations.
    ///
    /// - Parameter event: The event (`.didAppear` or `.didDisappear`).
    /// - Parameter token: The token of the navigation intent being presented.
    public func handleNavigationEvent(_ event: NavigationEvent, for token: NavigationToken) {
        switch event {

            case .didAppear:
                guard var rules = navigationObservers[token] else { return }
                for index in rules.indices where !rules[index].hasFired {
                    switch rules[index].event {

                        case .didAppear:
                            rules[index].hasFired = true
                            rules[index].handler()

                        case .minimumExposure(let duration):
                            // Fire once the destination has stayed on screen for `duration`.
                            // `.didDisappear` cancels this timer, so an early exit never fires.
                            let ruleID = rules[index].id
                            let timer = Task { @MainActor [weak self] in
                                try? await Task.sleep(for: .seconds(duration))
                                guard !Task.isCancelled else { return }
                                self?.fireExposure(ruleID, for: token)
                            }
                            exposureTimers[token, default: []].append(timer)

                        case .didDisappear:
                            break
                    }
                }
                navigationObservers[token] = rules

            case .didDisappear:
                // The destination is no longer exposed: cancel pending exposure timers...
                exposureTimers[token]?.forEach { $0.cancel() }
                exposureTimers[token] = nil
                // ...fire the dismissal observers...
                navigationObservers[token]?
                    .filter { !$0.hasFired }
                    .forEach { if case .didDisappear = $0.event { $0.handler() } }
                // ...and drop the one-shot rules now that this presentation is over.
                navigationObservers[token] = nil

            case .minimumExposure:
                break // Only meaningful as a rule descriptor, never delivered as a live event.
        }
    }


    
    //---------------
    // MARK: Private
    //---------------
    
    private struct NavigationHandler {
        let id = UUID()
        let event: NavigationEvent
        let handler: () -> Void
        var hasFired = false
    }
    
    private let cancellationBag = CancellationBag()
    private var keyedGates = TaskGateMap<String>()
    private var loadGates = TaskGateMap<AnyKeyPath>()
    private var navigationObservers = [NavigationToken: [NavigationHandler]]()
    private var exposureTimers = [NavigationToken: [Task<Void, Never>]]()
    /// The subscriptions kept alive with the interactor; released (ending themselves) with it.
    private var subscriptions: [AnyObject] = []
    private var hasPrepared = false

    private func fireExposure(_ ruleID: UUID, for token: NavigationToken) {
        guard var rules = navigationObservers[token],
              let index = rules.firstIndex(where: { $0.id == ruleID }),
              !rules[index].hasFired
        else { return }

        rules[index].hasFired = true
        let handler = rules[index].handler
        navigationObservers[token] = rules
        handler()
    }
}

extension Interactor {
    
    /// Updates the navigation state to a given destination.
    ///
    /// - Parameter destination: The target destination.
    ///
    /// - Returns: A `NavigationToken` identifying this intent, used to observe the destination's
    /// lifecycle via `observe(_:_:_:)`.
    ///
    /// - Note: The navigation binding clears the `navigation` state automatically. Register any
    /// lifecycle observers right after calling this, using the returned token.
    @discardableResult
    public func navigate(to destination: V.Destination) -> NavigationToken where V: NavigableViewModel {
        let intent = NavigationIntent(destination: destination)
        viewModel.navigation = intent
        return intent.token
    }

    /// Clears the navigation intent, assuming it's been handled.
    ///
    /// - Parameter token: The navigation intent's token.
    public func consumeNavigation(token: NavigationToken) where V: NavigableViewModel {
        guard let intent = viewModel.navigation, intent.token == token else { return }
        viewModel.navigation = nil
    }

    /// Observes a lifecycle event for a presented destination.
    ///
    /// Register observers right after `navigate(to:)`, using the token it returns. Each observer is
    /// one-shot and is released once the destination is dismissed.
    ///
    /// - Parameter token: The `NavigationToken` returned by `navigate(to:)`.
    /// - Parameter event: The `NavigationEvent` to observe.
    /// - Parameter handler: The closure to perform when the event is triggered.
    public func observeNavigation(token: NavigationToken, _ event: NavigationEvent, _ handler: @escaping () -> Void) where V: NavigableViewModel {
        let rule = NavigationHandler(event: event, handler: handler)
        navigationObservers[token, default: []].append(rule)
    }
}

/// A notification observer, removed from its center as it is released.
private final class NotificationObservation {

    init(center: NotificationCenter, token: any NSObjectProtocol) {
        self.center = center
        self.token = token
    }

    deinit {
        center.removeObserver(token)
    }


    //---------------
    // MARK: Private
    //---------------

    private let center: NotificationCenter
    private let token: any NSObjectProtocol
}
