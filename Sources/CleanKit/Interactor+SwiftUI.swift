#if canImport(SwiftUI)
import SwiftUI
@_spi(HostBinding) import CleanKitCore

extension View {

    /// Binds an interactor to the view, driving its lifecycle.
    ///
    /// Attach this to the root of a view to connect it to its interactor. When the view appears, the
    /// optional `setup` closure runs first, then `prepareIfNeeded()` is invoked so the interactor
    /// prepares exactly once per lifetime.
    ///
    /// - Parameter interactor: The interactor to bind to the view.
    /// - Parameter setup: An optional closure to configure the interactor before it prepares, called
    /// on the view's `onAppear`.
    /// - Parameter onError: An optional per-bind error handler, consulted by the interactor before the
    /// ambient `onInteractorError(_:)` handler. Return `true` if you handled the error, or `false` to
    /// let it propagate down the chain.
    /// - Parameter onBusy: An optional per-bind busy handler, called with the interactor's busy state
    /// as it changes. When provided it takes priority over the ambient `onInteractorBusy(_:)` handler.
    ///
    /// - Returns: A view bound to the given interactor.
    public func bind<V: ViewModel, I: Interactor<V>>(
        _ interactor: I,
        setup: ((I) -> Void)? = nil,
        onError: ((Error) -> Bool)? = nil,
        onBusy: ((Bool) -> Void)? = nil
    ) -> some View {
        modifier(InteractorModifier(interactor: interactor, setup: setup, onError: onError, onBusy: onBusy))
    }

    /// Binds a navigable interactor to the view, driving its lifecycle and navigation.
    ///
    /// Behaves like `bind(_:setup:)` but additionally observes the view model's `navigation` intents
    /// and presents them. Whenever the interactor navigates to a destination, `onNavigation` maps that
    /// destination to an `IntentPresentation` describing how it should be presented (e.g. push, sheet).
    ///
    /// - Parameter interactor: The interactor to bind to the view.
    /// - Parameter setup: An optional closure to configure the interactor before it prepares, called
    /// on the view's `onAppear`.
    /// - Parameter onError: An optional per-bind error handler, consulted by the interactor before the
    /// ambient `onInteractorError(_:)` handler. Return `true` if you handled the error, or `false` to
    /// let it propagate down the chain.
    /// - Parameter onBusy: An optional per-bind busy handler, called with the interactor's busy state
    /// as it changes. When provided it takes priority over the ambient `onInteractorBusy(_:)` handler.
    /// - Parameter onNavigation: A closure mapping a navigation destination to the presentation used
    /// to display it.
    ///
    /// - Returns: A view bound to the given interactor, presenting its navigation destinations.
    public func bind<V: NavigableViewModel, I: Interactor<V>>(
        _ interactor: I,
        setup: ((I) -> Void)? = nil,
        onError: ((Error) -> Bool)? = nil,
        onBusy: ((Bool) -> Void)? = nil,
        onNavigation: @escaping (V.Destination) -> IntentPresentation
    ) -> some View {
        bind(interactor, setup: setup, onError: onError, onBusy: onBusy).modifier(NavigationIntentModifier(interactor: interactor, presentation: onNavigation))
    }
    
    /// Installs a fallback error handler for every interactor bound within this view's subtree.
    ///
    /// The handler flows down through the environment, so it applies to this view and its descendants
    /// only — apply it on an ancestor of the `bind(_:)`-ed views (typically near the root of a feature
    /// or app). It is consulted by `handleError(_:)` after the per-bind `onError` handler (which takes
    /// priority); it is the last handler in the chain, so if it is absent the error is dropped.
    ///
    /// - Parameter callback: The closure invoked with any error not already handled by a per-bind
    /// `onError` handler.
    ///
    /// - Returns: A view that scopes the handler to its subtree.
    public func onInteractorError(_ callback: @escaping (Error) -> Void) -> some View {
        modifier(InteractorErrorHandlerModifier(callback: callback))
    }

    /// Installs a fallback busy handler for every interactor bound within this view's subtree.
    ///
    /// The handler flows down through the environment, so it applies to this view and its descendants
    /// only — apply it on an ancestor of the `bind(_:)`-ed views (typically near the root of a feature
    /// or app) to drive a shared loading overlay. It is called with the busy state whenever it changes,
    /// unless a per-bind `bind(_:onBusy:)` handler is provided, which takes priority.
    ///
    /// - Parameter callback: The closure invoked with the interactor's busy state as it changes.
    ///
    /// - Returns: A view that scopes the handler to its subtree.
    public func onInteractorBusy(_ callback: @escaping (Bool) -> Void) -> some View {
        modifier(InteractorBusyHandlerModifier(callback: callback))
    }
}

