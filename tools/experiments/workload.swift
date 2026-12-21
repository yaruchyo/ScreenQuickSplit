import AVFoundation
// Compiled locally by the authorized Zoom/OBS benchmark. No third-party dependencies.
import AppKit

extension NSScreen {
  var displayID: CGDirectDisplayID {
    (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
  }
}

struct Failure: Error {
  let message: String
  init(_ message: String) { self.message = message }
}

func screen(_ pid: Int? = nil) throws -> NSScreen {
  let screens = NSScreen.screens
  let split = screens.count == 3
  let targetName = split ? "Screen Quick Split Presentation" : "DELL U3425WE"
  guard split || screens.count == 2,
    let target = screens.first(where: { $0.localizedName == targetName }),
    target.frame.size == CGSize(width: split ? 2560 : 3440, height: 1440),
    target.backingScaleFactor == 1, target.maximumFramesPerSecond == 120,
    !split
      || screens.contains(where: {
        $0.localizedName == "Screen Quick Split Private"
          && $0.frame.size == CGSize(width: 880, height: 1440) && $0.maximumFramesPerSecond == 120
      }),
    let id = target.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
    screens.filter({ CGDisplayIsBuiltin($0.displayID) != 0 }).count == 1,
    target.displayID != 0, CGDisplayIsInMirrorSet(target.displayID) == 0,
    let mode = CGDisplayCopyDisplayMode(target.displayID), abs(mode.refreshRate - 120) < 0.5
  else { throw Failure("Expected the unscaled Dell or 2560+880 Presentation layout") }
  guard let pid else { return target }
  guard
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0)
      as? [[String: Any]]
  else { throw Failure("No window inventory") }
  let borders = windows.compactMap { window -> CGRect? in
    guard window["kCGWindowOwnerPID"] as? Int == pid,
      (window["kCGWindowLayer"] as? Int ?? 0) > 1_000_000,
      let raw = window["kCGWindowBounds"] as? NSDictionary,
      let bounds = CGRect(dictionaryRepresentation: raw), bounds.width > 800
    else { return nil }
    return bounds
  }
  guard borders == [CGDisplayBounds(id.uint32Value)] else {
    throw Failure("Zoom share border mismatch")
  }
  return target
}

func markers(_ target: NSScreen) -> [NSWindow] {
  var windows = [NSWindow]()
  for s in NSScreen.screens where s === target || s.localizedName == "Screen Quick Split Private" {
    let window = NSWindow(
      contentRect: s.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.level = .floating
    window.ignoresMouseEvents = true
    window.hasShadow = false
    window.backgroundColor = .magenta
    if s === target, let view = window.contentView {
      let inset = (s.frame.width - 2560) / 2
      window.backgroundColor = .blue
      view.wantsLayer = true
      let top = CALayer()
      top.backgroundColor = NSColor.green.cgColor
      top.frame = CGRect(x: 0, y: 720, width: s.frame.width, height: 720)
      view.layer?.addSublayer(top)
      let bar = CALayer()
      bar.backgroundColor = NSColor.white.cgColor
      bar.frame = CGRect(x: inset, y: 400, width: 200, height: 600)
      view.layer?.addSublayer(bar)
      let motion = CABasicAnimation(keyPath: "position.x")
      motion.fromValue = inset + 100
      motion.toValue = inset + 2460
      motion.duration = 1.2
      motion.autoreverses = true
      motion.repeatCount = .infinity
      bar.add(motion, forKey: "move")
    }
    window.orderFrontRegardless()
    windows.append(window)
  }
  CATransaction.flush()
  return windows
}

func sweep(_ pid: Int, _ output: URL) throws {
  let app = NSApplication.shared
  app.setActivationPolicy(.accessory)
  let target = try screen(pid)
  guard AXIsProcessTrusted(), let original = CGEvent(source: nil)?.location else {
    throw Failure("Accessibility required")
  }
  defer { CGWarpMouseCursorPosition(original) }
  let x = target.frame.midX
  let y = NSScreen.screens[0].frame.height - target.frame.minY
  func move(_ point: CGPoint, dy: Int64 = 0) throws {
    guard
      let event = CGEvent(
        mouseEventSource: nil, mouseType: .mouseMoved,
        mouseCursorPosition: point, mouseButton: .left)
    else { throw Failure("Mouse event unavailable") }
    event.setIntegerValueField(.mouseEventDeltaY, value: dy)
    event.post(tap: .cghidEventTap)
  }
  let park = CGPoint(x: x, y: y - 250)
  let start = ProcessInfo.processInfo.systemUptime
  let wall = Date().timeIntervalSince1970
  var gates = [Double]()
  var sent = [[Double]]()
  try move(park)
  RunLoop.main.run(until: Date(timeIntervalSinceNow: 1))
  for cycle in 0..<4 {
    guard try screen(pid).frame == target.frame else { throw Failure("Layout changed") }
    let origin = ProcessInfo.processInfo.systemUptime
    while ProcessInfo.processInfo.systemUptime - origin < 0.78 {
      let u = ProcessInfo.processInfo.systemUptime - origin
      let point = CGPoint(x: x, y: min(y - 250 + 750 * u, y - 1 / 64))
      CGWarpMouseCursorPosition(point)
      try move(point, dy: 9)
      Thread.sleep(forTimeInterval: 0.012)
    }
    let gate = ProcessInfo.processInfo.systemUptime
    gates.append(gate - start)
    for i in 0..<528 {
      let u = Double(i) / 120
      let delay = gate + u - ProcessInfo.processInfo.systemUptime
      if delay < -0.009 { continue }
      if delay > 0 { Thread.sleep(forTimeInterval: delay) }
      let dx = 590 * (1 - abs((2 * u + 1).truncatingRemainder(dividingBy: 4) - 2))
      try move(CGPoint(x: x + dx, y: y - 31))
      sent.append([ProcessInfo.processInfo.systemUptime - start, dx])
    }
    try move(park)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: cycle == 1 ? 15 : 0.9))
  }
  try JSONSerialization.data(
    withJSONObject: ["unix": wall, "gates": gates, "sent": sent] as [String: Any]
  ).write(to: output)
  guard sent.count > 1950 else { throw Failure("Insufficient movement events") }
}

