import AppKit
import CoreGraphics
import Foundation
import IOKit
import IOKit.usb
import QuartzCore
import ApplicationServices

let SYNTHETIC_TAG: Int64 = 0x4F4C4544 // "OLED"

struct Calib {
    var minX: Double = 0
    var maxX: Double = 1920
    var minY: Double = 0
    var maxY: Double = 1080
}
var gCalib = Calib()

func calPath() -> String {
    let home = ProcessInfo.processInfo.environment["HOME"] ?? "/tmp"
    return "\(home)/.config/oled-touch/calibration.conf"
}

func loadCalib() {
    guard let s = try? String(contentsOfFile: calPath(), encoding: .utf8) else { return }
    let parts = s.split(whereSeparator: { $0.isWhitespace }).compactMap { Double($0) }
    if parts.count >= 4, parts[1] > parts[0] + 100, parts[3] > parts[2] + 100 {
        gCalib = Calib(minX: parts[0], maxX: parts[1], minY: parts[2], maxY: parts[3])
        print(String(format: "Loaded calibration: X=[%.1f..%.1f] Y=[%.1f..%.1f]", gCalib.minX, gCalib.maxX, gCalib.minY, gCalib.maxY))
        fflush(stdout)
    }
}

func saveCalib(_ c: Calib) {
    let path = calPath()
    let dir = (path as NSString).deletingLastPathComponent
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let txt = String(format: "%.2f %.2f %.2f %.2f\n", c.minX, c.maxX, c.minY, c.maxY)
    try? txt.write(toFile: path, atomically: true, encoding: .utf8)
    print("Saved calibration to \(path)")
}

final class DisplayTracker {
    private let lock = NSLock()
    private var extBounds: CGRect = .zero
    private var mainHeight: CGFloat = 1080

    init() { refresh() }

    func refresh() {
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetOnlineDisplayList(16, &displays, &count)
        let mainB = CGDisplayBounds(CGMainDisplayID())
        var found = mainB
        var foundId: CGDirectDisplayID = CGMainDisplayID()
        for i in 0..<Int(count) {
            if CGDisplayIsBuiltin(displays[i]) == 0 {
                found = CGDisplayBounds(displays[i])
                foundId = displays[i]
                break
            }
        }
        lock.lock()
        extBounds = found
        mainHeight = mainB.height
        lock.unlock()
        print(String(format: "Display #%u bounds: origin=(%.0f, %.0f) size=(%.0fx%.0f) mainH=%.0f",
                     foundId, found.origin.x, found.origin.y, found.size.width, found.size.height, mainB.height))
        fflush(stdout)
    }

    func current() -> (CGRect, CGFloat) {
        lock.lock()
        let b = extBounds
        let h = mainHeight
        lock.unlock()
        return (b, h)
    }
}

let displayTracker = DisplayTracker()

final class TouchRingOverlay {
    private let size: CGFloat = 76
    private let window: NSWindow
    private let bgLayer = CAShapeLayer()
    private let progLayer = CAShapeLayer()
    private let dotLayer = CAShapeLayer()

    init() {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: size, height: size),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let view = NSView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        view.wantsLayer = true
        window.contentView = view

        let center = CGPoint(x: size / 2, y: size / 2)
        let path = CGMutablePath()
        path.addArc(center: center, radius: 26, startAngle: .pi / 2, endAngle: .pi / 2 - .pi * 2, clockwise: true)

        bgLayer.path = path
        bgLayer.fillColor = NSColor.black.withAlphaComponent(0.22).cgColor
        bgLayer.strokeColor = NSColor.white.withAlphaComponent(0.35).cgColor
        bgLayer.lineWidth = 4.5
        view.layer?.addSublayer(bgLayer)

        progLayer.path = path
        progLayer.fillColor = NSColor.clear.cgColor
        progLayer.strokeColor = NSColor.systemBlue.cgColor
        progLayer.lineWidth = 5.0
        progLayer.lineCap = .round
        progLayer.strokeEnd = 0
        view.layer?.addSublayer(progLayer)

