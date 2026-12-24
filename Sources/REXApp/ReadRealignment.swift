import GBCore
import Perception

/// One read's realignment, as its Realign card shows it. Each read opened has
/// its own, in the Read pane and in a window popped out of it, so a run that
/// ends after the pane has moved on lands with the read it was of.
@MainActor
@Perceptible
final class ReadRealignment {
    var result: Realigner.Result?
    /// The bases the result is of: the card's Sequence may be another by now.
    var query = ""
    var error: String?
    var isRunning = false

    func clear() {
        (result, query, error) = (nil, "", nil)
    }
}
