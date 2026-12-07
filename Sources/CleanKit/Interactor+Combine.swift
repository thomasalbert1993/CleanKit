#if canImport(Combine)
import Foundation
import Combine
@_spi(HostBinding) import CleanKitCore

extension Interactor {

    /// Observes a given publisher.
    ///
    /// The subscription lasts as long as the interactor.
    ///
    /// - Parameter publisher: The publisher to observe.
    /// - Parameter dropFirst: Indicates whether the initial value should be dropped.
    /// - Parameter handler: The callback to perform.
    ///
    /// - Note: The `handler` is always performed on main thread.
    public func observe<T>(_ publisher: T, dropFirst: Bool = true, handler: @escaping (T.Output) -> Void) where T: Publisher, T.Failure == Never {
        let cancellable = publisher
            .receive(on: RunLoop.main)
            .dropFirst(dropFirst ? 1 : 0)
            .sink { value in
                handler(value)
            }
        retain(cancellable)
    }
}
#endif
