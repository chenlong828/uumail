import AppKit

/// L2 probe for REQ-0046: verify `ClickCatcherView` reports the modifier keys of a real
/// mouse-down event. Compiled together with `Sources/uumail/CalendarSelection.swift`.
@main
struct ClickModifiersProbe {
    static func main() {
        _ = NSApplication.shared
        var failures = 0

        let cases: [(String, NSEvent.ModifierFlags, ClickModifiers)] = [
            ("plain", [], []),
            ("command", [.command], [.command]),
            ("shift", [.shift], [.shift]),
            ("command+shift", [.command, .shift], [.command, .shift]),
            ("option", [.option], []),
            ("control", [.control], []),
        ]

        for (name, flags, expected) in cases {
            let view = ClickCatcherView()
            view.singleClickDelay = 0
            var received: ClickModifiers?
            view.onSingleClick = { received = $0 }
            guard let event = NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1
            ) else {
                print("FAIL  \(name): could not build a mouse event")
                failures += 1
                continue
            }
            view.mouseDown(with: event)
            if received == expected {
                print("PASS  \(name): \(describe(received ?? []))")
            } else {
                print("FAIL  \(name): expected \(describe(expected)), got \(describe(received ?? []))")
                failures += 1
            }
        }

        // A double click must still reach only the double-click callback (SCN-0025).
        let doubleView = ClickCatcherView()
        doubleView.singleClickDelay = 0
        var singles = 0
        var doubles = 0
        doubleView.onSingleClick = { _ in singles += 1 }
        doubleView.onDoubleClick = { doubles += 1 }
        if let event = NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 2, clickCount: 2, pressure: 1
        ) {
            doubleView.mouseDown(with: event)
            if singles == 0, doubles == 1 {
                print("PASS  double-click: singles=0 doubles=1")
            } else {
                print("FAIL  double-click: singles=\(singles) doubles=\(doubles)")
                failures += 1
            }
        }

        print(failures == 0 ? "RESULT PASS" : "RESULT FAIL (\(failures))")
        exit(failures == 0 ? 0 : 1)
    }

    private static func describe(_ modifiers: ClickModifiers) -> String {
        var parts: [String] = []
        if modifiers.contains(.command) { parts.append("command") }
        if modifiers.contains(.shift) { parts.append("shift") }
        return parts.isEmpty ? "none" : parts.joined(separator: "+")
    }
}
