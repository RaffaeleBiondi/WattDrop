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

/// Reads nothing. For a machine without an SMC, such as a virtual one: the rest
/// of the helper is still of use.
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

/// The fans found, for `giveBackAnyway`, which runs on another thread.
let fansLock = NSLock()
var fansFound: [Fan] = []

/// Nil while the SMC does not answer: launchd starts this early at boot, and an
/// earlier helper may have ended because the SMC was stuck. That one may have
/// left the fan held, so only a clear answer counts as a Mac without fans.
func findFanController() -> FanController? {
    for attempt in 0..<4 {
        if attempt > 0 { usleep(500_000) }
        guard let reader = SMCReader() else {
            guard SMCFanSensors.isMissing else { continue }
            return FanController(fans: [], sensors: NoSensors(), writer: NoWriter())
        }
        if let fans = SMCFanSensors.fans(reader), let writer = SMCWriter(fans: fans) {
            fansLock.withLock { fansFound = fans }
            return FanController(fans: fans, sensors: SMCFanSensors(reader: reader, fans: fans), writer: writer,
                                 isAwake: MacPower.isFullyAwake)
        }
    }
    return nil
}

/// Over a connection of its own, in case the usual one is what is stuck.
func giveBackAnyway() {
    let fans = fansLock.withLock { fansFound }
    guard let writer = SMCWriter(fans: fans) else { return }
    for fan in fans { _ = writer.setManual(false, fan: fan.index) }
}

let queue = DispatchQueue(label: HelperContract.label, qos: .userInitiated)
let limit = SystemChargeLimit()
let charge = ChargeController(limiter: limit)
let service = HelperService(queue: queue, findFan: findFanController, charge: charge, power: PowerReporter(),
                            lid: LidController(), lastResort: giveBackAnyway)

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