        dotLayer.path = CGPath(ellipseIn: CGRect(x: center.x - 5, y: center.y - 5, width: 10, height: 10), transform: nil)
        dotLayer.fillColor = NSColor.white.withAlphaComponent(0.9).cgColor
        view.layer?.addSublayer(dotLayer)
    }

    func show(cgX: Double, cgY: Double, progress: Double, completed: Bool = false) {
        let (_, primaryHeight) = displayTracker.current()
        let nsX = CGFloat(cgX) - size / 2
        let nsY = primaryHeight - CGFloat(cgY) - size / 2
        window.setFrameOrigin(NSPoint(x: nsX, y: nsY))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        progLayer.strokeEnd = CGFloat(max(0, min(1, progress)))
        progLayer.strokeColor = (completed ? NSColor.systemGreen : NSColor.systemBlue).cgColor
        CATransaction.commit()
        if !window.isVisible { window.orderFrontRegardless() }
    }

    func hide() {
        if window.isVisible { window.orderOut(nil) }
    }
}

func mapRaw(_ rx: UInt16, _ ry: UInt16, _ b: CGRect) -> (Double, Double) {
    let nx = max(0.0, min(1.0, (Double(rx) - gCalib.minX) / (gCalib.maxX - gCalib.minX)))
    let ny = max(0.0, min(1.0, (Double(ry) - gCalib.minY) / (gCalib.maxY - gCalib.minY)))
    return (b.origin.x + nx * b.size.width, b.origin.y + ny * b.size.height)
}

func postMouse(_ type: CGEventType, _ btn: CGMouseButton, _ x: Double, _ y: Double, clickState: Int64 = 1) {
    if let ev = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: btn) {
        ev.setIntegerValueField(.eventSourceUserData, value: SYNTHETIC_TAG)
        if clickState > 0 { ev.setIntegerValueField(.mouseEventClickState, value: clickState) }
        ev.post(tap: .cghidEventTap)
    }
}

func postScroll(dy: Int32, dx: Int32) {
    if let ev = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) {
        ev.setIntegerValueField(.eventSourceUserData, value: SYNTHETIC_TAG)
        ev.post(tap: .cghidEventTap)
    }
}

func postKey(_ key: CGKeyCode, flags: CGEventFlags) {
    if let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
       let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false) {
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }
}

func triggerMissionControl() {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    p.arguments = ["-b", "com.apple.exposelauncher"]
    try? p.run()
}

func nowMs() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) * 1000 + UInt64(ts.tv_nsec / 1_000_000)
}

func runCalibrate() -> Int32 {
    if usb_open_ctouch() != 0 {
        fputs("ERROR: 0x0416:0xc168 not found or in use.\n", stderr)
        return 1
    }
    let prompts = [
        "1/4: Touch the TOP-LEFT corner of your OLED screen...",
        "2/4: Touch the TOP-RIGHT corner of your OLED screen...",
        "3/4: Touch the BOTTOM-RIGHT corner of your OLED screen...",
        "4/4: Touch the BOTTOM-LEFT corner of your OLED screen..."
    ]
    var xs = [Double](repeating: 0, count: 4)
    var ys = [Double](repeating: 0, count: 4)
    var buf = [UInt8](repeating: 0, count: 64)
    for step in 0..<4 {
        print("\n\(prompts[step])"); fflush(stdout)
        var waitingRelease = false
        var sumX = 0.0, sumY = 0.0, samples = 0.0
        while true {
            var sz: UInt32 = 64
            if usb_read_pipe(&buf, &sz) != 0 { usb_abort_and_close(); return 1 }
            if sz >= 56 && buf[0] == 1 {
                let tip = (buf[1] & 1) != 0
                let rx = UInt16(buf[2]) | (UInt16(buf[3]) << 8)
                let ry = UInt16(buf[4]) | (UInt16(buf[5]) << 8)
                if tip {
                    waitingRelease = true
                    sumX += Double(rx); sumY += Double(ry); samples += 1
                } else if waitingRelease && samples > 0 {
                    xs[step] = sumX / samples; ys[step] = sumY / samples
                    print(String(format: "   Captured: raw=(%.1f, %.1f)", xs[step], ys[step]))
                    break
                }
            }
        }
        usleep(250_000)
    }
    let c = Calib(
        minX: (xs[0] + xs[3]) * 0.5, maxX: (xs[1] + xs[2]) * 0.5,
        minY: (ys[0] + ys[1]) * 0.5, maxY: (ys[2] + ys[3]) * 0.5
    )
    saveCalib(c)
    print(String(format: "\nCalibration complete! X=[%.1f..%.1f] Y=[%.1f..%.1f]", c.minX, c.maxX, c.minY, c.maxY))
    usb_abort_and_close()
    return 0
}

