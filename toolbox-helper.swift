// Native helpers for toolbox.1m.sh. Built once by ./install into ~/.config/xbar-toolbox/toolbox-helper.
//
//   render-icon <battery> <wifi> <audio> <copilot_pct> <github> <teams> <mail> <outlook> <claude_pct> <lowpower> <amph> <toggl_idle>
//       Prints the composite toolbar icon as a base64 PNG.
//   audio-state
//       Prints none (muted), speaker or headphones for the default output device.
//   copilot-stats <pct_file> <stats_file> <min_pct>
//       Reads copilot-aic --json on stdin and writes the donut percentage and the menu rows.
//   codeburn-totals
//       Reads codeburn status --format json on stdin and prints month= and today= costs.
//   wifi-off
//       Disassociates from the current Wi-Fi network.
//   lock
//       Locks the screen (private login.framework call).

import AppKit
import CoreAudio
import CoreWLAN
import Foundation

// Base icons are SF Symbols, drawn on every render (a render is ~75 ms with all of them).
let symbolSpecs: [String: (symbol: String, pointSize: CGFloat)] = [
    "awake": ("sun.max.fill", 16),
    "toggl-idle": ("power.circle", 16),
    "teams": ("person.bubble.fill", 14),
    "mail": ("envelope.fill", 15),
    "wifi": ("wifi", 14),
    "hotspot": ("personalhotspot", 13),
    "speaker": ("speaker.wave.2.fill", 13),
    "away": ("person.fill", 15),
]

