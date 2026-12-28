import AppKit

// Finder supplies both icons. Only the installation instructions are baked into the background.
guard CommandLine.arguments.count == 4 else {
  fputs("Expected application name, version and compatibility text.\n", stderr)
  exit(2)
}
let product = CommandLine.arguments[1]
let version = CommandLine.arguments[2]
let compatibility = CommandLine.arguments[3]
let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
let size = NSSize(width: 600, height: 360)
let canvas = NSRect(origin: .zero, size: size)
let left = NSPoint(x: 154, y: 176)
let right = NSPoint(x: 446, y: 176)

func ink(_ rgb: UInt32, _ opacity: CGFloat = 1) -> NSColor {
  NSColor(
    srgbRed: CGFloat(rgb >> 16) / 255,
    green: CGFloat((rgb >> 8) & 255) / 255,
    blue: CGFloat(rgb & 255) / 255, alpha: opacity)
}
func text(_ string: String, x: CGFloat = 300, top: CGFloat, font: NSFont, color: NSColor) {
  let label = NSAttributedString(
    string: string, attributes: [.font: font, .foregroundColor: color])
  let extent = label.size()
  label.draw(at: .init(x: (x - extent.width * 0.5).rounded(), y: size.height - top - extent.height))
}
func spot(_ point: NSPoint, _ radius: CGFloat, _ color: UInt32, _ intensity: CGFloat) {
  NSGradient(starting: ink(color, intensity), ending: ink(color, 0))!.draw(
    fromCenter: point, radius: 0, toCenter: point, radius: radius,
    options: .drawsBeforeStartingLocation)
}
func ripples(_ point: NSPoint, _ tone: UInt32) {
  spot(point, 150, tone, 0.12)
  NSGraphicsContext.saveGraphicsState()
  let ctx = NSGraphicsContext.current!.cgContext
  ctx.beginTransparencyLayer(auxiliaryInfo: nil)
  for (r, alpha) in [(68.0, 0.89), (86.0, 0.58), (110.0, 0.33), (141.0, 0.18)] {
    let p = NSBezierPath(
      ovalIn: NSRect(x: point.x - r, y: point.y - r, width: 2 * r, height: 2 * r))
    p.lineWidth = 1.4
    ink(0xFFFFFF, alpha).setStroke()
    p.stroke()
  }
  ctx.setBlendMode(.destinationIn)
  let mask = NSGradient(
    colors: [ink(0xffffff, 0), ink(0xffffff, 1)], atLocations: [0, 1], colorSpace: .sRGB)!
  mask.draw(
    from: .init(x: 0, y: 116), to: .init(x: 0, y: 149),
    options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation])
  ctx.endTransparencyLayer()
  NSGraphicsContext.restoreGraphicsState()
}
func artwork() {
  NSGradient(colors: [ink(0xdef0ff), ink(0xF2FAFF), ink(0xdefaf5)])!.draw(in: canvas, angle: 14)
  spot(.init(x: 70, y: 42), 260, 0x87c3ff, 0.35)
  spot(.init(x: 540, y: 276), 260, 0x80edd8, 0.35)
  ripples(left, 0x61baff)
  ripples(right, 0x49dfcf)
  spot(.init(x: 315, y: 318), 195, 0xFFFFFF, 0.94)
  spot(.init(x: 305, y: 50), 182, 0xFFFFFF, 0.48)
  text("安装 \(product)", top: 32, font: .systemFont(ofSize: 27, weight: .bold), color: ink(0x122d42))
  text(
    "将 \(product) 拖入右侧的「应用程序」文件夹", top: 75, font: .systemFont(ofSize: 14, weight: .medium),
    color: ink(0x37566c))
  let arrow = NSBezierPath()
  arrow.lineCapStyle = .round
  arrow.lineJoinStyle = .round
  arrow.lineWidth = 4.7
  arrow.move(to: .init(x: 278, y: 176))
  arrow.line(to: .init(x: 322, y: 176))
  arrow.move(to: .init(x: 309, y: 189))
  arrow.line(to: .init(x: 322, y: 176))
  arrow.line(to: .init(x: 309, y: 163))
  ink(0x087de5).setStroke()
  arrow.stroke()
  text(
    "\(version)   ·   \(compatibility)", top: 311, font: .systemFont(ofSize: 12, weight: .medium),
    color: ink(0x416379))
}

func render(_ scale: Int) throws {
  let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: 600 * scale, pixelsHigh: 360 * scale, bitsPerSample: 8,
    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
    bitsPerPixel: 0)!
  rep.size = size
  let context = NSGraphicsContext(bitmapImageRep: rep)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = context
  context.imageInterpolation = .high
  artwork()
  context.flushGraphics()
  NSGraphicsContext.restoreGraphicsState()
  let filename = scale == 1 ? "Install.tiff" : "Install@2x.tiff"
  let data = rep.tiffRepresentation(using: .lzw, factor: 0)!
  try data.write(to: directory.appendingPathComponent(filename), options: .atomic)
}

try render(1)
try render(2)