// Sample the synthetic 1080p recording only. No frames are exported.
func inspect(_ url: URL) throws {
  let asset = AVURLAsset(url: url)
  guard let track = asset.tracks(withMediaType: .video).first,
    track.naturalSize == CGSize(width: 1920, height: 1080), abs(track.nominalFrameRate - 60) < 0.2
  else { throw Failure("Expected 1080p60 video") }
  let reader = try AVAssetReader(asset: asset)
  let output = AVAssetReaderTrackOutput(
    track: track,
    outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
  reader.add(output)
  guard reader.startReading() else { throw Failure("Cannot decode recording") }
  var prev = [Bool]()
  var changes = [Int]()
  var sweeps = [Int]()
  var count = 0
  var correct = 0
  var leaks = 0
  var motion = 0
  var last = -1
  while let sample = output.copyNextSampleBuffer(), let pixel = sample.imageBuffer {
    guard CVPixelBufferGetWidth(pixel) == 1920, CVPixelBufferGetHeight(pixel) == 1080,
      CVPixelBufferLockBaseAddress(pixel, .readOnly) == kCVReturnSuccess
    else { throw Failure("Invalid frame") }
    defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
    guard let bytes = CVPixelBufferGetBaseAddress(pixel)?.assumingMemoryBound(to: UInt8.self) else {
      throw Failure("No pixels")
    }
    let row = CVPixelBufferGetBytesPerRow(pixel)
    func color(_ x: Int, _ y: Int) -> Int {
      let i = y * row + x * 4
      return (bytes[i] > 150 ? 1 : 0) + (bytes[i + 1] > 150 ? 2 : 0) + (bytes[i + 2] > 150 ? 4 : 0)
    }
    count += 1
    if color(420, 250) == 5 && color(420, 800) == 5 { leaks += 1 }
    if color(500, 250) == 2 && color(500, 800) == 1 { correct += 1 }
    let pos = stride(from: 0, to: 1920, by: 4).first { color($0, 530) == 7 } ?? -1
    if pos != last && pos >= 0 { motion += 1 }
    last = pos
    var band = [Bool]()
    for y in stride(from: 1014, through: 1050, by: 2) {
      for x in 380..<1540 {
        let i = y * row + x * 4
        let luma = 19 * Int(bytes[i]) + 183 * Int(bytes[i + 1]) + 54 * Int(bytes[i + 2])
        band.append(luma > 105 * 256)
      }
    }
    if band.filter({ $0 }).count > 500 {
      changes.append(zip(prev, band).filter { $0 != $1 }.count)
    } else {
      if changes.count > 230 {
        let mid = changes.count / 2
        sweeps.append(changes[(mid - 112)...(mid + 112)].filter { $0 < 75 }.count)
      }
      changes.removeAll(keepingCapacity: true)
    }
    prev = band
  }
  guard reader.status == .completed else { throw Failure("Incomplete recording") }
  let result: [String: Any] = [
    "frames": count, "correct": correct, "private_hits": leaks, "motion_changes": motion,
    "dock": sweeps,
  ]
  print(String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self))
}

let args = CommandLine.arguments
do {
  switch args.dropFirst().first {
  case "layout" where args.count == 2:
    let target = try screen()
    guard let uuid = CGDisplayCreateUUIDFromDisplayID(target.displayID)?.takeRetainedValue(),
      let index = NSScreen.screens.firstIndex(of: target)
    else { throw Failure("Missing display identity") }
    let split = NSScreen.screens.count == 3
    guard split ? index == 0 : index == 1 else { throw Failure("Unverified Zoom desktop order") }
    let info: [String: Any] = [
      "mode": split ? "split" : "native", "width": Int(target.frame.width),
      "number": index + 1, "uuid": CFUUIDCreateString(nil, uuid)! as String, "id": target.displayID,
      "x": target.frame.minX, "y": target.frame.minY,
    ]
    print(String(decoding: try JSONSerialization.data(withJSONObject: info), as: UTF8.self))
  case "inspect" where args.count == 3: try inspect(URL(fileURLWithPath: args[2]))
  case "markers" where args.count == 4:
    NSApplication.shared.setActivationPolicy(.accessory)
    guard AXIsProcessTrusted() else { throw Failure("Accessibility required") }
    let windows = markers(try screen())
    CATransaction.flush()
    try Data().write(to: URL(fileURLWithPath: args[3]))
    withExtendedLifetime(windows) { RunLoop.main.run() }
  case "preflight" where args.count == 3: _ = try screen(Int(args[2]) ?? -1)
  case "sweep" where args.count == 4: try sweep(Int(args[2]) ?? -1, URL(fileURLWithPath: args[3]))
  default: throw Failure("Invalid workload arguments")
  }
} catch {
  fputs("\(error)\n", stderr)
  exit(1)
}