// Brand logos are not SF Symbols, so they are drawn from SVG (size in points).
let svgIcons: [String: (svg: String, size: Int)] = [
    "github": (#"<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 16 16"><path fill="black" d="M8 0C3.58 0 0 3.58 0 8c0 3.54 2.29 6.53 5.47 7.59.4.07.55-.17.55-.38 0-.19-.01-.82-.01-1.49-2.01.37-2.53-.49-2.69-.94-.09-.23-.48-.94-.82-1.13-.28-.15-.68-.52-.01-.53.63-.01 1.08.58 1.23.82.72 1.21 1.87.87 2.33.66.07-.52.28-.87.51-1.07-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82.64-.18 1.32-.27 2-.27.68 0 1.36.09 2 .27 1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48 0 1.07-.01 1.93-.01 2.2 0 .21.15.46.55.38A8.013 8.013 0 0016 8c0-4.42-3.58-8-8-8z"/></svg>"#, 17),
]

func drawSymbol(_ name: String) -> Data {
    let img: NSImage
    let w: Int, h: Int
    if let logo = svgIcons[name] {
        img = NSImage(data: Data(logo.svg.utf8))!
        w = logo.size; h = logo.size
    } else {
        let spec = symbolSpecs[name]!
        let cfg = NSImage.SymbolConfiguration(pointSize: spec.pointSize, weight: .regular)
        img = NSImage(systemSymbolName: spec.symbol, accessibilityDescription: nil)!.withSymbolConfiguration(cfg)!
        w = Int(ceil(img.size.width)); h = Int(ceil(img.size.height))
    }
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w * 2, pixelsHigh: h * 2, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: w, height: h)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    img.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

func loadIcon(_ name: String) -> NSBitmapImageRep {
    NSBitmapImageRep(data: drawSymbol(name))!
}

func recolor(_ bmp: NSBitmapImageRep, to color: NSColor) {
    let rgb = color.usingColorSpace(.deviceRGB)!
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
    rgb.getRed(&r, green: &g, blue: &b, alpha: nil)
    guard let data = bmp.bitmapData else { return }
    let stride = bmp.bytesPerRow
    for y in 0..<bmp.pixelsHigh {
        for x in 0..<bmp.pixelsWide {
            let o = y * stride + x * 4
            if data[o + 3] > 0 {
                data[o]     = UInt8(r * 255)
                data[o + 1] = UInt8(g * 255)
                data[o + 2] = UInt8(b * 255)
            }
        }
    }
}

func renderIcon(_ a: [String]) -> String {
    func arg(_ i: Int, _ fallback: String = "") -> String { i < a.count ? a[i] : fallback }

    let batteryState = arg(0, "none")
    let wifiState = arg(1, "connected")
    let audioState = arg(2, "none")
    let copilotPct = Double(arg(3, "0")) ?? 0
    let githubActive = arg(4) == "true"
    let teamsState = arg(5, "none")
    let mailCount = Int(arg(6, "0")) ?? 0
    let outlookCount = Int(arg(7, "0")) ?? 0
    let claudePct = Double(arg(8, "none")) ?? -1   // -1 = no Claude row
    let lowpowerActive = arg(9) == "true"
    let amphetamineActive = arg(10) == "true"
    let togglIdle = arg(11) == "true"   // Toggl Track is open and no timer is running

    let canvasH = 36
    let isDark = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    let iconColor = isDark ? NSColor.white : NSColor.black
    let disabledColor = isDark ? NSColor(red: 0.7, green: 0.7, blue: 0.7, alpha: 0.8)
                               : NSColor(red: 0.3, green: 0.3, blue: 0.3, alpha: 0.8)
    let batteryColor = lowpowerActive ? NSColor(red: 0.2, green: 1, blue: 0.2, alpha: 1) : iconColor

    var awake: NSBitmapImageRep? = nil
    var awakeW = 0
    if amphetamineActive {
        awake = loadIcon("awake")
        awakeW = awake?.pixelsWide ?? 0
    }

    var toggl: NSBitmapImageRep? = nil
    var togglW = 0
    if togglIdle {
        toggl = loadIcon("toggl-idle")
        togglW = toggl?.pixelsWide ?? 0
    }

    var wifi: NSBitmapImageRep? = nil
    var wifiW = 0
    if wifiState == "disconnected" {
        wifi = loadIcon("wifi")
        wifiW = wifi?.pixelsWide ?? 0
    } else if wifiState == "hotspot" {
        wifi = loadIcon("hotspot")
        wifiW = wifi?.pixelsWide ?? 0
    }

    var audio: NSBitmapImageRep? = nil
    var audioW = 0
    if audioState == "speaker" {
        audio = loadIcon("speaker")
        audioW = audio?.pixelsWide ?? 0
    }

    let copilotW = copilotPct > 0 ? 36 : 0
    let claudeW = claudePct >= 0 ? 36 : 0

    var mail: NSBitmapImageRep? = nil
    var mailW = 0
    if mailCount + outlookCount > 0 {
        mail = loadIcon("mail")
        mailW = (mail?.pixelsWide ?? 0) + 10  // room for the badge
    }

    var github: NSBitmapImageRep? = nil
    var githubW = 0
    if githubActive {
        github = loadIcon("github")
        githubW = (github?.pixelsWide ?? 0) + 10  // room for the badge
    }

    var teams: NSBitmapImageRep? = nil
    var teamsW = 0
    let teamsUnread = teamsState.contains("unread")
    if teamsUnread {
        teams = loadIcon("teams")
        teamsW = (teams?.pixelsWide ?? 0) + (teamsUnread ? 10 : 0)  // room for the unread badge
    }

    var away: NSBitmapImageRep? = nil
    var awayW = 0
    let awayActive = teamsState.contains("away")
    if awayActive {
        away = loadIcon("away")
        awayW = away?.pixelsWide ?? 0
    }

    // The battery only shows below 75% on battery power, or when nothing else is showing.
    let batteryLevel = Int(batteryState.split(separator: "-").last ?? "0") ?? 0
    let lowOnBattery = batteryState.hasPrefix("battery-") && (batteryLevel < 75 || lowpowerActive)
    let otherIcons = awakeW > 0 || togglW > 0 || wifiW > 0 || audioW > 0 || copilotW > 0 || claudeW > 0 || mailW > 0 || githubW > 0 || teamsW > 0 || awayW > 0
    let batteryW = (batteryState != "none" && (lowOnBattery || !otherIcons)) ? 51 : 0
    let gap = 32
    var totalW = 0
    func addW(_ w: Int) { if w > 0 { totalW += (totalW > 0 ? gap : 0) + w } }
    // The battery is the leftmost icon
    addW(batteryW); addW(awakeW); addW(togglW); addW(wifiW); addW(audioW); addW(copilotW); addW(claudeW); addW(mailW); addW(githubW); addW(teamsW); addW(awayW)
    if totalW == 0 { totalW = 2 }  // nothing to show (no battery): a blank image instead of a crash

    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: totalW, pixelsHigh: canvasH, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: Double(totalW) / 2, height: Double(canvasH) / 2)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let scale = NSAffineTransform(); scale.scale(by: 0.5); scale.concat()

    func drawBadge(_ rect: NSRect, fill: NSColor, border: NSColor) {
        let path = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
        fill.setFill()
        path.fill()
        border.setStroke()
        path.lineWidth = 2
        path.stroke()
    }

    var xPos = 0

    if batteryW > 0 {
        let level = batteryLevel
        let charging = batteryState.hasPrefix("charging")
        let batH = 24, by = (canvasH - batH) / 2
        iconColor.setStroke()
        iconColor.setFill()
        let body = NSRect(x: xPos + 1, y: by + 1, width: 44, height: 22)
        let outline = NSBezierPath(roundedRect: body, xRadius: 6, yRadius: 6)
        outline.lineWidth = 2
        outline.stroke()
        NSBezierPath(roundedRect: NSRect(x: xPos + 47, y: by + 8, width: 4, height: 8), xRadius: 2, yRadius: 2).fill()
        let fillW = Int(36.0 * Double(level) / 100)
        if fillW > 0 {
            batteryColor.setFill()
            NSBezierPath(roundedRect: NSRect(x: xPos + 5, y: by + 5, width: max(fillW, 3), height: 14), xRadius: 2, yRadius: 2).fill()
        }
        if charging {
            let cx = Double(xPos) + 23, cy = Double(by) + 12
            let zoom = 1.3
            let bolt = NSBezierPath()
            bolt.move(to: NSPoint(x: cx + 1.5*zoom, y: cy + 7.5*zoom))
            bolt.line(to: NSPoint(x: cx - 4.5*zoom, y: cy - 0.5*zoom))
            bolt.line(to: NSPoint(x: cx - 0.5*zoom, y: cy - 0.5*zoom))
            bolt.line(to: NSPoint(x: cx - 1.5*zoom, y: cy - 7.5*zoom))
            bolt.line(to: NSPoint(x: cx + 4.5*zoom, y: cy + 0.5*zoom))
            bolt.line(to: NSPoint(x: cx + 0.5*zoom, y: cy + 0.5*zoom))
            bolt.close()
            // Solid bolt: a hole where the fill is behind it, the icon colour where the battery is empty.
            NSGraphicsContext.current?.compositingOperation = .clear
            bolt.fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            NSGraphicsContext.saveGraphicsState()
            let fillRect = NSRect(x: xPos + 5, y: by + 5, width: fillW > 0 ? max(fillW, 3) : 0, height: 14)
            let outsideFill = NSBezierPath(rect: NSRect(x: cx - 20, y: cy - 20, width: 40, height: 40))
            outsideFill.appendRect(fillRect)
            outsideFill.windingRule = .evenOdd
            outsideFill.setClip()
            batteryColor.setFill()
            bolt.fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        xPos += batteryW
    }

    if let awake = awake, awakeW > 0 {
        if xPos > 0 { xPos += gap }
        recolor(awake, to: iconColor)
        let awakeY = (canvasH - awake.pixelsHigh) / 2
        awake.draw(in: NSRect(x: xPos, y: awakeY, width: awake.pixelsWide, height: awake.pixelsHigh))
        xPos += awakeW
    }

    if let toggl = toggl, togglW > 0 {
        if xPos > 0 { xPos += gap }
        recolor(toggl, to: iconColor)
        let togglY = (canvasH - toggl.pixelsHigh) / 2
        toggl.draw(in: NSRect(x: xPos, y: togglY, width: toggl.pixelsWide, height: toggl.pixelsHigh))
        xPos += togglW
    }

    if let wifi = wifi, wifiW > 0 {
        if xPos > 0 { xPos += gap }
        recolor(wifi, to: wifiState == "hotspot" ? iconColor : disabledColor)
        let wifiY = (canvasH - wifi.pixelsHigh) / 2
        wifi.draw(in: NSRect(x: xPos, y: wifiY, width: wifi.pixelsWide, height: wifi.pixelsHigh))
        xPos += wifiW
    }

    if let audio = audio, audioW > 0 {
        if xPos > 0 { xPos += gap }
        recolor(audio, to: iconColor)
        let audioY = (canvasH - audio.pixelsHigh) / 2
        audio.draw(in: NSRect(x: xPos, y: audioY, width: audio.pixelsWide, height: audio.pixelsHigh))
        xPos += audioW
    }

    // Donut chart: the ring is the icon colour, the used share is revealed clockwise in grey fading to red.
    func drawDonut(_ percent: Double, at x: Int) {
        let clamped = max(0.0, min(100.0, percent))
        let normalColor: NSColor = isDark ? .white : NSColor(srgbRed: 30/255, green: 30/255, blue: 30/255, alpha: 1)
        let revealedColor: NSColor = {
            guard clamped > 75 else { return NSColor(srgbRed: 144/255, green: 152/255, blue: 158/255, alpha: 1) }
            let t = CGFloat((clamped - 75) / 25)
            return NSColor(srgbRed: (144 + (197-144)*t)/255,
                           green:   (152 + (17-152)*t)/255,
                           blue:    (158 + (30-158)*t)/255, alpha: 1)
        }()
        let center = NSPoint(x: Double(x) + 18, y: Double(canvasH) / 2)
        let outerR: CGFloat = 16, innerR: CGFloat = 8
        func donutPath() -> NSBezierPath {
            let p = NSBezierPath(); p.windingRule = .evenOdd
            p.appendArc(withCenter: center, radius: outerR, startAngle: 0, endAngle: 360)
            p.appendArc(withCenter: center, radius: innerR, startAngle: 0, endAngle: 360)
            return p
        }
        normalColor.setFill(); donutPath().fill()
        NSGraphicsContext.saveGraphicsState()
        donutPath().setClip()
        revealedColor.setFill()
        let wedge = NSBezierPath()
        wedge.move(to: center)
        wedge.appendArc(withCenter: center, radius: outerR + 1, startAngle: 90,
                        endAngle: 90 - CGFloat(clamped / 100.0 * 360.0), clockwise: true)
        wedge.close(); wedge.fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    if copilotW > 0 {
        if xPos > 0 { xPos += gap }
        drawDonut(copilotPct, at: xPos)
        xPos += copilotW
    }

    if claudeW > 0 {
        if xPos > 0 { xPos += gap }
        drawDonut(claudePct, at: xPos)
        xPos += claudeW
    }

    let amberBadge = (fill: NSColor(red: 240/255, green: 170/255, blue: 20/255, alpha: 1),
                      border: NSColor(red: 140/255, green: 90/255, blue: 0, alpha: 1))

    // Draws a recoloured icon at x with a badge on its top-right corner.
    func drawBadgedIcon(_ icon: NSBitmapImageRep, at x: Int, tint: NSColor? = nil, badge: (fill: NSColor, border: NSColor)?) {
        recolor(icon, to: tint ?? iconColor)
        let y = (canvasH - icon.pixelsHigh) / 2
        icon.draw(in: NSRect(x: x, y: y, width: icon.pixelsWide, height: icon.pixelsHigh))
        guard let badge = badge else { return }
        let r = 8.0
        drawBadge(NSRect(x: Double(x + icon.pixelsWide) - 6, y: Double(canvasH) - 2 * r - 1, width: 2 * r, height: 2 * r),
                  fill: badge.fill, border: badge.border)
    }

    if let mail = mail, mailW > 0 {
        if xPos > 0 { xPos += gap }
        drawBadgedIcon(mail, at: xPos, badge: amberBadge)
        xPos += mailW
    }

    if let github = github, githubW > 0 {
        if xPos > 0 { xPos += gap }
        drawBadgedIcon(github, at: xPos, badge: amberBadge)
        xPos += githubW
    }

    if let teams = teams, teamsW > 0 {
        if xPos > 0 { xPos += gap }
        drawBadgedIcon(teams, at: xPos, badge: amberBadge)
        xPos += teamsW
    }

    if let away = away, awayW > 0 {
        if xPos > 0 { xPos += gap }
        drawBadgedIcon(away, at: xPos, tint: disabledColor, badge: nil)
        xPos += awayW
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!.base64EncodedString()
}

// MARK: - Audio

func defaultOutputDevice() -> AudioDeviceID? {
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                          mScope: kAudioObjectPropertyScopeGlobal,
                                          mElement: kAudioObjectPropertyElementMain)
    var id: AudioDeviceID = 0
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr else {
        return nil
    }
    return id
}

func deviceName(_ id: AudioDeviceID) -> String {
    var addr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                          mScope: kAudioObjectPropertyScopeGlobal,
                                          mElement: kAudioObjectPropertyElementMain)
    var ref: Unmanaged<CFString>? = nil
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &ref) == noErr, let name = ref else { return "" }
    return name.takeRetainedValue() as String
}

