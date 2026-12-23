import Foundation
import IOKit.ps
import notify
import WattDropKit

/// Says when the charge is worth another look: at once, whenever macOS reports
/// a new percent or another power source, and every half minute besides.
///
/// It has a queue of its own. macOS can take seconds to answer about its limit,
/// and the fan must not wait for that.
public final class ChargeEvents {
    static let interval: TimeInterval = 30

    private let queue = DispatchQueue(label: HelperContract.label + ".power-source", qos: .utility)
    private let timer: DispatchSourceTimer
    private var token = NOTIFY_TOKEN_INVALID

    public init(look: @escaping () -> Void) {
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: Self.interval, leeway: .seconds(3))
        timer.setEventHandler(handler: look)
        // This one covers every change, each percent included. The usual run-loop
        // source would never fire: the helper has no run loop.
        if notify_register_dispatch(kIOPSNotifyAnyPowerSource, &token, queue, { _ in look() }) != NOTIFY_STATUS_OK {
            token = NOTIFY_TOKEN_INVALID
        }
        timer.resume()
    }

    deinit {
        timer.cancel()
        if token != NOTIFY_TOKEN_INVALID { notify_cancel(token) }
    }
}