loadCalib() {
    guard let s = try? String(contentsOfFile: calPath(), encoding: .utf8) else { return }
    let parts = s.split(whereSeparator: { $0.isWhitespace }).compactMap { Double($0) }
    if parts.count >= 4, parts[1] > parts[0] + 100, parts[3] > parts[2] + 100 {
        gCalib = Calib(minX: parts[0], maxX: parts[1], minY: parts[2], maxY: parts[3])
        print(String(format: "Loaded calibration: X=[%.1f..%.1f] Y=[%.1f..%.1f]", gCalib.minX, gCalib.maxX, gCalib.minY, gCalib.maxY))
        fflush(stdout)
    }
}

func saveCalib(_ c: Calib) {
    let path = calPath()
    let dir = (path as NSString).deletingLastPathComponent
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let txt = String(format: "%.2f %.2f %.2f %.2f\n", c.minX, c.maxX, c.minY, c.maxY)
    try? txt.write(toFile: path, atomically: true, encoding: .utf8)
    print("Saved calibration to \(path)")
}

final class DisplayTracker {
    private let lock = NSLock()
    private var extBounds: CGRect = .zero
    private var mainHeight: CGFloat = 1080

    init() { refresh() }

    func refresh() {
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetOnlineDisplayList(16, &displays, &count)
        let mainB = CGDisplayBounds(CGMainDisplayID())
        var found = mainB
        var foundId: CGDirectDisplayID = CGMainDisplayID()
        for i in 0..<Int(count) {
            if CGDisplayIsBuiltin(displays[i]) == 0 {
                found = CGDisplayBounds(displays[i])
                foundId = displays[i]
                break
            }
        }
        lock.lock()
        extBounds = found
        mainHeight = mainB.height
        lock.unlock()
        print(String(format: "Display #%u bounds: origin=(%.0f, %.0f) size=(%.0fx%.0f) mainH=%.0f",
                     foundId, found.origin.x, found.origin.y, found.size.width, found.size.height, mainB.height))
        fflush(stdout)
    }

    func current() -> (CGRect, CGFloat) {
        lock.lock()
        let b = extBounds
        let h = mainHeight
        lock.unlock()
        return (b, h)
    }
}

let displayTracker = DisplayTracker()

final class TouchRingOverlay {
    private let size: CGFloat = 76
    private let window: NSWindow
    private let bgLayer = CAShapeLayer()
    private let progLayer = CAShapeLayer()
    private let dotLayer = CAShapeLayer()

    init() {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: size, height: size),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let view = NSView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        view.wantsLayer = true
        window.contentView = view

        let center = CGPoint(x: size / 2, y: size / 2)
        let path = CGMutablePath()
        path.addArc(center: center, radius: 26, startAngle: .pi / 2, endAngle: .pi / 2 - .pi * 2, clockwise: true)

        bgLayer.path = path
        bgLayer.fillColor = NSColor.black.withAlphaComponent(0.22).cgColor
        bgLayer.strokeColor = NSColor.white.withAlphaComponent(0.35).cgColor
        bgLayer.lineWidth = 4.5
        view.layer?.addSublayer(bgLayer)