func isMuted(_ id: AudioDeviceID) -> Bool {
    var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                          mScope: kAudioDevicePropertyScopeOutput,
                                          mElement: kAudioObjectPropertyElementMain)
    guard AudioObjectHasProperty(id, &addr) else { return false }
    var muted: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &muted) == noErr else { return false }
    return muted != 0
}

func audioState() -> String {
    guard let device = defaultOutputDevice() else { return "speaker" }
    if isMuted(device) { return "none" }
    let name = deviceName(device)
    let isSpeaker = name.isEmpty || name.contains("MacBook") || name.contains("Built") || name.contains("Speaker")
    return isSpeaker ? "speaker" : "headphones"
}

// MARK: - Usage figures (copilot-aic and codeburn JSON)

func jsonObject(_ data: Data) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
}

func number(_ d: [String: Any], _ key: String) -> Double? {
    (d[key] as? NSNumber)?.doubleValue
}

// Thousands separators with no decimals, like Python's format(x, ",.0f").
func grouped(_ v: Double) -> String {
    let whole = v.rounded(.toNearestOrEven)
    let digits = Array(String(Int(whole).magnitude))
    var out = ""
    for (i, c) in digits.enumerated() {
        if i > 0 && (digits.count - i) % 3 == 0 { out.append(",") }
        out.append(c)
    }
    return (whole < 0 ? "-" : "") + out
}