private struct InteractorModifier<V: ViewModel, I: Interactor<V>>: ViewModifier {

    /// The interactor to bind.
    var interactor: I
    /// Some setup to apply to the interactor before calling `prepareIfNeeded`.
    var setup: ((I) -> Void)?
    /// The per-bind error handler forwarded to the interactor. Return `true` to mark an error as
    /// handled, `false` to let it fall through to the ambient handler.
    var onError: ((Error) -> Bool)?
    /// The per-bind busy handler forwarded to the interactor. When set it takes priority over the
    /// ambient busy handler.
    var onBusy: ((Bool) -> Void)?

    @ViewBuilder
    func body(content: Content) -> some View {
        content
            .onAppear {
                setup?(interactor)
                interactor.onError = onError
                interactor.ambientErrorHandler = ambientErrorHandler?.handle
                interactor.onBusy = onBusy
                interactor.ambientBusyHandler = ambientBusyHandler?.handle
                interactor.prepareIfNeeded()
            }
    }


    //---------------
    // MARK: Private
    //---------------

    @Environment(\.interactorErrorHandler) private var ambientErrorHandler
    @Environment(\.interactorBusyHandler) private var ambientBusyHandler
}

/// Scopes the ambient error handler to a view subtree via the environment.
///
/// The carrier is held in `@State` so its identity stays stable across body evaluations: the
/// environment compares it by reference, so a stable instance avoids invalidating readers on every
/// pass. (Storing the closure directly in the environment would defeat comparison — SwiftUI cannot
/// compare closures — so it is wrapped in a reference type instead.)
private struct InteractorErrorHandlerModifier: ViewModifier {
    @State private var handler: InteractorErrorHandler

    init(callback: @escaping (Error) -> Void) {
        _handler = State(initialValue: InteractorErrorHandler(callback))
    }

    func body(content: Content) -> some View {
        content.environment(\.interactorErrorHandler, handler)
    }
}

/// Carries the ambient error handler through the environment.
///
/// A reference type so the environment compares it by identity (keeping the value stable); the
/// closure it wraps is never compared by SwiftUI — it only ever lives inside this class and, once
/// injected, inside the interactor.
@MainActor
private final class InteractorErrorHandler {
    let handle: (Error) -> Void

    init(_ handle: @escaping (Error) -> Void) {
        self.handle = handle
    }
}

private struct InteractorErrorHandlerKey: EnvironmentKey {
    static let defaultValue: InteractorErrorHandler? = nil
}

extension EnvironmentValues {
    /// The ambient error handler installed by `onInteractorError(_:)`, scoped to a view subtree.
    fileprivate var interactorErrorHandler: InteractorErrorHandler? {
        get { self[InteractorErrorHandlerKey.self] }
        set { self[InteractorErrorHandlerKey.self] = newValue }
    }
}

/// Scopes the ambient busy handler to a view subtree via the environment.
///
/// Mirrors `InteractorErrorHandlerModifier`: the carrier is held in `@State` for a stable identity so
/// the environment (which compares by reference) doesn't invalidate readers on every pass, and the
/// closure is wrapped in a reference type rather than stored directly (SwiftUI cannot compare closures).
private struct InteractorBusyHandlerModifier: ViewModifier {
    @State private var handler: InteractorBusyHandler

    init(callback: @escaping (Bool) -> Void) {
        _handler = State(initialValue: InteractorBusyHandler(callback))
    }

    func body(content: Content) -> some View {
        content.environment(\.interactorBusyHandler, handler)
    }
}

/// Carries the ambient busy handler through the environment.
///
/// A reference type so the environment compares it by identity; the closure it wraps is never compared
/// by SwiftUI — it only ever lives inside this class and, once injected, inside the interactor.
@MainActor
private final class InteractorBusyHandler {
    let handle: (Bool) -> Void

    init(_ handle: @escaping (Bool) -> Void) {
        self.handle = handle
    }
}

private struct InteractorBusyHandlerKey: EnvironmentKey {
    static let defaultValue: InteractorBusyHandler? = nil
}

extension EnvironmentValues {
    /// The ambient busy handler installed by `onInteractorBusy(_:)`, scoped to a view subtree.
    fileprivate var interactorBusyHandler: InteractorBusyHandler? {
        get { self[InteractorBusyHandlerKey.self] }
        set { self[InteractorBusyHandlerKey.self] = newValue }
    }
}
#endif