        progLayer.path = path
        progLayer.fillColor = NSColor.clear.cgColor
        progLayer.strokeColor = NSColor.systemBlue.cgColor
        progLayer.lineWidth = 5.0
        progLayer.lineCap = .round
        progLayer.strokeEnd = 0
        view.layer?.addSublayer(progLayer)

        dotLayer.path = CGPath(ellipseIn: CGRect(x: center.x - 5, y: center.y - 5, width: 10, height: 10), transform: nil)
        dotLayer.fillColor = NSColor.white.withAlphaComponent(0.9).cgColor
        view.layer?.addSublayer(dotLayer)
    }

    func show(cgX: Double, cgY: Double, progress: Double, completed: Bool = false) {
        let (_, primaryHeight) = displayTracker.current()
        let nsX = CGFloat(cgX) - size / 2
        let nsY = primaryHeight - CGFloat(cgY) - size / 2
        window.setFrameOrigin(NSPoint(x: nsX, y: nsY))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        progLayer.strokeEnd = CGFloat(max(0, min(1, progress)))
        progLayer.strokeColor = (completed ? NSColor.systemGreen : NSColor.systemBlue).cgColor
        CATransaction.commit()
        if !window.isVisible { window.orderFrontRegardless() }
    }

    func hide() {
        if window.isVisible { window.orderOut(nil) }
    }
}

func mapRaw(_ rx: UInt16, _ ry: UInt16, _ b: CGRect) -> (Double, Double) {
    let nx = max(0.0, min(1.0, (Double(rx) - gCalib.minX) / (gCalib.maxX - gCalib.minX)))
    let ny = max(0.0, min(1.0, (Double(ry) - gCalib.minY) / (gCalib.maxY - gCalib.minY)))
    return (b.origin.x + nx * b.size.width, b.origin.y + ny * b.size.height)
}

func postMouse(_ type: CGEventType, _ btn: CGMouseButton, _ x: Double, _ y: Double, clickState: Int64 = 1) {
    if let ev = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: btn) {
        ev.setIntegerValueField(.eventSourceUserData, value: SYNTHETIC_TAG)
        if clickState > 0 { ev.setIntegerValueField(.mouseEventClickState, value: clickState) }
        ev.post(tap: .cghidEventTap)
    }
}

func postScroll(dy: Int32, dx: Int32) {
    if let ev = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) {
        ev.setIntegerValueField(.eventSourceUserData, value: SYNTHETIC_TAG)
        ev.post(tap: .cghidEventTap)
    }
}

func postKey(_ key: CGKeyCode, flags: CGEventFlags) {
    if let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
       let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false) {
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }
}

func triggerMissionControl() {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    p.arguments = ["-b", "com.apple.exposelauncher"]
    try? p.run()
}

func nowMs() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) * 1000 + UInt64(ts.tv_nsec / 1_000_000)
}