// Reads copilot-aic --json from stdin and writes the donut percentage and the menu rows to two files.
// Same output as the Python it replaces: an empty pair of files when there is no usage yet.
func copilotStats(pctPath: String, statsPath: String, minPct: Double) {
    let d = jsonObject(FileHandle.standardInput.readDataToEndOfFile())
    guard let usedToday = number(d, "used_today"), usedToday > 0 else {
        try? "".write(toFile: pctPath, atomically: true, encoding: .utf8)
        try? "".write(toFile: statsPath, atomically: true, encoding: .utf8)
        return
    }
    guard let pct = number(d, "used_today_pct"), let month = d["month"] as? String,
          let workedDays = number(d, "worked_days"), let daysTotal = number(d, "days_total"),
          let monthlyBudget = number(d, "monthly_budget"), let usedMonth = number(d, "used_month"),
          let usedMonthPct = number(d, "used_month_pct"), let remainingMonth = number(d, "remaining_month"),
          let idealDaily = number(d, "ideal_daily"), let todaysBudget = number(d, "todays_budget"),
          let remainingToday = number(d, "remaining_today") else {
        exit(1)  // a field is missing: write nothing, so the plugin keeps its previous figures
    }

    func percent(_ v: Double) -> String { String(format: "%.0f", v) }
    func amount(_ v: Double) -> String {
        v.rounded(.toNearestOrEven) < 0 ? "over budget by \(grouped(-v)) AIC" : "\(grouped(v)) AIC"
    }

    // The toolbar donut is only drawn from minPct usage; the stats rows always show.
    let donut = pct >= minPct ? String(format: "%.6f\n", pct) : ""
    try? donut.write(toFile: pctPath, atomically: true, encoding: .utf8)

    let lines = [
        "Copilot (\(Int(pct))% used)",
        "-- \(month) · working day \(Int(workedDays)) of \(Int(daysTotal)) | refresh=true",
        "-- --- | refresh=true",
        "-- Monthly budget: \(grouped(monthlyBudget)) AIC | refresh=true",
        "-- Used this month: \(grouped(usedMonth)) AIC (\(percent(usedMonthPct))%) | refresh=true",
        "-- Remaining: \(amount(remainingMonth)) | refresh=true",
        "-- --- | refresh=true",
        "-- Baseline per working day: \(grouped(idealDaily)) AIC | refresh=true",
        "-- Today's budget: \(grouped(todaysBudget)) AIC | refresh=true",
        "-- Used today: \(grouped(usedToday)) AIC (\(percent(pct))%) | refresh=true",
        "-- Remaining: \(amount(remainingToday)) | refresh=true",
    ]
    try? (lines.joined(separator: "\n") + "\n").write(toFile: statsPath, atomically: true, encoding: .utf8)
}

