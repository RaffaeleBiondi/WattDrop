import CoreFoundation
import Darwin
import Foundation

/// The five functions used from `libIOReport`, a private library, looked up by
/// name so that a system without them costs a section of the panel and not the
/// whole app.
final class IOReportLibrary {
    typealias CopyChannels = @convention(c) (
        CFString?, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFDictionary>?
    typealias CreateSubscription = @convention(c) (
        UnsafeMutableRawPointer?, CFMutableDictionary,
        UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64, CFTypeRef?
    ) -> Unmanaged<CFTypeRef>?
    typealias CreateSamples = @convention(c) (
        CFTypeRef, CFMutableDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    typealias ChannelString = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    typealias IntegerValue = @convention(c) (CFDictionary, UnsafeMutablePointer<Int32>?) -> Int64

    let copyChannels: CopyChannels
    let createSubscription: CreateSubscription
    let createSamples: CreateSamples
    let channelName: ChannelString
    let unitLabel: ChannelString
    let integerValue: IntegerValue

    /// Opened on first use and then never closed. Creating a subscription
    /// registers a CoreFoundation type whose callbacks live in the library, so
    /// unloading it would leave CoreFoundation pointing at nothing. It is part
    /// of the shared cache, already mapped into every process, so keeping the
    /// handle costs nothing.
    static let shared = IOReportLibrary(path: "/usr/lib/libIOReport.dylib")

    init?(path: String) {
        guard let handle = dlopen(path, RTLD_LAZY | RTLD_LOCAL) else { return nil }
        func symbol<T>(_ name: String, as type: T.Type) -> T? {
            dlsym(handle, name).map { unsafeBitCast($0, to: type) }
        }
        guard let copyChannels = symbol("IOReportCopyChannelsInGroup", as: CopyChannels.self),
              let createSubscription = symbol("IOReportCreateSubscription", as: CreateSubscription.self),
              let createSamples = symbol("IOReportCreateSamples", as: CreateSamples.self),
              let channelName = symbol("IOReportChannelGetChannelName", as: ChannelString.self),
              let unitLabel = symbol("IOReportChannelGetUnitLabel", as: ChannelString.self),
              let integerValue = symbol("IOReportSimpleGetIntegerValue", as: IntegerValue.self)
        else {
            // Nothing has been called yet, so here closing is safe.
            dlclose(handle)
            return nil
        }
        self.copyChannels = copyChannels
        self.createSubscription = createSubscription
        self.createSamples = createSamples
        self.channelName = channelName
        self.unitLabel = unitLabel
        self.integerValue = integerValue
    }
}

/// Reads the system's energy counters for as long as it exists.
///
/// The subscription is opened by `init` and closed when the object is released,
/// so whoever shows the figures should hold one only while they are on screen.
/// It says nothing about whether the counters can be believed: `EnergyMeter`
/// does that.
///
/// Not thread-safe; use it from one thread at a time.
public final class EnergyCounters {
    private static let channelsKey = "IOReportChannels" as CFString

    private let library: IOReportLibrary
    private let subscription: CFTypeRef
    private let channels: CFMutableDictionary

    /// Nil when the library, the group or every channel of interest is missing.
    public convenience init?() {
        self.init(library: .shared)
    }

    init?(library: IOReportLibrary?, group: String = "Energy Model") {
        // The Copy and Create functions hand over a reference that is ours to
        // release, hence `takeRetainedValue` on each; the Get functions do not.
        guard let library,
              let all = library.copyChannels(group as CFString, nil, 0, 0, 0)?.takeRetainedValue(),
              let wanted = Self.selectChannels(from: all, library: library)
        else { return nil }

        // Filled in with the channels actually granted, also ours to release.
        var granted: Unmanaged<CFMutableDictionary>?
        let subscription = library.createSubscription(nil, wanted, &granted, 0, nil)?.takeRetainedValue()
        let channels = granted?.takeRetainedValue()
        guard let subscription, let channels else { return nil }

        self.library = library
        self.subscription = subscription
        self.channels = channels
    }

    /// Current totals. Empty if the system declines, which reads as unavailable
    /// further on.
    public func read() -> [CounterValue] {
        autoreleasepool {
            guard let sample = library.createSamples(subscription, channels, nil)?.takeRetainedValue()
            else { return [] }
            return Self.channels(in: sample).compactMap { channel in
                guard let name = library.channelName(channel)?.takeUnretainedValue(),
                      let unit = library.unitLabel(channel)?.takeUnretainedValue() else { return nil }
                let value = library.integerValue(channel, nil)
                // What the library returns for a channel that holds no integer.
                guard value != .min else { return nil }
                return CounterValue(name: name as String, unit: unit as String, value: value)
            }
        }
    }

    /// Sampling every channel takes milliseconds, and all but a handful would
    /// be thrown away.
    private static func selectChannels(
        from all: CFDictionary, library: IOReportLibrary
    ) -> CFMutableDictionary? {
        let wanted = channels(in: all).filter { channel in
            guard let name = library.channelName(channel)?.takeUnretainedValue() else { return false }
            return EnergyChannel(counterName: name as String) != nil
        }
        guard !wanted.isEmpty,
              let selection = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, all) else { return nil }
        // A raw pointer does not keep the array alive until the dictionary has
        // retained it, and an optimised build does free it before that.
        let list = wanted as CFArray
        withExtendedLifetime(list) {
            CFDictionarySetValue(
                selection,
                Unmanaged.passUnretained(channelsKey).toOpaque(),
                Unmanaged.passUnretained(list).toOpaque()
            )
        }
        return selection
    }

    private static func channels(in dictionary: CFDictionary) -> [CFDictionary] {
        guard let raw = CFDictionaryGetValue(dictionary, Unmanaged.passUnretained(channelsKey).toOpaque())
        else { return [] }
        let value = Unmanaged<CFTypeRef>.fromOpaque(raw).takeUnretainedValue()
        guard CFGetTypeID(value) == CFArrayGetTypeID() else { return [] }
        return (value as? [CFTypeRef] ?? []).compactMap {
            guard CFGetTypeID($0) == CFDictionaryGetTypeID() else { return nil }
            return ($0 as! CFDictionary)
        }
    }
}