func runCalibrate() -> Int32 {
    if usb_open_ctouch() != 0 {
        fputs("ERROR: 0x0416:0xc168 not found or in use.\n", stderr)
        return 1
    }
    let prompts = [
        "1/4: Touch the TOP-LEFT corner of your OLED screen...",
        "2/4: Touch the TOP-RIGHT corner of your OLED screen...",
        "3/4: Touch the BOTTOM-RIGHT corner of your OLED screen...",
        "4/4: Touch the BOTTOM-LEFT corner of your OLED screen..."
    ]
    var xs = [Double](repeating: 0, count: 4)
    var ys = [Double](repeating: 0, count: 4)
    var buf = [UInt8](repeating: 0, count: 64)
    for step in 0..<4 {
        print("\n\(prompts[step])"); fflush(stdout)
        var waitingRelease = false
        var sumX = 0.0, sumY = 0.0, samples = 0.0
        while true {
            var sz: UInt32 = 64
            if usb_read_pipe(&buf, &sz) != 0 { usb_abort_and_close(); return 1 }
            if sz >= 56 && buf[0] == 1 {
                let tip = (buf[1] & 1) != 0
                let rx = UInt16(buf[2]) | (UInt16(buf[3]) << 8)
                let ry = UInt16(buf[4]) | (UInt16(buf[5]) << 8)
                if tip {
                    waitingRelease = true
                    sumX += Double(rx); sumY += Double(ry); samples += 1
                } else if waitingRelease && samples > 0 {
                    xs[step] = sumX / samples; ys[step] = sumY / samples
                    print(String(format: "   Captured: raw=(%.1f, %.1f)", xs[step], ys[step]))
                    break
                }
            }
        }
        usleep(250_000)
    }
    let c = Calib(
        minX: (xs[0] + xs[3]) * 0.5, maxX: (xs[1] + xs[2]) * 0.5,
        minY: (ys[0] + ys[1]) * 0.5, maxY: (ys[2] + ys[3]) * 0.5
    )
    saveCalib(c)
    print(String(format: "\nCalibration complete! X=[%.1f..%.1f] Y=[%.1f..%.1f]", c.minX, c.maxX, c.minY, c.maxY))
    usb_abort_and_close()
    return 0
}

func startRealMouseMonitor() {
    let mask: CGEventMask =
        (1 << CGEventType.mouseMoved.rawValue) |
        (1 << CGEventType.leftMouseDown.rawValue) |
        (1 << CGEventType.rightMouseDown.rawValue)
    if let tap = CGEvent.tapCreate(
        tap: .cghidEventTap,
        place: .headInsertEventTap,
        options: .listenOnly,
        eventsOfInterest: mask,
        callback: { _, _, event, _ in
            if event.getIntegerValueField(.eventSourceUserData) != SYNTHETIC_TAG {
            }
            return Unmanaged.passUnretained(event)
        },
        userInfo: nil
    ) {
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        print("Mouse/trackpad monitor active (cursor auto-hides on touch, auto-shows on mouse)")
        fflush(stdout)
    }
}

loadCalib()
if CommandLine.arguments.contains("--calibrate") {
    exit(runCalibrate())
}

CGDisplayRegisterReconfigurationCallback({ _, flags, _ in
    if !flags.contains(.beginConfigurationFlag) {
        displayTracker.refresh()
    }
}, nil)

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let overlay = TouchRingOverlay()
print("AXIsProcessTrusted:", AXIsProcessTrusted()); fflush(stdout)
print("oled-touch active (smooth draw + long-press ring + multi-touch)")
fflush(stdout)

final class HoldState {
    let lock = NSLock()
    var active = false
    var triggered = false
    var startMs: UInt64 = 0
    var x = 0.0, y = 0.0
}
let holdState = HoldState()
let LONG_PRESS_SHOW_MS: UInt64 = 220
let LONG_PRESS_FIRE_MS: UInt64 = 750

Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { _ in
    holdState.lock.lock()
    let active = holdState.active, triggered = holdState.triggered
    let startMs = holdState.startMs, hx = holdState.x, hy = holdState.y
    holdState.lock.unlock()
    if !active { overlay.hide(); return }
    let elapsed = nowMs() - startMs
    if triggered { overlay.show(cgX: hx, cgY: hy, progress: 1.0, completed: true); return }
    if elapsed >= LONG_PRESS_FIRE_MS {
        holdState.lock.lock()
        if holdState.active && !holdState.triggered {
            holdState.triggered = true
            holdState.lock.unlock()
            overlay.show(cgX: hx, cgY: hy, progress: 1.0, completed: true)
            postMouse(.mouseMoved, .left, hx, hy, clickState: 0)
            usleep(8000)
            postMouse(.rightMouseDown, .right, hx, hy, clickState: 1)
            usleep(15000)
            postMouse(.rightMouseUp, .right, hx, hy, clickState: 1)
        } else { holdState.lock.unlock() }
    } else if elapsed >= LONG_PRESS_SHOW_MS {
        let prog = Double(elapsed - LONG_PRESS_SHOW_MS) / Double(LONG_PRESS_FIRE_MS - LONG_PRESS_SHOW_MS)
        overlay.show(cgX: hx, cgY: hy, progress: prog, completed: false)
    }
}

