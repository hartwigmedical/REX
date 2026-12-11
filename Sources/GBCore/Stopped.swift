import Foundation

/// Work stopped before it finished, as asked. Nothing is written.
public struct Stopped: Error, CustomStringConvertible {
    public init() {}
    public var description: String { "Stopped" }
}
