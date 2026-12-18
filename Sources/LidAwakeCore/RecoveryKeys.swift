import Carbon
import Foundation

public enum RecoveryKeyStatus: Equatable {
    case inactive, registered, unavailable
}

@MainActor
public protocol RecoveryKeyRegistering: AnyObject {
    func register(_ pressed: @escaping () -> Void) -> RecoveryKeyStatus
    @discardableResult func unregister() -> Bool
}

@MainActor
public final class NoRecoveryKeys: RecoveryKeyRegistering {
    public nonisolated init() {}
    public func register(_ pressed: @escaping () -> Void) -> RecoveryKeyStatus { .inactive }
    public func unregister() -> Bool { true }
}

/// Registers only unmodified Escape. No raw keyboard events or input permissions are used.
@MainActor
public final class SystemRecoveryKeys: RecoveryKeyRegistering {
    private static let signature: OSType = 0x4d534157 // MSAW
    private var hotKey: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    private var pressed: (() -> Void)?
    private var generation: UInt32 = 0

    public init() {}

    deinit {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }

    public func register(_ pressed: @escaping () -> Void) -> RecoveryKeyStatus {
        if hotKey != nil, self.pressed != nil {
            self.pressed = pressed
            return .registered
        }
        guard unregister() else { return .unavailable }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, context in
                guard let event, let context else { return OSStatus(eventNotHandledErr) }
                return MainActor.assumeIsolated {
                    Unmanaged<SystemRecoveryKeys>.fromOpaque(context).takeUnretainedValue().receive(event)
                }
            },
            1, &type, Unmanaged.passUnretained(self).toOpaque(), &eventHandler
        )
        guard installed == noErr else {
            NSLog("MacStayAwake: Esc handler installation failed (%d)", installed)
            return .unavailable
        }
        let id = EventHotKeyID(signature: Self.signature, id: generation)
        let registered = RegisterEventHotKey(UInt32(kVK_Escape), 0, id, GetApplicationEventTarget(), 0, &hotKey)
        guard registered == noErr else {
            NSLog("MacStayAwake: Esc registration failed (%d)", registered)
            unregister()
            return .unavailable
        }
        self.pressed = pressed
        return .registered
    }

    @discardableResult
    public func unregister() -> Bool {
        generation &+= 1
        pressed = nil // Invalidate queued deliveries even if macOS refuses cleanup.
        if let hotKey {
            let status = UnregisterEventHotKey(hotKey)
            guard status == noErr else {
                NSLog("MacStayAwake: Esc unregistration failed (%d)", status)
                return false
            }
            self.hotKey = nil
        }
        if let eventHandler {
            let status = RemoveEventHandler(eventHandler)
            guard status == noErr else {
                NSLog("MacStayAwake: Esc handler removal failed (%d)", status)
                return false
            }
            self.eventHandler = nil
        }
        return true
    }

    private func receive(_ event: EventRef) -> OSStatus {
        var id = EventHotKeyID()
        let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
        guard status == noErr, hotKey != nil, id.signature == Self.signature, id.id == generation else {
            return OSStatus(eventNotHandledErr)
        }
        let generation = generation
        let pressed = pressed
        // Release Escape and restore brightness outside Carbon's event-handler callback.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == generation else { return }
            pressed?()
        }
        return noErr
    }
}