Thread.detachNewThread {
    var buf = [UInt8](repeating: 0, count: 64)

    while true {
        if usb_open_ctouch() != 0 {
            sleep(2)
            continue
        }
        print("Connected to 0x0416:0xc168!")
        fflush(stdout)
        displayTracker.refresh()

        var prevCount = 0
        var maxFingers = 0
        var gestureActed = false
        var oneHolding = false
        var oneStartX = 0.0, oneStartY = 0.0
        var leftDragging = false
        var last1X = 0.0, last1Y = 0.0
        var lastClickMs: UInt64 = 0
        var lastClickX = 0.0, lastClickY = 0.0
        var clickState: Int64 = 1
        var twoStartMs: UInt64 = 0
        var twoFrames = 0
        var twoStartMX = 0.0, twoStartMY = 0.0
        var twoStartDist = 0.0
        var twoPrevMX = 0.0, twoPrevMY = 0.0
        var twoPrevDist = 0.0
        var accDX = 0.0, accDY = 0.0
        var twoMode = 0
        var threeStartMX = 0.0, threeStartMY = 0.0
        var threeTriggered = false

        while true {
            var sz: UInt32 = 64
            let kr = usb_read_pipe(&buf, &sz)
            if kr != 0 {
                fputs("USB disconnected (\(kr)), waiting to reconnect...\n", stderr)
                holdState.lock.lock(); holdState.active = false; holdState.lock.unlock()
                if leftDragging { postMouse(.leftMouseUp, .left, last1X, last1Y, clickState: clickState) }
                usb_abort_and_close()
                break
            }
            if sz < 56 || buf[0] != 1 { continue }

            let (bounds, _) = displayTracker.current()

            var fingers: [(Double, Double)] = []
            fingers.reserveCapacity(10)
            for i in 0..<10 {
                let off = 1 + i * 5
                if (buf[off] & 1) != 0 {
                    let rx = UInt16(buf[off + 1]) | (UInt16(buf[off + 2]) << 8)
                    let ry = UInt16(buf[off + 3]) | (UInt16(buf[off + 4]) << 8)
                    fingers.append(mapRaw(rx, ry, bounds))
                }
            }
            let activeCount = fingers.count
            if activeCount > maxFingers { maxFingers = activeCount }

            if activeCount != 1 {
                if oneHolding {
                    holdState.lock.lock(); holdState.active = false; holdState.lock.unlock()
                    oneHolding = false
                }
                if leftDragging {
                    postMouse(.leftMouseUp, .left, last1X, last1Y, clickState: clickState)
                    leftDragging = false
                    gestureActed = true
                }
            }

            if activeCount == 1 && maxFingers <= 1 {
                let (x, y) = fingers[0]
                if prevCount == 0 {
                    oneHolding = true
                    oneStartX = x; oneStartY = y; last1X = x; last1Y = y
                    holdState.lock.lock()
                    holdState.active = true; holdState.triggered = false
                    holdState.startMs = nowMs(); holdState.x = x; holdState.y = y
                    holdState.lock.unlock()
                } else if oneHolding {
                    holdState.lock.lock()
                    let didRight = holdState.triggered
                    holdState.lock.unlock()
                    if didRight {
                        gestureActed = true
                    } else if hypot(x - oneStartX, y - oneStartY) > 6.0 {
                        holdState.lock.lock(); holdState.active = false; holdState.lock.unlock()
                        oneHolding = false
                        clickState = 1
                        postMouse(.mouseMoved, .left, oneStartX, oneStartY, clickState: 0)
                        postMouse(.leftMouseDown, .left, oneStartX, oneStartY, clickState: 1)
                        postMouse(.leftMouseDragged, .left, x, y, clickState: 1)
                        leftDragging = true; gestureActed = true
                        last1X = x; last1Y = y
                    }
                } else if leftDragging {
                    if x != last1X || y != last1Y {
                        postMouse(.leftMouseDragged, .left, x, y, clickState: clickState)
                        last1X = x; last1Y = y
                    }
                }
            } else if activeCount == 2 && maxFingers <= 2 {
                let mx = (fingers[0].0 + fingers[1].0) * 0.5
                let my = (fingers[0].1 + fingers[1].1) * 0.5
                let dist = hypot(fingers[0].0 - fingers[1].0, fingers[0].1 - fingers[1].1)
                if prevCount != 2 {
                    twoStartMs = nowMs(); twoFrames = 1
                    twoStartMX = mx; twoStartMY = my; twoStartDist = dist
                    twoPrevMX = mx; twoPrevMY = my; twoPrevDist = dist
                    accDX = 0; accDY = 0; twoMode = 0
                } else {
                    twoFrames += 1
                    let totalMove = hypot(mx - twoStartMX, my - twoStartMY)
                    let totalDdist = abs(dist - twoStartDist)
                    if twoMode == 0 {
                        if totalDdist > 42.0 && totalDdist > totalMove * 1.4 {
                            twoMode = 2; gestureActed = true
                        } else if totalMove > 24.0 {
                            twoMode = 1; gestureActed = true
                        }
                    }
                    if twoMode == 2 {
                        let step = dist - twoPrevDist
                        if abs(step) > 28.0 {
                            postKey(step > 0 ? 24 : 27, flags: .maskCommand)
                            twoPrevDist = dist
                        }
                    } else if twoMode == 1 {
                        accDX += (mx - twoPrevMX) * 1.5; accDY += (my - twoPrevMY) * 1.5
                        twoPrevMX = mx; twoPrevMY = my
                        let sdx = Int32(accDX), sdy = Int32(accDY)
                        if sdx != 0 || sdy != 0 {
                            postScroll(dy: sdy, dx: sdx)
                            accDX -= Double(sdx); accDY -= Double(sdy)
                        }
                    }
                }
            } else if activeCount == 3 {
                gestureActed = true
                let mx = (fingers[0].0 + fingers[1].0 + fingers[2].0) / 3.0
                let my = (fingers[0].1 + fingers[1].1 + fingers[2].1) / 3.0
                if prevCount != 3 {
                    threeStartMX = mx; threeStartMY = my
                    threeTriggered = false
                } else if !threeTriggered {
                    let dx = mx - threeStartMX
                    let dy = my - threeStartMY
                    if abs(dy) > 50.0 && abs(dy) > abs(dx) {
                                if dy < 0 { triggerMissionControl() }
                        else { postKey(125, flags: [.maskControl, .maskSecondaryFn]) }
                        threeTriggered = true
                    } else if abs(dx) > 65.0 && abs(dx) > abs(dy) {
                                postKey(dx < 0 ? 124 : 123, flags: [.maskControl, .maskSecondaryFn])
                        threeTriggered = true
                    }
                }
            } else if activeCount == 0 {
                if maxFingers == 1 && !gestureActed {
                    let tnow = nowMs()
                    if (tnow - lastClickMs) < 480 && hypot(oneStartX - lastClickX, oneStartY - lastClickY) < 35.0 {
                        clickState = (clickState < 3) ? (clickState + 1) : 1
                    } else { clickState = 1 }
                    postMouse(.mouseMoved, .left, oneStartX, oneStartY, clickState: 0)
                    usleep(6000)
                    postMouse(.leftMouseDown, .left, oneStartX, oneStartY, clickState: clickState)
                    usleep(12000)
                    postMouse(.leftMouseUp, .left, oneStartX, oneStartY, clickState: clickState)
                    lastClickMs = nowMs(); lastClickX = oneStartX; lastClickY = oneStartY
                }
                maxFingers = 0; gestureActed = false
            }
            prevCount = activeCount
        }
    }
}

app.run()
