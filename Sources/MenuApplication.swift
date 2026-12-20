import AppKit

/// AppKit tracks native items itself, but does not deliver Return to custom menu views.
@MainActor
final class MenuApplication: NSApplication {
    weak var statusMenu: StatusMenu?

    override func nextEvent(
        matching mask: NSEvent.EventTypeMask, until expiration: Date?,
        inMode mode: RunLoop.Mode, dequeue flag: Bool
    ) -> NSEvent? {
        while let event = super.nextEvent(matching: mask, until: expiration, inMode: mode, dequeue: flag) {
            if flag, mode == .eventTracking, event.type == .keyDown, statusMenu?.handleKey(event) == true {
                continue
            }
            return event
        }
        return nil
    }
}
