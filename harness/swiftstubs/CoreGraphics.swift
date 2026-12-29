// Type-checking stub of the subset of CoreGraphics used by the app. Not runnable.
// CGFloat, CGPoint, CGSize and CGRect come from Linux Foundation, which
// declares them as Apple's do (CGFloat a struct with implicit Double
// conversion). The CF types are their toll-free-bridged NS classes.
@_exported import Foundation
public typealias CFData = NSData
public typealias CFMutableData = NSMutableData
public typealias CFString = NSString
public typealias CFDictionary = NSDictionary
public typealias CFArray = NSArray
public typealias CFURL = NSURL
public typealias CFTypeRef = AnyObject
public struct CGVector: Equatable { public var dx: CGFloat; public var dy: CGFloat
  public init(dx: CGFloat, dy: CGFloat) { self.dx = dx; self.dy = dy }; public init() { dx = 0; dy = 0 }
  public static let zero = CGVector() }
public struct CGAffineTransform: Equatable {
  public var a, b, c, d, tx, ty: CGFloat
  public init(a: CGFloat, b: CGFloat, c: CGFloat, d: CGFloat, tx: CGFloat, ty: CGFloat) { self.a = a; self.b = b; self.c = c; self.d = d; self.tx = tx; self.ty = ty }
  public init(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat, _ tx: CGFloat, _ ty: CGFloat) { self.a = a; self.b = b; self.c = c; self.d = d; self.tx = tx; self.ty = ty }
  public init() { self.init(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0) }
  public init(translationX: CGFloat, y: CGFloat) { self.init(a: 1, b: 0, c: 0, d: 1, tx: translationX, ty: y) }
  public init(scaleX: CGFloat, y: CGFloat) { self.init(a: scaleX, b: 0, c: 0, d: y, tx: 0, ty: 0) }
  public init(rotationAngle: CGFloat) { self.init() }
  public static let identity = CGAffineTransform()
  public var isIdentity: Bool { self == .identity }
  public func translatedBy(x: CGFloat, y: CGFloat) -> CGAffineTransform { self }
  public func scaledBy(x: CGFloat, y: CGFloat) -> CGAffineTransform { self }
  public func rotated(by angle: CGFloat) -> CGAffineTransform { self }
  public func concatenating(_ t: CGAffineTransform) -> CGAffineTransform { self }
  public func inverted() -> CGAffineTransform { self } }
extension CGPoint { public func applying(_ t: CGAffineTransform) -> CGPoint { self } }
extension CGSize { public func applying(_ t: CGAffineTransform) -> CGSize { self } }
extension CGRect { public func applying(_ t: CGAffineTransform) -> CGRect { self } }
/// (Foundation's on Apple platforms; Linux has none.)
public class NSFileCoordinator {
  public struct ReadingOptions: OptionSet { public let rawValue: UInt; public init(rawValue: UInt) { self.rawValue = rawValue }
    public static let withoutChanges = ReadingOptions(rawValue: 1) }
  public init() {}
  public func coordinate(readingItemAt url: URL, options: ReadingOptions = [], error: inout NSError?, byAccessor reader: (URL) -> Void) { reader(url) } }
public enum CGColorSpaceModel { case unknown, monochrome, rgb, cmyk, lab, deviceN, indexed, pattern, XYZ }
public class CGColorSpace {
  public var model: CGColorSpaceModel { .rgb }
  public func copyICCData() -> CFData? { nil }
  public static let sRGB = "kCGColorSpaceSRGB" as CFString; public static let linearSRGB = "kCGColorSpaceLinearSRGB" as CFString
  public static let genericGrayGamma2_2 = "kCGColorSpaceGenericGrayGamma2_2" as CFString; public static let displayP3 = "kCGColorSpaceDisplayP3" as CFString
  public static let linearGray = "kCGColorSpaceLinearGray" as CFString
  public init?(name: CFString) {}; public var numberOfComponents: Int { 3 }; public var name: CFString? { nil } }
