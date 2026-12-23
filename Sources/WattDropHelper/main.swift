import Foundation
import WattDropHelperKit
import WattDropKit

// Runs as root, started by launchd. See HelperInstallation for how it gets there.

guard getuid() == 0 else {
    FileHandle.standardError.write(Data("WattDropHelper is started by launchd, not by hand.\n".utf8))
    exit(EX_NOPERM)
}

extension ChargeController: ChargeControlling {}
extension PowerReporter: PowerReporting {}

/// Reads nothing. For a Mac whose SMC does not answer: it has no fans to
/// control, but the rest of the helper is still of use.
final class NoSensors: FanSensing {
    func hottest() -> Double? { nil }
    func rpm(fan: Int) -> Double? { nil }
    func target(fan: Int) -> Double? { nil }
    func mode(fan: Int) -> Int? { nil }
}

final class NoWriter: FanWriting {
    func setManual(_ manual: Bool, fan: Int) -> Bool { false }
    func setTarget(_ rpm: Double, fan: Int) -> Bool { false }
}

/// The fans found, for `giveBackAnyway`.
var fansFound: [Fan] = []

/// launchd starts this early at boot, when the SMC may not answer yet.
func makeFanController() -> FanController {
    for attempt in 0..<10 {
        if attempt > 0 { usleep(500_000) }
        if let reader = SMCReader(), let fans = SMCFanSensors.fans(reader), let writer = SMCWriter(fans: fans) {
            fansFound = fans
            return FanController(fans: fans, sensors: SMCFanSensors(reader: reader), writer: writer,
                                 isAwake: MacPower.isFullyAwake)
        }
    }
    return FanController(fans: [], sensors: NoSensors(), writer: NoWriter())
}

/// Over a connection of its own, in case the usual one is what is stuck.
func giveBackAnyway() {
    guard let writer = SMCWriter(fans: fansFound) else { return }
    for fan in fansFound { _ = writer.setManual(false, fan: fan.index) }
}

let queue = DispatchQueue(label: HelperContract.label, qos: .userInitiated)
let limit = SystemChargeLimit()
let charge = ChargeController(limiter: limit)
let service = HelperService(queue: queue, fan: makeFanController(), charge: charge, power: PowerReporter(),
                            lastResort: giveBackAnyway)

// Before anything can take the fan, so that there is no moment in which a
// signal would leave it held.
let signals = [SIGTERM, SIGINT, SIGHUP].map { number -> DispatchSourceSignal in
    signal(number, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: number, queue: .global(qos: .userInitiated))
    source.setEventHandler {
        // A failure exit makes launchd start a new helper, which tries again.
        exit(service.shutDown() ? EX_OK : EX_TEMPFAIL)
    }
    source.resume()
    return source
}

service.watchSleep()
let chargeEvents = ChargeEvents {
    charge.tick()
    guard limit.isStuck else { return }
    _ = service.shutDown()
    exit(EX_TEMPFAIL)       // for launchd to start another
}
let listener = NSXPCListener(machServiceName: HelperContract.label)
service.run(on: listener)
dispatchMain()