// Reads codeburn status --format json from stdin and prints month=<USD> and today=<USD>.
// Prints nothing if the JSON is unusable; prints only month= if today is missing (as the Python did).
func codeburnTotals() {
    let d = jsonObject(FileHandle.standardInput.readDataToEndOfFile())
    guard let month = (d["month"] as? [String: Any]).flatMap({ number($0, "cost") }) else { return }
    print(String(format: "month=%.2f", month))
    guard let today = (d["today"] as? [String: Any]).flatMap({ number($0, "cost") }) else { return }
    print(String(format: "today=%.2f", today))
}

// MARK: - Actions

func wifiOff() {
    CWWiFiClient.shared().interface()?.disassociate()
}

func lockScreen() {
    // Private login.framework call
    guard let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_NOW),
          let symbol = dlsym(handle, "SACLockScreenImmediate") else { exit(1) }
    typealias LockScreen = @convention(c) () -> Void
    unsafeBitCast(symbol, to: LockScreen.self)()
}

// MARK: - Dispatch

let argv = Array(CommandLine.arguments.dropFirst())
switch argv.first ?? "" {
case "render-icon": print(renderIcon(Array(argv.dropFirst())))
case "audio-state": print(audioState())
case "copilot-stats" where argv.count == 4:
    copilotStats(pctPath: argv[1], statsPath: argv[2], minPct: Double(argv[3]) ?? 25)
case "codeburn-totals": codeburnTotals()
case "wifi-off": wifiOff()
case "lock": lockScreen()
default:
    FileHandle.standardError.write("usage: toolbox-helper render-icon|audio-state|copilot-stats|codeburn-totals|wifi-off|lock\n".data(using: .utf8)!)
    exit(2)
}