public func CGColorSpaceCreateDeviceGray() -> CGColorSpace { CGColorSpace(name: CGColorSpace.sRGB)! }
public func CGColorSpaceCreateDeviceRGB() -> CGColorSpace { CGColorSpace(name: CGColorSpace.sRGB)! }
public class CGColor { public init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {}; public init(gray: CGFloat, alpha: CGFloat) {}
  public init(srgbRed: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {}; public init(genericGrayGamma2_2Gray: CGFloat, alpha: CGFloat) {}
  public static let black = CGColor(gray: 0, alpha: 1); public static let white = CGColor(gray: 1, alpha: 1); public static let clear = CGColor(gray: 0, alpha: 0)
  public var components: [CGFloat]? { nil }; public var alpha: CGFloat { 1 }; public var numberOfComponents: Int { 4 }
  public func copy(alpha: CGFloat) -> CGColor? { self } }
public enum CGImageAlphaInfo: UInt32 { case none, premultipliedLast, premultipliedFirst, last, first, noneSkipLast, noneSkipFirst, alphaOnly }
public struct CGBitmapInfo: OptionSet { public let rawValue: UInt32; public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let alphaInfoMask = CGBitmapInfo(rawValue: 0x1F); public static let floatComponents = CGBitmapInfo(rawValue: 1 << 8)
  public static let byteOrderMask = CGBitmapInfo(rawValue: 0x7000); public static let byteOrderDefault = CGBitmapInfo(rawValue: 0)
  public static let byteOrder16Little = CGBitmapInfo(rawValue: 1 << 12); public static let byteOrder32Little = CGBitmapInfo(rawValue: 2 << 12)
  public static let byteOrder16Big = CGBitmapInfo(rawValue: 3 << 12); public static let byteOrder32Big = CGBitmapInfo(rawValue: 4 << 12)
  public static var byteOrder32Host: CGBitmapInfo { .byteOrder32Little } }
public enum CGColorRenderingIntent: Int32 { case defaultIntent, absoluteColorimetric, relativeColorimetric, perceptual, saturation }
public enum CGInterpolationQuality: Int32 { case `default`, none, low, medium, high }
public enum CGBlendMode: Int32 { case normal, multiply, screen, overlay, darken, lighten, colorDodge, colorBurn, softLight, hardLight, difference, exclusion, hue, saturation, color, luminosity, clear, copy, sourceIn, sourceOut, sourceAtop, destinationOver, destinationIn, destinationOut, destinationAtop, xor, plusDarker, plusLighter }
public enum CGLineCap: Int32 { case butt, round, square }
public enum CGLineJoin: Int32 { case miter, round, bevel }
public enum CGPathFillRule: Int { case winding, evenOdd }
public class CGDataProvider { public init?(data: CFData) {}; public var data: CFData? { nil } }
public class CGImage {
  public init?(width: Int, height: Int, bitsPerComponent: Int, bitsPerPixel: Int, bytesPerRow: Int, space: CGColorSpace,
               bitmapInfo: CGBitmapInfo, provider: CGDataProvider, decode: UnsafePointer<CGFloat>?, shouldInterpolate: Bool,
               intent: CGColorRenderingIntent) {}
  public var width: Int { 0 }; public var height: Int { 0 }; public var bitsPerComponent: Int { 8 }; public var bitsPerPixel: Int { 32 }
  public var bytesPerRow: Int { 0 }; public var colorSpace: CGColorSpace? { nil }; public var alphaInfo: CGImageAlphaInfo { .none }
  public var bitmapInfo: CGBitmapInfo { [] }; public var dataProvider: CGDataProvider? { nil }
  public func cropping(to rect: CGRect) -> CGImage? { self }
  public func copy(colorSpace: CGColorSpace) -> CGImage? { self } }
public enum CGPathElementType: Int32 { case moveToPoint, addLineToPoint, addQuadCurveToPoint, addCurveToPoint, closeSubpath }
public struct CGPathElement { public var type: CGPathElementType; public var points: UnsafeMutablePointer<CGPoint> }
public class CGPath {
  public init() {}
  public func applyWithBlock(_ block: (UnsafePointer<CGPathElement>) -> Void) {}
  public func normalized(using rule: CGPathFillRule = .winding) -> CGPath { self }
  public func union(_ o: CGPath, using rule: CGPathFillRule = .winding) -> CGPath { self }
  public func intersection(_ o: CGPath, using rule: CGPathFillRule = .winding) -> CGPath { self }
  public func subtracting(_ o: CGPath, using rule: CGPathFillRule = .winding) -> CGPath { self }
  public func symmetricDifference(_ o: CGPath, using rule: CGPathFillRule = .winding) -> CGPath { self }
  public func lineIntersection(_ o: CGPath, using rule: CGPathFillRule = .winding) -> CGPath { self }
  public func lineSubtracting(_ o: CGPath, using rule: CGPathFillRule = .winding) -> CGPath { self }
  public func componentsSeparated(using rule: CGPathFillRule = .winding) -> [CGPath] { [] }
  public func flattened(threshold: CGFloat) -> CGPath { self }
  public var boundingBox: CGRect { .zero }; public var boundingBoxOfPath: CGRect { .zero }; public var isEmpty: Bool { true }
  public var currentPoint: CGPoint { .zero }
  public func contains(_ p: CGPoint, using rule: CGPathFillRule = .winding, transform: CGAffineTransform = .identity) -> Bool { false }
  public func copy(strokingWithWidth w: CGFloat, lineCap: CGLineCap, lineJoin: CGLineJoin, miterLimit: CGFloat, transform: CGAffineTransform = .identity) -> CGPath { self }
  public func copy(using transform: UnsafePointer<CGAffineTransform>?) -> CGPath? { self }
  public func mutableCopy() -> CGMutablePath? { CGMutablePath() }
  public convenience init(rect: CGRect, transform: UnsafePointer<CGAffineTransform>?) { self.init() }
  public convenience init(ellipseIn rect: CGRect, transform: UnsafePointer<CGAffineTransform>?) { self.init() }
  public convenience init(roundedRect rect: CGRect, cornerWidth: CGFloat, cornerHeight: CGFloat, transform: UnsafePointer<CGAffineTransform>?) { self.init() } }
public class CGMutablePath: CGPath {
  public override init() {}
  public func move(to p: CGPoint, transform: CGAffineTransform = .identity) {}
  public func addLine(to p: CGPoint, transform: CGAffineTransform = .identity) {}
  public func addLines(between points: [CGPoint], transform: CGAffineTransform = .identity) {}
  public func addQuadCurve(to end: CGPoint, control: CGPoint, transform: CGAffineTransform = .identity) {}
  public func addCurve(to end: CGPoint, control1: CGPoint, control2: CGPoint, transform: CGAffineTransform = .identity) {}
  public func addRect(_ r: CGRect, transform: CGAffineTransform = .identity) {}
  public func addRects(_ r: [CGRect], transform: CGAffineTransform = .identity) {}
  public func addEllipse(in r: CGRect, transform: CGAffineTransform = .identity) {}
  public func addRoundedRect(in r: CGRect, cornerWidth: CGFloat, cornerHeight: CGFloat, transform: CGAffineTransform = .identity) {}
  public func addArc(center: CGPoint, radius: CGFloat, startAngle: CGFloat, endAngle: CGFloat, clockwise: Bool, transform: CGAffineTransform = .identity) {}
  public func addPath(_ p: CGPath, transform: CGAffineTransform = .identity) {}
  public func closeSubpath() {} }
public struct CGGradientDrawingOptions: OptionSet { public var rawValue: UInt32; public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let drawsBeforeStartLocation = CGGradientDrawingOptions(rawValue: 1); public static let drawsAfterEndLocation = CGGradientDrawingOptions(rawValue: 2) }
public class CGGradient { public init?(colorsSpace: CGColorSpace?, colors: CFArray, locations: UnsafePointer<CGFloat>?) {} }
public class CGContext {
  public func drawLinearGradient(_ g: CGGradient, start: CGPoint, end: CGPoint, options: CGGradientDrawingOptions) {}
  public init?(data: UnsafeMutableRawPointer?, width: Int, height: Int, bitsPerComponent: Int, bytesPerRow: Int, space: CGColorSpace, bitmapInfo: UInt32) {}
  public var data: UnsafeMutableRawPointer? { nil }; public var width: Int { 0 }; public var height: Int { 0 }; public var bytesPerRow: Int { 0 }
  public var interpolationQuality: CGInterpolationQuality = .default; public var ctm: CGAffineTransform { .identity }
  public var boundingBoxOfClipPath: CGRect { .zero }; public var isPathEmpty: Bool { true }; public var path: CGPath? { nil }
  public func makeImage() -> CGImage? { nil }
  public func draw(_ image: CGImage, in rect: CGRect, byTiling: Bool = false) {}
  public func saveGState() {}; public func restoreGState() {}
  public func translateBy(x: CGFloat, y: CGFloat) {}; public func scaleBy(x: CGFloat, y: CGFloat) {}; public func rotate(by a: CGFloat) {}
  public func concatenate(_ t: CGAffineTransform) {}
  public func setFillColor(_ c: CGColor) {}; public func setFillColor(gray: CGFloat, alpha: CGFloat) {}
  public func setFillColor(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {}
  public func setStrokeColor(_ c: CGColor) {}; public func setStrokeColor(gray: CGFloat, alpha: CGFloat) {}
  public func setStrokeColor(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {}
  public func setMiterLimit(_ l: CGFloat) {}; public func setLineWidth(_ w: CGFloat) {}; public func setLineCap(_ c: CGLineCap) {}; public func setLineJoin(_ j: CGLineJoin) {}
  public func setLineDash(phase: CGFloat, lengths: [CGFloat]) {}
  public func setAlpha(_ a: CGFloat) {}; public func setBlendMode(_ m: CGBlendMode) {}
  public func setShouldAntialias(_ b: Bool) {}; public func setAllowsFontSmoothing(_ b: Bool) {}; public func setShouldSmoothFonts(_ b: Bool) {}; public func setAllowsAntialiasing(_ b: Bool) {}
  public func setShadow(offset: CGSize, blur: CGFloat, color: CGColor?) {}
  public func fill(_ r: CGRect) {}; public func fill(_ r: [CGRect]) {}; public func clear(_ r: CGRect) {}
  public func stroke(_ r: CGRect) {}; public func stroke(_ r: CGRect, width: CGFloat) {}
  public func fillEllipse(in r: CGRect) {}; public func strokeEllipse(in r: CGRect) {}
  public func strokeLineSegments(between points: [CGPoint]) {}
  public func beginPath() {}; public func closePath() {}
  public func move(to p: CGPoint) {}; public func addLine(to p: CGPoint) {}; public func addLines(between p: [CGPoint]) {}
  public func addCurve(to end: CGPoint, control1: CGPoint, control2: CGPoint) {}; public func addQuadCurve(to end: CGPoint, control: CGPoint) {}
  public func addRect(_ r: CGRect) {}; public func addRects(_ r: [CGRect]) {}; public func addEllipse(in r: CGRect) {}
  public func addArc(center: CGPoint, radius: CGFloat, startAngle: CGFloat, endAngle: CGFloat, clockwise: Bool) {}
  public func addPath(_ p: CGPath) {}
  public func fillPath(using rule: CGPathFillRule = .winding) {}; public func strokePath() {}
  public func clip(using rule: CGPathFillRule = .winding) {}; public func clip(to r: CGRect) {}; public func clip(to r: [CGRect]) {}
  public func clip(to r: CGRect, mask: CGImage) {}
  public func replacePathWithStrokedPath() {}; public func resetClip() {}
  public func flush() {} }
/// The Objective-C selector type (from the ObjC runtime on Apple platforms);
/// typecheck.sh rewrites #selector(name(...)) to Selector("name").
public struct Selector: Hashable { public init(_ s: String) {} }
extension NotificationCenter {
  /// The selector form (ObjC runtime) that Linux Foundation lacks.
  public func addObserver(_ observer: Any, selector: Selector, name: NSNotification.Name?, object: Any?) {} }
/// ObjC autorelease pool (Apple's Foundation overlay).
public func autoreleasepool<Result>(invoking body: () throws -> Result) rethrows -> Result { try body() }
