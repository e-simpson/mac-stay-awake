import IOKit

/// Reads the live kernel override, not idle-sleep preferences or power assertions.
public enum SystemSleepFlag {
    public static func read() -> SleepFlagState {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return .unknown }
        defer { IOObjectRelease(service) }
        guard let value = IORegistryEntryCreateCFProperty(service, "SleepDisabled" as CFString,
            kCFAllocatorDefault, 0)?.takeRetainedValue(),
            CFGetTypeID(value) == CFBooleanGetTypeID(), let disabled = value as? Bool else { return .unknown }
        return disabled ? .on : .off
    }
}
