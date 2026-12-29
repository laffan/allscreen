// Type-checking stub of the subset of UIKit used by the app. Not runnable.
// Signatures follow Apple's Swift interface where it matters to callers;
// ObjC delegate protocols are empty (their requirements are optional).
@_exported import ImageIO
@_exported import QuartzCore
import UniformTypeIdentifiers
public typealias TimeInterval = Double

// MARK: Geometry and text attributes
public struct UIEdgeInsets: Equatable { public var top, left, bottom, right: CGFloat
  public init(top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat) { self.top = top; self.left = left; self.bottom = bottom; self.right = right }
  public init() { self.init(top: 0, left: 0, bottom: 0, right: 0) }; public static let zero = UIEdgeInsets() }
public struct NSDirectionalEdgeInsets: Equatable { public var top, leading, bottom, trailing: CGFloat
  public init(top: CGFloat, leading: CGFloat, bottom: CGFloat, trailing: CGFloat) { self.top = top; self.leading = leading; self.bottom = bottom; self.trailing = trailing }
  public init() { self.init(top: 0, leading: 0, bottom: 0, trailing: 0) }; public static let zero = NSDirectionalEdgeInsets() }
extension CGRect { public func inset(by i: UIEdgeInsets) -> CGRect { self } }
public struct UIOffset { public var horizontal, vertical: CGFloat; public init(horizontal: CGFloat, vertical: CGFloat) { self.horizontal = horizontal; self.vertical = vertical } }
public enum NSTextAlignment: Int { case left, center, right, justified, natural }
public enum NSLineBreakMode: Int { case byWordWrapping, byCharWrapping, byClipping, byTruncatingHead, byTruncatingTail, byTruncatingMiddle }
public struct NSUnderlineStyle: OptionSet { public let rawValue: Int; public init(rawValue: Int) { self.rawValue = rawValue }; public static let single = NSUnderlineStyle(rawValue: 1) }
public struct NSStringDrawingOptions: OptionSet { public let rawValue: Int; public init(rawValue: Int) { self.rawValue = rawValue }
  public static let usesLineFragmentOrigin = NSStringDrawingOptions(rawValue: 1); public static let usesFontLeading = NSStringDrawingOptions(rawValue: 2)
  public static let truncatesLastVisibleLine = NSStringDrawingOptions(rawValue: 32) }
public class NSStringDrawingContext: NSObject {}
open class NSParagraphStyle: NSObject { open class var `default`: NSParagraphStyle { NSParagraphStyle() }
  public var lineSpacing: CGFloat { 0 }; public var alignment: NSTextAlignment { .natural }; public var lineBreakMode: NSLineBreakMode { .byWordWrapping }
  }
open class NSMutableParagraphStyle: NSParagraphStyle {
  public var lineSpacingValue: CGFloat = 0; public override var lineSpacing: CGFloat { get { 0 } set {} }
  public override var alignment: NSTextAlignment { get { .natural } set {} }; public override var lineBreakMode: NSLineBreakMode { get { .byWordWrapping } set {} }
  public var lineHeightMultiple: CGFloat = 0; public var minimumLineHeight: CGFloat = 0; public var maximumLineHeight: CGFloat = 0
  public var paragraphSpacing: CGFloat = 0; public var paragraphSpacingBefore: CGFloat = 0; public var firstLineHeadIndent: CGFloat = 0
  public var headIndent: CGFloat = 0; public var tailIndent: CGFloat = 0; public var hyphenationFactor: Float = 0 }
open class NSTextAttachment: NSObject {
  public init(image: UIImage) { super.init() }
  open var bounds: CGRect = .zero
}
extension NSAttributedString { public convenience init(attachment: NSTextAttachment) { self.init(string: "\u{FFFC}") } }
extension NSAttributedString.Key {
  public static let font = NSAttributedString.Key("NSFont"); public static let foregroundColor = NSAttributedString.Key("NSColor")
  public static let backgroundColor = NSAttributedString.Key("NSBackgroundColor"); public static let paragraphStyle = NSAttributedString.Key("NSParagraphStyle")
  public static let kern = NSAttributedString.Key("NSKern"); public static let tracking = NSAttributedString.Key("NSTracking")
  public static let strokeColor = NSAttributedString.Key("NSStrokeColor"); public static let strokeWidth = NSAttributedString.Key("NSStrokeWidth")
  public static let underlineStyle = NSAttributedString.Key("NSUnderline"); public static let baselineOffset = NSAttributedString.Key("NSBaselineOffset")
  public static let ligature = NSAttributedString.Key("NSLigature") }
extension NSAttributedString {
  public func size() -> CGSize { .zero }; public func draw(at p: CGPoint) {}; public func draw(in r: CGRect) {}
  public func draw(with r: CGRect, options: NSStringDrawingOptions = [], context: NSStringDrawingContext?) {}
  public func boundingRect(with size: CGSize, options: NSStringDrawingOptions = [], context: NSStringDrawingContext?) -> CGRect { .zero } }
extension NSString {
  public func size(withAttributes a: [NSAttributedString.Key: Any]? = nil) -> CGSize { .zero }
  public func draw(at p: CGPoint, withAttributes a: [NSAttributedString.Key: Any]? = nil) {}
  public func draw(in r: CGRect, withAttributes a: [NSAttributedString.Key: Any]? = nil) {}
  public func boundingRect(with size: CGSize, options: NSStringDrawingOptions = [], attributes: [NSAttributedString.Key: Any]? = nil, context: NSStringDrawingContext?) -> CGRect { .zero } }
extension AttributeContainer { public var font: UIFont? { get { nil } set {} }; public var foregroundColor: UIColor? { get { nil } set {} }
  public init(_ d: [NSAttributedString.Key: Any]) { self.init() } }
extension AttributedString { public var font: UIFont? { get { nil } set {} }; public var foregroundColor: UIColor? { get { nil } set {} } }
public class NSTextContainer: NSObject { public var lineFragmentPadding: CGFloat = 5; public var size: CGSize = .zero; public var widthTracksTextView = true
  public var heightTracksTextView = false; public var maximumNumberOfLines = 0; public var lineBreakMode: NSLineBreakMode = .byWordWrapping }
public class NSTextStorage: NSMutableAttributedString {}
public class NSLayoutManager: NSObject { public func usedRect(for c: NSTextContainer) -> CGRect { .zero }; public func ensureLayout(for c: NSTextContainer) {} }

// MARK: Color, font, image
open class UIColor: NSObject {
  public init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {}; public init(white: CGFloat, alpha: CGFloat) {}
  public init(hue: CGFloat, saturation: CGFloat, brightness: CGFloat, alpha: CGFloat) {}; public init(cgColor: CGColor) {}
  public init(displayP3Red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {}
  public init(dynamicProvider: @escaping (UITraitCollection) -> UIColor) {}; public convenience init(patternImage: UIImage) { self.init(white: 0, alpha: 1) }
  public var cgColor: CGColor { CGColor(gray: 0, alpha: 1) }; open func setFill() {}; open func setStroke() {}; open func set() {}
  public func withAlphaComponent(_ a: CGFloat) -> UIColor { self }; public func resolvedColor(with t: UITraitCollection) -> UIColor { self }
  @discardableResult public func getRed(_ r: UnsafeMutablePointer<CGFloat>?, green: UnsafeMutablePointer<CGFloat>?, blue: UnsafeMutablePointer<CGFloat>?, alpha: UnsafeMutablePointer<CGFloat>?) -> Bool { true }
  @discardableResult public func getHue(_ h: UnsafeMutablePointer<CGFloat>?, saturation: UnsafeMutablePointer<CGFloat>?, brightness: UnsafeMutablePointer<CGFloat>?, alpha: UnsafeMutablePointer<CGFloat>?) -> Bool { true }
  @discardableResult public func getWhite(_ w: UnsafeMutablePointer<CGFloat>?, alpha: UnsafeMutablePointer<CGFloat>?) -> Bool { true }
  public class var black: UIColor { UIColor(white: 0, alpha: 1) }; public class var white: UIColor { UIColor(white: 1, alpha: 1) }
  public class var clear: UIColor { UIColor(white: 0, alpha: 0) }; public class var gray: UIColor { UIColor(white: 0.5, alpha: 1) }
  public class var darkGray: UIColor { UIColor(white: 0.3, alpha: 1) }; public class var lightGray: UIColor { UIColor(white: 0.7, alpha: 1) }
  public class var red: UIColor { .black }; public class var green: UIColor { .black }; public class var blue: UIColor { .black }; public class var orange: UIColor { .black }
  public class var yellow: UIColor { .black }; public class var cyan: UIColor { .black }; public class var magenta: UIColor { .black }; public class var brown: UIColor { .black }
  public class var label: UIColor { .black }; public class var secondaryLabel: UIColor { .black }; public class var tertiaryLabel: UIColor { .black }; public class var quaternaryLabel: UIColor { .black }
  public class var placeholderText: UIColor { .black }; public class var link: UIColor { .black }; public class var tintColor: UIColor { .black }
  public class var systemBackground: UIColor { .black }; public class var secondarySystemBackground: UIColor { .black }; public class var tertiarySystemBackground: UIColor { .black }
  public class var systemGroupedBackground: UIColor { .black }; public class var secondarySystemGroupedBackground: UIColor { .black }
  public class var separator: UIColor { .black }; public class var opaqueSeparator: UIColor { .black }
  public class var systemFill: UIColor { .black }; public class var secondarySystemFill: UIColor { .black }; public class var tertiarySystemFill: UIColor { .black }; public class var quaternarySystemFill: UIColor { .black }
  public class var systemGray: UIColor { .black }; public class var systemGray2: UIColor { .black }; public class var systemGray3: UIColor { .black }
  public class var systemGray4: UIColor { .black }; public class var systemGray5: UIColor { .black }; public class var systemGray6: UIColor { .black }
  public class var systemRed: UIColor { .black }; public class var systemOrange: UIColor { .black }; public class var systemYellow: UIColor { .black }
  public class var systemGreen: UIColor { .black }; public class var systemMint: UIColor { .black }; public class var systemTeal: UIColor { .black }
  public class var systemCyan: UIColor { .black }; public class var systemBlue: UIColor { .black }; public class var systemIndigo: UIColor { .black }
  public class var systemPurple: UIColor { .black }; public class var systemPink: UIColor { .black }; public class var systemBrown: UIColor { .black } }
open class UIFontDescriptor: NSObject { public struct SymbolicTraits: OptionSet { public let rawValue: UInt32; public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let traitBold = SymbolicTraits(rawValue: 2); public static let traitItalic = SymbolicTraits(rawValue: 1) }
  public struct AttributeName: Hashable { public let rawValue: String; public init(rawValue: String) { self.rawValue = rawValue }
    public static let family = AttributeName(rawValue: "NSFontFamilyAttribute"); public static let name = AttributeName(rawValue: "NSFontNameAttribute")
    public static let traits = AttributeName(rawValue: "NSCTFontTraitsAttribute") }
  public struct TraitKey: Hashable { public let rawValue: String; public init(rawValue: String) { self.rawValue = rawValue }
    public static let weight = TraitKey(rawValue: "NSCTFontWeightTrait"); public static let width = TraitKey(rawValue: "NSCTFontProportionTrait") }
  public func object(forKey k: AttributeName) -> Any? { nil }
  public enum SystemDesign { case `default`, rounded, serif, monospaced }
  public init(fontAttributes: [AttributeName: Any]) {}; public var symbolicTraits: SymbolicTraits { [] }; public var postscriptName: String { "" }
  public func withSymbolicTraits(_ t: SymbolicTraits) -> UIFontDescriptor? { self }; public func withDesign(_ d: SystemDesign) -> UIFontDescriptor? { self }
  public func withFamily(_ f: String) -> UIFontDescriptor { self } }
open class UIFont: NSObject {
  public struct Weight: Hashable { public let rawValue: CGFloat; public init(rawValue: CGFloat) { self.rawValue = rawValue }
    public static let ultraLight = Weight(rawValue: -0.8); public static let thin = Weight(rawValue: -0.6); public static let light = Weight(rawValue: -0.4)
    public static let regular = Weight(rawValue: 0); public static let medium = Weight(rawValue: 0.23); public static let semibold = Weight(rawValue: 0.3)
    public static let bold = Weight(rawValue: 0.4); public static let heavy = Weight(rawValue: 0.56); public static let black = Weight(rawValue: 0.62) }
  public struct TextStyle: Hashable { public let rawValue: String; public init(rawValue: String) { self.rawValue = rawValue }
    public static let largeTitle = TextStyle(rawValue: "lt"); public static let title1 = TextStyle(rawValue: "t1"); public static let title2 = TextStyle(rawValue: "t2")
    public static let title3 = TextStyle(rawValue: "t3"); public static let headline = TextStyle(rawValue: "h"); public static let subheadline = TextStyle(rawValue: "sh")
    public static let body = TextStyle(rawValue: "b"); public static let callout = TextStyle(rawValue: "c"); public static let footnote = TextStyle(rawValue: "f")
    public static let caption1 = TextStyle(rawValue: "c1"); public static let caption2 = TextStyle(rawValue: "c2") }
  public init?(name: String, size: CGFloat) {}; public init(descriptor: UIFontDescriptor, size: CGFloat) {}
  public class func systemFont(ofSize s: CGFloat) -> UIFont { UIFont(descriptor: UIFontDescriptor(fontAttributes: [:]), size: s) }
  public class func systemFont(ofSize s: CGFloat, weight: Weight) -> UIFont { systemFont(ofSize: s) }
  public class func boldSystemFont(ofSize s: CGFloat) -> UIFont { systemFont(ofSize: s) }; public class func italicSystemFont(ofSize s: CGFloat) -> UIFont { systemFont(ofSize: s) }
  public class func monospacedDigitSystemFont(ofSize s: CGFloat, weight: Weight) -> UIFont { systemFont(ofSize: s) }
  public class func monospacedSystemFont(ofSize s: CGFloat, weight: Weight) -> UIFont { systemFont(ofSize: s) }
  public class func preferredFont(forTextStyle s: TextStyle) -> UIFont { systemFont(ofSize: 17) }
  public class var familyNames: [String] { [] }; public class func fontNames(forFamilyName f: String) -> [String] { [] }
  public class var systemFontSize: CGFloat { 17 }; public class var labelFontSize: CGFloat { 17 }
  public var fontName: String { "" }; public var familyName: String { "" }; public var pointSize: CGFloat { 0 }; public var lineHeight: CGFloat { 0 }
  public var ascender: CGFloat { 0 }; public var descender: CGFloat { 0 }; public var capHeight: CGFloat { 0 }; public var xHeight: CGFloat { 0 }; public var leading: CGFloat { 0 }
  public var fontDescriptor: UIFontDescriptor { UIFontDescriptor(fontAttributes: [:]) }; public func withSize(_ s: CGFloat) -> UIFont { self } }
public enum UIImageRenderingMode: Int { case automatic, alwaysOriginal, alwaysTemplate }
open class UIImage: NSObject {
  public enum Orientation: Int { case up, down, left, right, upMirrored, downMirrored, leftMirrored, rightMirrored }
  public typealias RenderingMode = UIImageRenderingMode
  public enum SymbolScale: Int { case `default`, unspecified, small, medium, large }
  public enum SymbolWeight: Int { case unspecified, ultraLight, thin, light, regular, medium, semibold, bold, heavy, black }
  open class Configuration: NSObject { public func applying(_ c: Configuration?) -> Self { self } }
  public class SymbolConfiguration: Configuration {
    public convenience init(scale: SymbolScale) { self.init() }; public convenience init(pointSize: CGFloat) { self.init() }
    public convenience init(pointSize: CGFloat, weight: SymbolWeight) { self.init() }; public convenience init(pointSize: CGFloat, weight: SymbolWeight, scale: SymbolScale) { self.init() }
    public convenience init(weight: SymbolWeight) { self.init() }; public convenience init(font: UIFont) { self.init() }; public convenience init(font: UIFont, scale: SymbolScale) { self.init() }
    public convenience init(textStyle: UIFont.TextStyle) { self.init() }; public convenience init(textStyle: UIFont.TextStyle, scale: SymbolScale) { self.init() }
    public convenience init(hierarchicalColor: UIColor) { self.init() }; public convenience init(paletteColors: [UIColor]) { self.init() }
    public class func preferringMulticolor() -> SymbolConfiguration { SymbolConfiguration() }; public class var unspecified: SymbolConfiguration { SymbolConfiguration() } }
  public init?(systemName: String) {}; public init?(systemName: String, withConfiguration c: Configuration?) {}
  public init?(named: String) {}; public init?(named: String, in bundle: Bundle?, with c: Configuration?) {}
  public init?(data: Data) {}; public init?(data: Data, scale: CGFloat) {}; public init?(contentsOfFile: String) {}
  public init(cgImage: CGImage) {}; public init(cgImage: CGImage, scale: CGFloat, orientation: Orientation) {}
  public override init() {}
  public var size: CGSize { .zero }; public var scale: CGFloat { 1 }; public var cgImage: CGImage? { nil }; public var imageOrientation: Orientation { .up }
  public var renderingMode: RenderingMode { .automatic }; public var configuration: Configuration? { nil }; public var symbolConfiguration: SymbolConfiguration? { nil }
  public func withConfiguration(_ c: Configuration) -> UIImage { self }; public func applyingSymbolConfiguration(_ c: SymbolConfiguration) -> UIImage? { self }
  public func withTintColor(_ c: UIColor) -> UIImage { self }; public func withTintColor(_ c: UIColor, renderingMode: RenderingMode) -> UIImage { self }
  public func withRenderingMode(_ m: RenderingMode) -> UIImage { self }; public func withAlignmentRectInsets(_ i: UIEdgeInsets) -> UIImage { self }
  public func withBaselineOffset(fromBottom o: CGFloat) -> UIImage { self }; public func imageFlippedForRightToLeftLayoutDirection() -> UIImage { self }
  public func resizableImage(withCapInsets i: UIEdgeInsets) -> UIImage { self }
  public enum ResizingMode: Int { case tile, stretch }; public func resizableImage(withCapInsets i: UIEdgeInsets, resizingMode: ResizingMode) -> UIImage { self }
  public func preparingForDisplay() -> UIImage? { self }
  public func pngData() -> Data? { nil }; public func jpegData(compressionQuality q: CGFloat) -> Data? { nil }
  public func draw(at p: CGPoint) {}; public func draw(in r: CGRect) {}; public func draw(in r: CGRect, blendMode: CGBlendMode, alpha: CGFloat) {}
  public func draw(at p: CGPoint, blendMode: CGBlendMode, alpha: CGFloat) {}
  public func preparingThumbnail(of size: CGSize) -> UIImage? { self }; public func byPreparingForDisplay() async -> UIImage? { self } }
public class UIGraphicsImageRendererFormat: NSObject {
  public enum Range: Int { case unspecified, automatic, extended, standard }
  public class func `default`() -> UIGraphicsImageRendererFormat { UIGraphicsImageRendererFormat() }
  public class func preferred() -> UIGraphicsImageRendererFormat { UIGraphicsImageRendererFormat() }
  public var scale: CGFloat = 1; public var opaque = false; public var preferredRange: Range = .automatic }
public class UIGraphicsImageRendererContext: NSObject { public var cgContext: CGContext { CGContext(data: nil, width: 0, height: 0, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: 0)! }
  public var format: UIGraphicsImageRendererFormat { UIGraphicsImageRendererFormat() }; public var currentImage: UIImage { UIImage() }
  public func fill(_ r: CGRect) {}; public func fill(_ r: CGRect, blendMode: CGBlendMode) {}; public func stroke(_ r: CGRect) {}; public func clip(to r: CGRect) {} }
public class UIGraphicsImageRenderer: NSObject {
  public init(size: CGSize) {}; public init(size: CGSize, format: UIGraphicsImageRendererFormat) {}; public init(bounds: CGRect, format: UIGraphicsImageRendererFormat) {}
  public var format: UIGraphicsImageRendererFormat { UIGraphicsImageRendererFormat() }
  public func image(actions: (UIGraphicsImageRendererContext) -> Void) -> UIImage { UIImage() }
  public func pngData(actions: (UIGraphicsImageRendererContext) -> Void) -> Data { Data() }
  public func jpegData(withCompressionQuality q: CGFloat, actions: (UIGraphicsImageRendererContext) -> Void) -> Data { Data() } }
public func UIGraphicsGetCurrentContext() -> CGContext? { nil }
public func UIGraphicsPushContext(_ c: CGContext) {}
public func UIGraphicsPopContext() {}
public func UIRectFill(_ r: CGRect) {}; public func UIRectFrame(_ r: CGRect) {}
public struct UIRectCorner: OptionSet { public let rawValue: UInt; public init(rawValue: UInt) { self.rawValue = rawValue }
  public static let topLeft = UIRectCorner(rawValue: 1); public static let topRight = UIRectCorner(rawValue: 2); public static let bottomLeft = UIRectCorner(rawValue: 4)
  public static let bottomRight = UIRectCorner(rawValue: 8); public static let allCorners = UIRectCorner(rawValue: 15) }
open class UIBezierPath: NSObject {
  public override init() {}; public convenience init(rect: CGRect) { self.init() }; public convenience init(ovalIn rect: CGRect) { self.init() }
  public convenience init(roundedRect rect: CGRect, cornerRadius: CGFloat) { self.init() }
  public convenience init(roundedRect rect: CGRect, byRoundingCorners: UIRectCorner, cornerRadii: CGSize) { self.init() }
  public convenience init(arcCenter: CGPoint, radius: CGFloat, startAngle: CGFloat, endAngle: CGFloat, clockwise: Bool) { self.init() }
  public convenience init(cgPath: CGPath) { self.init() }
  public var cgPath: CGPath = CGPath(); public var lineWidth: CGFloat = 1; public var lineCapStyle: CGLineCap = .butt; public var lineJoinStyle: CGLineJoin = .miter
  public var miterLimit: CGFloat = 10; public var usesEvenOddFillRule = false; public var bounds: CGRect { .zero }; public var isEmpty: Bool { true }; public var currentPoint: CGPoint { .zero }
  public func move(to p: CGPoint) {}; public func addLine(to p: CGPoint) {}; public func addQuadCurve(to p: CGPoint, controlPoint: CGPoint) {}
  public func addCurve(to p: CGPoint, controlPoint1: CGPoint, controlPoint2: CGPoint) {}
  public func addArc(withCenter c: CGPoint, radius: CGFloat, startAngle: CGFloat, endAngle: CGFloat, clockwise: Bool) {}
  public func close() {}; public func removeAllPoints() {}; public func append(_ p: UIBezierPath) {}; public func apply(_ t: CGAffineTransform) {}
  public func reversing() -> UIBezierPath { self }; public func contains(_ p: CGPoint) -> Bool { false }
  public func fill() {}; public func stroke() {}; public func fill(with b: CGBlendMode, alpha: CGFloat) {}; public func stroke(with b: CGBlendMode, alpha: CGFloat) {}
  public func addClip() {}; public func setLineDash(_ p: UnsafePointer<CGFloat>?, count: Int, phase: CGFloat) {} }

// MARK: Traits, screen, application
public enum UIUserInterfaceStyle: Int { case unspecified, light, dark }
public enum UIUserInterfaceSizeClass: Int { case unspecified, compact, regular }
public enum UIUserInterfaceIdiom: Int { case unspecified, phone, pad, tv, carPlay, mac, vision }
public class UITraitCollection: NSObject { public convenience init(userInterfaceStyle: UIUserInterfaceStyle) { self.init() }
  public var userInterfaceStyle: UIUserInterfaceStyle { .dark }; public var horizontalSizeClass: UIUserInterfaceSizeClass { .regular }
  public var verticalSizeClass: UIUserInterfaceSizeClass { .regular }; public var displayScale: CGFloat { 2 }; public var userInterfaceIdiom: UIUserInterfaceIdiom { .pad }
  public class var current: UITraitCollection { UITraitCollection() } }
public class UIScreen: NSObject { public class var main: UIScreen { UIScreen() }; public var bounds: CGRect { .zero }; public var nativeBounds: CGRect { .zero }
  public var scale: CGFloat { 2 }; public var nativeScale: CGFloat { 2 }; public var maximumFramesPerSecond: Int { 120 }; public var traitCollection: UITraitCollection { UITraitCollection() } }
public class UIDevice: NSObject { public class var current: UIDevice { UIDevice() }; public var userInterfaceIdiom: UIUserInterfaceIdiom { .pad }; public var model: String { "" } }
public class UIScene: UIResponder { public var activationState: ActivationState { .foregroundActive }; public enum ActivationState: Int { case unattached, foregroundActive, foregroundInactive, background } }
public class UIWindowScene: UIScene { public var screen: UIScreen { UIScreen() }; public var windows: [UIWindow] { [] }; public var keyWindow: UIWindow? { nil }
  public var traitCollection: UITraitCollection { UITraitCollection() } }
public struct UIBackgroundTaskIdentifier: Hashable { public let rawValue: Int; public init(rawValue: Int) { self.rawValue = rawValue }; public static let invalid = UIBackgroundTaskIdentifier(rawValue: 0) }
public class UIApplication: UIResponder {
  public enum State: Int { case active, inactive, background }
  public struct OpenExternalURLOptionsKey: Hashable { public let rawValue: String; public init(rawValue: String) { self.rawValue = rawValue } }
  public class var shared: UIApplication { UIApplication() }
  public var applicationState: State { .active }; public var isIdleTimerDisabled = false; public var connectedScenes: Set<UIScene> { [] }
  public func open(_ url: URL, options: [OpenExternalURLOptionsKey: Any] = [:], completionHandler: ((Bool) -> Void)? = nil) {}
  public func beginBackgroundTask(withName n: String?, expirationHandler: (() -> Void)? = nil) -> UIBackgroundTaskIdentifier { .invalid }
  public func beginBackgroundTask(expirationHandler: (() -> Void)? = nil) -> UIBackgroundTaskIdentifier { .invalid }
  public func endBackgroundTask(_ id: UIBackgroundTaskIdentifier) {}
  @discardableResult public func sendAction(_ a: Selector, to target: Any?, from sender: Any?, for event: UIEvent?) -> Bool { false }
  public class var openSettingsURLString: String { "" }
  public static let didEnterBackgroundNotification = Notification.Name("UIApplicationDidEnterBackgroundNotification")
  public static let willEnterForegroundNotification = Notification.Name("UIApplicationWillEnterForegroundNotification")
  public static let willResignActiveNotification = Notification.Name("UIApplicationWillResignActiveNotification")
  public static let didBecomeActiveNotification = Notification.Name("UIApplicationDidBecomeActiveNotification")
  public static let willTerminateNotification = Notification.Name("UIApplicationWillTerminateNotification")
  public static let didReceiveMemoryWarningNotification = Notification.Name("UIApplicationDidReceiveMemoryWarningNotification") }

// MARK: Touches, events, keys
public enum UITouchType: Int { case direct, indirect, pencil, indirectPointer }
public enum UITouchPhase: Int { case began, moved, stationary, ended, cancelled, regionEntered, regionMoved, regionExited }
public class UITouch: NSObject {
  public typealias TouchType = UITouchType; public typealias Phase = UITouchPhase
  public struct Properties: OptionSet { public let rawValue: Int; public init(rawValue: Int) { self.rawValue = rawValue }
    public static let force = Properties(rawValue: 1); public static let azimuth = Properties(rawValue: 2); public static let altitude = Properties(rawValue: 4)
    public static let location = Properties(rawValue: 8); public static let roll = Properties(rawValue: 16) }
  public var type: UITouchType { .direct }; public var phase: UITouchPhase { .began }; public var tapCount: Int { 1 }; public var timestamp: TimeInterval { 0 }
  public var force: CGFloat { 0 }; public var maximumPossibleForce: CGFloat { 0 }; public var altitudeAngle: CGFloat { 0 }; public var rollAngle: CGFloat { 0 }
  public var majorRadius: CGFloat { 0 }; public var majorRadiusTolerance: CGFloat { 0 }; public var view: UIView? { nil }; public var window: UIWindow? { nil }
  public var estimatedProperties: Properties { [] }; public var estimatedPropertiesExpectingUpdates: Properties { [] }; public var estimationUpdateIndex: NSNumber? { nil }
  public var gestureRecognizers: [UIGestureRecognizer]? { nil }
  public func location(in v: UIView?) -> CGPoint { .zero }; public func previousLocation(in v: UIView?) -> CGPoint { .zero }
  public func preciseLocation(in v: UIView?) -> CGPoint { .zero }; public func precisePreviousLocation(in v: UIView?) -> CGPoint { .zero }
  public func azimuthAngle(in v: UIView?) -> CGFloat { 0 }; public func azimuthUnitVector(in v: UIView?) -> CGVector { CGVector(dx: 1, dy: 0) } }
public struct UIKeyModifierFlags: OptionSet { public let rawValue: Int; public init(rawValue: Int) { self.rawValue = rawValue }
  public static let alphaShift = UIKeyModifierFlags(rawValue: 1 << 16); public static let shift = UIKeyModifierFlags(rawValue: 1 << 17)
  public static let control = UIKeyModifierFlags(rawValue: 1 << 18); public static let alternate = UIKeyModifierFlags(rawValue: 1 << 19)
  public static let command = UIKeyModifierFlags(rawValue: 1 << 20); public static let numericPad = UIKeyModifierFlags(rawValue: 1 << 21) }
public class UIPressesEvent: UIEvent {}
public enum UIKeyboardHIDUsage: Int { case keyboardLeftShift = 225, keyboardRightShift = 229, keyboardA = 4 }
public class UIKey: NSObject { public var keyCode: UIKeyboardHIDUsage { .keyboardA }; public var modifierFlags: UIKeyModifierFlags { [] } }
public class UIPress: NSObject { public var key: UIKey? { nil } }
public class UIEvent: NSObject {
  public enum EventType: Int { case touches, motion, remoteControl, presses, scroll, hover, transform }
  public struct ButtonMask: OptionSet { public let rawValue: Int; public init(rawValue: Int) { self.rawValue = rawValue }
    public static let primary = ButtonMask(rawValue: 1); public static let secondary = ButtonMask(rawValue: 2) }
  public var type: EventType { .touches }; public var timestamp: TimeInterval { 0 }; public var allTouches: Set<UITouch>? { nil }
  public var buttonMask: ButtonMask { [] }; public var modifierFlags: UIKeyModifierFlags { [] }
  public func touches(for v: UIView) -> Set<UITouch>? { nil }; public func touches(for g: UIGestureRecognizer) -> Set<UITouch>? { nil }
  public func coalescedTouches(for t: UITouch) -> [UITouch]? { nil }; public func predictedTouches(for t: UITouch) -> [UITouch]? { nil } }
open class UIMenuElement: NSObject {
  public enum State: Int { case off, on, mixed }
  public struct Attributes: OptionSet { public let rawValue: UInt; public init(rawValue: UInt) { self.rawValue = rawValue }
    public static let disabled = Attributes(rawValue: 1); public static let destructive = Attributes(rawValue: 2); public static let hidden = Attributes(rawValue: 4)
    public static let keepsMenuPresented = Attributes(rawValue: 8) }
  public var title: String { "" }; public var subtitle: String?; public var image: UIImage? { nil } }
open class UICommand: UIMenuElement { public var attributes: Attributes = []; public var state: State = .off; public var discoverabilityTitle: String?; public var action: Selector { Selector("") } }
public class UIKeyCommand: UICommand {
  public convenience init(input: String, modifierFlags: UIKeyModifierFlags, action: Selector) { self.init() }
  public convenience init(title: String = "", image: UIImage? = nil, action: Selector, input: String, modifierFlags: UIKeyModifierFlags = [], propertyList: Any? = nil,
                          alternates: [UICommandAlternate] = [], discoverabilityTitle: String? = nil, attributes: Attributes = [], state: State = .off) { self.init() }
  public var input: String? { nil }; public var modifierFlags: UIKeyModifierFlags { [] }; public var wantsPriorityOverSystemBehavior = false
  public var allowsAutomaticLocalization = true; public var allowsAutomaticMirroring = true
  public class var inputEscape: String { "\u{1b}" }; public class var inputUpArrow: String { "" }; public class var inputDownArrow: String { "" }
  public class var inputLeftArrow: String { "" }; public class var inputRightArrow: String { "" }; public class var inputDelete: String { "" }
  public class var inputPageUp: String { "" }; public class var inputPageDown: String { "" }; public class var inputHome: String { "" }; public class var inputEnd: String { "" } }
public class UICommandAlternate: NSObject {}
public typealias UIActionHandler = (UIAction) -> Void
public class UIAction: UIMenuElement {
  public struct Identifier: Hashable { public let rawValue: String; public init(rawValue: String) { self.rawValue = rawValue }; public init(_ s: String) { rawValue = s } }
  public convenience init(title: String = "", subtitle: String? = nil, image: UIImage? = nil, selectedImage: UIImage? = nil, identifier: Identifier? = nil,
                          discoverabilityTitle: String? = nil, attributes: Attributes = [], state: State = .off, handler: @escaping UIActionHandler) { self.init() }
  public override var title: String { get { "" } set {} }; public override var image: UIImage? { get { nil } set {} }
  public var attributes: Attributes = []; public var state: State = .off; public var identifier: Identifier { Identifier("") }
  public var discoverabilityTitle: String?; public var sender: Any? { nil } }
public class UIMenu: UIMenuElement {
  public struct Options: OptionSet { public let rawValue: UInt; public init(rawValue: UInt) { self.rawValue = rawValue }
    public static let displayInline = Options(rawValue: 1); public static let destructive = Options(rawValue: 2); public static let singleSelection = Options(rawValue: 32)
    public static let displayAsPalette = Options(rawValue: 128) }
  public struct Identifier: Hashable { public let rawValue: String; public init(rawValue: String) { self.rawValue = rawValue }; public init(_ s: String) { rawValue = s } }
  public enum ElementSize: Int { case small, medium, large, automatic }
  public convenience init(title: String = "", subtitle: String? = nil, image: UIImage? = nil, identifier: Identifier? = nil, options: Options = [],
                          preferredElementSize: ElementSize = .automatic, children: [UIMenuElement] = []) { self.init() }
  public var children: [UIMenuElement] { [] }; public var options: Options { [] }; public var selectedElements: [UIMenuElement] { [] }
  public func replacingChildren(_ c: [UIMenuElement]) -> UIMenu { self } }
public class UIDeferredMenuElement: UIMenuElement {
  public convenience init(_ provider: @escaping (@escaping ([UIMenuElement]) -> Void) -> Void) { self.init() }
  public class func uncached(_ provider: @escaping (@escaping ([UIMenuElement]) -> Void) -> Void) -> UIDeferredMenuElement { UIDeferredMenuElement() } }
public enum UIEditingInteractionConfiguration: Int { case none, `default` }

// MARK: Responder and view
open class UIResponder: NSObject {
  public override init() {}
  open func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {}
  open func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {}
  open func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {}
  open func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {}
  open func touchesEstimatedPropertiesUpdated(_ touches: Set<UITouch>) {}
  open func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {}
  open func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent?) {}
  open func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {}
  open func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {}
  open var next: UIResponder? { nil }; open var canBecomeFirstResponder: Bool { false }; open var canResignFirstResponder: Bool { true }
  open var isFirstResponder: Bool { false }
  @discardableResult open func becomeFirstResponder() -> Bool { false }; @discardableResult open func resignFirstResponder() -> Bool { true }
  open var keyCommands: [UIKeyCommand]? { nil }; open var undoManager: UndoManagerStub? { nil }
  open var editingInteractionConfiguration: UIEditingInteractionConfiguration { .default }
  open func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool { false }
  open func target(forAction action: Selector, withSender sender: Any?) -> Any? { nil }
  open func paste(_ sender: Any?) {}; open func copy(_ sender: Any?) {}; open func cut(_ sender: Any?) {}; open func delete(_ sender: Any?) {}
  open func selectAll(_ sender: Any?) {}; open var inputAccessoryView: UIView? { nil }
  public static let keyboardWillShowNotification = Notification.Name("UIKeyboardWillShowNotification")
  public static let keyboardWillHideNotification = Notification.Name("UIKeyboardWillHideNotification")
  public static let keyboardWillChangeFrameNotification = Notification.Name("UIKeyboardWillChangeFrameNotification")
  public static let keyboardFrameEndUserInfoKey = "UIKeyboardFrameEndUserInfoKey"; public static let keyboardAnimationDurationUserInfoKey = "UIKeyboardAnimationDurationUserInfoKey" }
public class UndoManagerStub: NSObject { public func undo() {}; public func redo() {}; public var canUndo: Bool { false }; public var canRedo: Bool { false } }
public struct UIAccessibilityTraits: OptionSet { public let rawValue: UInt64; public init(rawValue: UInt64) { self.rawValue = rawValue }
  public static let none = UIAccessibilityTraits([]); public static let button = UIAccessibilityTraits(rawValue: 1); public static let link = UIAccessibilityTraits(rawValue: 2)
  public static let image = UIAccessibilityTraits(rawValue: 4); public static let selected = UIAccessibilityTraits(rawValue: 8); public static let staticText = UIAccessibilityTraits(rawValue: 64)
  public static let notEnabled = UIAccessibilityTraits(rawValue: 256); public static let updatesFrequently = UIAccessibilityTraits(rawValue: 512)
  public static let adjustable = UIAccessibilityTraits(rawValue: 4096); public static let allowsDirectInteraction = UIAccessibilityTraits(rawValue: 8192)
  public static let header = UIAccessibilityTraits(rawValue: 65536); public static let toggleButton = UIAccessibilityTraits(rawValue: 1 << 53) }
public class UIAccessibilityCustomAction: NSObject {
  public convenience init(name: String, actionHandler: @escaping (UIAccessibilityCustomAction) -> Bool) { self.init() }
  public convenience init(name: String, image: UIImage?, actionHandler: @escaping (UIAccessibilityCustomAction) -> Bool) { self.init() }
  public convenience init(name: String, target: Any?, selector: Selector) { self.init() }; public var name: String { "" } }
public enum UIAccessibility {
  public struct Notification: Hashable { public let rawValue: UInt32; public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let announcement = Notification(rawValue: 1008); public static let layoutChanged = Notification(rawValue: 1001); public static let screenChanged = Notification(rawValue: 1000) }
  public static func post(notification: Notification, argument: Any?) {}
  public static var isReduceMotionEnabled: Bool { false }; public static var isVoiceOverRunning: Bool { false } }
public protocol UIInteraction: AnyObject { var view: UIView? { get }; func willMove(to view: UIView?); func didMove(to view: UIView?) }
public struct NSLayoutConstraintAxisNS { }
public class UILayoutGuide: NSObject {
  public var topAnchor = NSLayoutYAxisAnchor(); public var bottomAnchor = NSLayoutYAxisAnchor(); public var centerYAnchor = NSLayoutYAxisAnchor()
  public var leadingAnchor = NSLayoutXAxisAnchor(); public var trailingAnchor = NSLayoutXAxisAnchor(); public var centerXAnchor = NSLayoutXAxisAnchor()
  public var leftAnchor = NSLayoutXAxisAnchor(); public var rightAnchor = NSLayoutXAxisAnchor()
  public var widthAnchor = NSLayoutDimension(); public var heightAnchor = NSLayoutDimension()
  public var layoutFrame: CGRect { .zero }; public weak var owningView: UIView?; public var identifier = "" }
public class UIKeyboardLayoutGuide: UILayoutGuide { public var followsUndockedKeyboard = false }
open class UIView: UIResponder {
  public enum ContentMode: Int { case scaleToFill, scaleAspectFit, scaleAspectFill, redraw, center, top, bottom, left, right, topLeft, topRight, bottomLeft, bottomRight }
  public struct AnimationOptions: OptionSet { public let rawValue: UInt; public init(rawValue: UInt) { self.rawValue = rawValue }
    public static let layoutSubviews = AnimationOptions(rawValue: 1); public static let allowUserInteraction = AnimationOptions(rawValue: 2)
    public static let beginFromCurrentState = AnimationOptions(rawValue: 4); public static let `repeat` = AnimationOptions(rawValue: 8); public static let autoreverse = AnimationOptions(rawValue: 16)
    public static let curveEaseInOut = AnimationOptions(rawValue: 0); public static let curveEaseIn = AnimationOptions(rawValue: 1 << 16)
    public static let curveEaseOut = AnimationOptions(rawValue: 2 << 16); public static let curveLinear = AnimationOptions(rawValue: 3 << 16)
    public static let transitionCrossDissolve = AnimationOptions(rawValue: 5 << 20); public static let transitionFlipFromLeft = AnimationOptions(rawValue: 1 << 20) }
  public struct AutoresizingMask: OptionSet { public let rawValue: UInt; public init(rawValue: UInt) { self.rawValue = rawValue }
    public static let flexibleLeftMargin = AutoresizingMask(rawValue: 1); public static let flexibleWidth = AutoresizingMask(rawValue: 2)
    public static let flexibleRightMargin = AutoresizingMask(rawValue: 4); public static let flexibleTopMargin = AutoresizingMask(rawValue: 8)
    public static let flexibleHeight = AutoresizingMask(rawValue: 16); public static let flexibleBottomMargin = AutoresizingMask(rawValue: 32) }
  public enum TintAdjustmentMode: Int { case automatic, normal, dimmed }
  public init(frame: CGRect) {}; public required init?(coder: NSCoder) {}; public convenience override init() { self.init(frame: .zero) }
  open class var layerClass: AnyClass { CALayer.self }
  open var backgroundColor: UIColor?; open var frame: CGRect = .zero; open var bounds: CGRect = .zero; open var center: CGPoint = .zero
  open var transform: CGAffineTransform = .identity; open var alpha: CGFloat = 1; open var isHidden = false; open var isOpaque = true; open var clipsToBounds = false
  open var tintColor: UIColor! = .black; open var tintAdjustmentMode: TintAdjustmentMode = .automatic; open var contentMode: ContentMode = .scaleToFill
  open var tag = 0; public var layer: CALayer { CALayer() }; open var isUserInteractionEnabled = true; open var isMultipleTouchEnabled = false; open var isExclusiveTouch = false
  open var contentScaleFactor: CGFloat = 2; open var translatesAutoresizingMaskIntoConstraints = true; open var autoresizingMask: AutoresizingMask = []
  open var superview: UIView? { nil }; open var subviews: [UIView] { [] }; open var window: UIWindow? { nil }
  open var layoutMargins: UIEdgeInsets = .zero; open var directionalLayoutMargins: NSDirectionalEdgeInsets = .zero; open var safeAreaInsets: UIEdgeInsets { .zero }
  open var insetsLayoutMarginsFromSafeArea = true; open var preservesSuperviewLayoutMargins = false
  open var traitCollection: UITraitCollection { UITraitCollection() }; open var overrideUserInterfaceStyle: UIUserInterfaceStyle = .unspecified
  open var gestureRecognizers: [UIGestureRecognizer]?; open var interactions: [UIInteraction] = []
  open var intrinsicContentSize: CGSize { .zero }; public static let noIntrinsicMetric: CGFloat = -1
  open var isAccessibilityElement = false; open var accessibilityLabel: String?; open var accessibilityValue: String?; open var accessibilityHint: String?
  open var accessibilityIdentifier: String?; open var accessibilityTraits: UIAccessibilityTraits = []; open var accessibilityCustomActions: [UIAccessibilityCustomAction]?
  open var accessibilityElements: [Any]?; open var accessibilityFrame: CGRect = .zero; open var accessibilityViewIsModal = false; open var accessibilityRespondsToUserInteraction = true
  open var shouldGroupAccessibilityChildren = false; open var accessibilityElementsHidden = false; open var accessibilityUserInputLabels: [String]!
  open var largeContentTitle: String?; open var largeContentImage: UIImage?; open var showsLargeContentViewer = false
  open var scalesLargeContentImage = false; open var largeContentImageInsets: UIEdgeInsets = .zero
  open func accessibilityIncrement() {}; open func accessibilityDecrement() {}; open func accessibilityActivate() -> Bool { false }
  open func addSubview(_ v: UIView) {}; open func removeFromSuperview() {}; open func insertSubview(_ v: UIView, at i: Int) {}
  open func insertSubview(_ v: UIView, belowSubview s: UIView) {}; open func insertSubview(_ v: UIView, aboveSubview s: UIView) {}
  open func bringSubviewToFront(_ v: UIView) {}; open func sendSubviewToBack(_ v: UIView) {}; open func exchangeSubview(at a: Int, withSubviewAt b: Int) {}
  open func isDescendant(of v: UIView) -> Bool { false }; open func viewWithTag(_ t: Int) -> UIView? { nil }
  open func addGestureRecognizer(_ g: UIGestureRecognizer) {}; open func removeGestureRecognizer(_ g: UIGestureRecognizer) {}
  open func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool { true }
  open func addInteraction(_ i: UIInteraction) {}; open func removeInteraction(_ i: UIInteraction) {}
  open func addLayoutGuide(_ g: UILayoutGuide) {}; open func removeLayoutGuide(_ g: UILayoutGuide) {}
  open func addConstraint(_ c: NSLayoutConstraint) {}; open func addConstraints(_ c: [NSLayoutConstraint]) {}; open func removeConstraints(_ c: [NSLayoutConstraint]) {}
  open var constraints: [NSLayoutConstraint] { [] }
  open func layoutSubviews() {}; open func setNeedsLayout() {}; open func layoutIfNeeded() {}; open func setNeedsDisplay() {}; open func setNeedsDisplay(_ r: CGRect) {}
  open func draw(_ rect: CGRect) {}; open func sizeThatFits(_ s: CGSize) -> CGSize { s }; open func sizeToFit() {}; open func invalidateIntrinsicContentSize() {}
  open func systemLayoutSizeFitting(_ s: CGSize) -> CGSize { s }
  open func systemLayoutSizeFitting(_ s: CGSize, withHorizontalFittingPriority h: UILayoutPriority, verticalFittingPriority v: UILayoutPriority) -> CGSize { s }
  public static let layoutFittingCompressedSize = CGSize.zero; public static let layoutFittingExpandedSize = CGSize.zero
  open func didMoveToWindow() {}; open func didMoveToSuperview() {}; open func willMove(toWindow w: UIWindow?) {}; open func willMove(toSuperview v: UIView?) {}
  open func didAddSubview(_ v: UIView) {}; open func willRemoveSubview(_ v: UIView) {}; open func tintColorDidChange() {}; open func safeAreaInsetsDidChange() {}
  open func layoutMarginsDidChange() {}; open func traitCollectionDidChange(_ previous: UITraitCollection?) {}
  open func hitTest(_ p: CGPoint, with event: UIEvent?) -> UIView? { nil }; open func point(inside p: CGPoint, with event: UIEvent?) -> Bool { false }
  open func convert(_ p: CGPoint, to v: UIView?) -> CGPoint { p }; open func convert(_ p: CGPoint, from v: UIView?) -> CGPoint { p }
  open func convert(_ r: CGRect, to v: UIView?) -> CGRect { r }; open func convert(_ r: CGRect, from v: UIView?) -> CGRect { r }
  @discardableResult open func endEditing(_ force: Bool) -> Bool { true }
  open func snapshotView(afterScreenUpdates: Bool) -> UIView? { nil }
  @discardableResult open func drawHierarchy(in r: CGRect, afterScreenUpdates: Bool) -> Bool { true }
  open func setContentHuggingPriority(_ p: UILayoutPriority, for a: NSLayoutConstraint.Axis) {}
  open func setContentCompressionResistancePriority(_ p: UILayoutPriority, for a: NSLayoutConstraint.Axis) {}
  open func contentHuggingPriority(for a: NSLayoutConstraint.Axis) -> UILayoutPriority { .defaultLow }
  open func contentCompressionResistancePriority(for a: NSLayoutConstraint.Axis) -> UILayoutPriority { .defaultHigh }
  public var topAnchor: NSLayoutYAxisAnchor { NSLayoutYAxisAnchor() }; public var bottomAnchor: NSLayoutYAxisAnchor { NSLayoutYAxisAnchor() }
  public var centerYAnchor: NSLayoutYAxisAnchor { NSLayoutYAxisAnchor() }; public var firstBaselineAnchor: NSLayoutYAxisAnchor { NSLayoutYAxisAnchor() }
  public var lastBaselineAnchor: NSLayoutYAxisAnchor { NSLayoutYAxisAnchor() }
  public var leadingAnchor: NSLayoutXAxisAnchor { NSLayoutXAxisAnchor() }; public var trailingAnchor: NSLayoutXAxisAnchor { NSLayoutXAxisAnchor() }
  public var leftAnchor: NSLayoutXAxisAnchor { NSLayoutXAxisAnchor() }; public var rightAnchor: NSLayoutXAxisAnchor { NSLayoutXAxisAnchor() }
  public var centerXAnchor: NSLayoutXAxisAnchor { NSLayoutXAxisAnchor() }
  public var widthAnchor: NSLayoutDimension { NSLayoutDimension() }; public var heightAnchor: NSLayoutDimension { NSLayoutDimension() }
  public var safeAreaLayoutGuide: UILayoutGuide { UILayoutGuide() }; public var layoutMarginsGuide: UILayoutGuide { UILayoutGuide() }
  public var readableContentGuide: UILayoutGuide { UILayoutGuide() }; public var keyboardLayoutGuide: UIKeyboardLayoutGuide { UIKeyboardLayoutGuide() }
  public struct LayoutRegion { public enum AdaptivityAxis { case horizontal, vertical }
    public static func safeArea(cornerAdaptation: AdaptivityAxis? = nil) -> LayoutRegion { LayoutRegion() }
    public static func margins(cornerAdaptation: AdaptivityAxis? = nil) -> LayoutRegion { LayoutRegion() } }
  public func layoutGuide(for region: LayoutRegion) -> UILayoutGuide { safeAreaLayoutGuide }
  open class func animate(withDuration d: TimeInterval, animations: @escaping () -> Void) {}
  open class func animate(withDuration d: TimeInterval, animations: @escaping () -> Void, completion: ((Bool) -> Void)? = nil) {}
  open class func animate(withDuration d: TimeInterval, delay: TimeInterval, options: AnimationOptions = [], animations: @escaping () -> Void, completion: ((Bool) -> Void)? = nil) {}
  open class func animate(withDuration d: TimeInterval, delay: TimeInterval, usingSpringWithDamping: CGFloat, initialSpringVelocity: CGFloat,
                          options: AnimationOptions = [], animations: @escaping () -> Void, completion: ((Bool) -> Void)? = nil) {}
  open class func transition(with v: UIView, duration: TimeInterval, options: AnimationOptions = [], animations: (() -> Void)?, completion: ((Bool) -> Void)? = nil) {}
  open class func performWithoutAnimation(_ actions: () -> Void) {}; open class var areAnimationsEnabled: Bool { true }
  open class func setAnimationsEnabled(_ e: Bool) {} }
open class UIWindow: UIView { public init(windowScene: UIWindowScene) { super.init(frame: .zero) }; public override init(frame: CGRect) { super.init(frame: frame) }
  public required init?(coder: NSCoder) { super.init(coder: coder) }
  public struct Level: RawRepresentable, Hashable { public var rawValue: CGFloat; public init(rawValue: CGFloat) { self.rawValue = rawValue }; public init(_ v: CGFloat) { rawValue = v }
    public static let normal = Level(0); public static let statusBar = Level(1000); public static let alert = Level(2000) }
  open var windowLevel: Level = .normal; open var canBecomeKey: Bool { true }
  open var windowScene: UIWindowScene?; open var rootViewController: UIViewController?; open var screen: UIScreen { UIScreen() }
  open var isKeyWindow: Bool { false }; open func makeKeyAndVisible() {}; open func makeKey() {} }

// MARK: Auto Layout
public struct UILayoutPriority: RawRepresentable, Hashable, Comparable { public var rawValue: Float
  public init(rawValue: Float) { self.rawValue = rawValue }; public init(_ v: Float) { rawValue = v }
  public static let required = UILayoutPriority(1000); public static let defaultHigh = UILayoutPriority(750); public static let defaultLow = UILayoutPriority(250)
  public static let fittingSizeLevel = UILayoutPriority(50); public static let dragThatCanResizeScene = UILayoutPriority(510)
  public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
  public static func + (a: Self, b: Float) -> Self { Self(a.rawValue + b) }; public static func - (a: Self, b: Float) -> Self { Self(a.rawValue - b) } }
open class NSLayoutConstraint: NSObject {
  public enum Axis: Int { case horizontal, vertical }
  public enum Attribute: Int { case left = 1, right, top, bottom, leading, trailing, width, height, centerX, centerY, notAnAttribute = 0 }
  public enum Relation: Int { case lessThanOrEqual = -1, equal, greaterThanOrEqual }
  public convenience init(item: Any, attribute: Attribute, relatedBy: Relation, toItem: Any?, attribute a2: Attribute, multiplier: CGFloat, constant: CGFloat) { self.init() }
  open var isActive = false; open var constant: CGFloat = 0; open var priority = UILayoutPriority.required; open var identifier: String?
  open var multiplier: CGFloat { 1 }; open var firstItem: AnyObject? { nil }; open var secondItem: AnyObject? { nil }
  open class func activate(_ c: [NSLayoutConstraint]) {}; open class func deactivate(_ c: [NSLayoutConstraint]) {} }
open class NSLayoutAnchor<AnchorType: AnyObject>: NSObject {
  open func constraint(equalTo a: NSLayoutAnchor<AnchorType>) -> NSLayoutConstraint { NSLayoutConstraint() }
  open func constraint(greaterThanOrEqualTo a: NSLayoutAnchor<AnchorType>) -> NSLayoutConstraint { NSLayoutConstraint() }
  open func constraint(lessThanOrEqualTo a: NSLayoutAnchor<AnchorType>) -> NSLayoutConstraint { NSLayoutConstraint() }
  open func constraint(equalTo a: NSLayoutAnchor<AnchorType>, constant: CGFloat) -> NSLayoutConstraint { NSLayoutConstraint() }
  open func constraint(greaterThanOrEqualTo a: NSLayoutAnchor<AnchorType>, constant: CGFloat) -> NSLayoutConstraint { NSLayoutConstraint() }
  open func constraint(lessThanOrEqualTo a: NSLayoutAnchor<AnchorType>, constant: CGFloat) -> NSLayoutConstraint { NSLayoutConstraint() } }
open class NSLayoutXAxisAnchor: NSLayoutAnchor<NSLayoutXAxisAnchor> {
  open func constraint(equalToSystemSpacingAfter a: NSLayoutXAxisAnchor, multiplier: CGFloat) -> NSLayoutConstraint { NSLayoutConstraint() }
  open func anchorWithOffset(to a: NSLayoutXAxisAnchor) -> NSLayoutDimension { NSLayoutDimension() } }
open class NSLayoutYAxisAnchor: NSLayoutAnchor<NSLayoutYAxisAnchor> {
  open func constraint(equalToSystemSpacingBelow a: NSLayoutYAxisAnchor, multiplier: CGFloat) -> NSLayoutConstraint { NSLayoutConstraint() }
  open func anchorWithOffset(to a: NSLayoutYAxisAnchor) -> NSLayoutDimension { NSLayoutDimension() } }
open class NSLayoutDimension: NSLayoutAnchor<NSLayoutDimension> {
  open func constraint(equalToConstant c: CGFloat) -> NSLayoutConstraint { NSLayoutConstraint() }
  open func constraint(greaterThanOrEqualToConstant c: CGFloat) -> NSLayoutConstraint { NSLayoutConstraint() }
  open func constraint(lessThanOrEqualToConstant c: CGFloat) -> NSLayoutConstraint { NSLayoutConstraint() }
  open func constraint(equalTo a: NSLayoutDimension, multiplier: CGFloat) -> NSLayoutConstraint { NSLayoutConstraint() }
  open func constraint(greaterThanOrEqualTo a: NSLayoutDimension, multiplier: CGFloat) -> NSLayoutConstraint { NSLayoutConstraint() }
  open func constraint(lessThanOrEqualTo a: NSLayoutDimension, multiplier: CGFloat) -> NSLayoutConstraint { NSLayoutConstraint() }
  open func constraint(equalTo a: NSLayoutDimension, multiplier: CGFloat, constant: CGFloat) -> NSLayoutConstraint { NSLayoutConstraint() }
  open func constraint(greaterThanOrEqualTo a: NSLayoutDimension, multiplier: CGFloat, constant: CGFloat) -> NSLayoutConstraint { NSLayoutConstraint() }
  open func constraint(lessThanOrEqualTo a: NSLayoutDimension, multiplier: CGFloat, constant: CGFloat) -> NSLayoutConstraint { NSLayoutConstraint() } }

// MARK: Controls
open class UIControl: UIView, UIContextMenuInteractionDelegate {
  open func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? { nil }
  public struct Event: OptionSet { public let rawValue: UInt; public init(rawValue: UInt) { self.rawValue = rawValue }
    public static let touchDown = Event(rawValue: 1); public static let touchDownRepeat = Event(rawValue: 2); public static let touchDragInside = Event(rawValue: 4)
    public static let touchDragOutside = Event(rawValue: 8); public static let touchDragEnter = Event(rawValue: 16); public static let touchDragExit = Event(rawValue: 32)
    public static let touchUpInside = Event(rawValue: 64); public static let touchUpOutside = Event(rawValue: 128); public static let touchCancel = Event(rawValue: 256)
    public static let valueChanged = Event(rawValue: 4096); public static let primaryActionTriggered = Event(rawValue: 8192); public static let menuActionTriggered = Event(rawValue: 16384)
    public static let editingDidBegin = Event(rawValue: 65536); public static let editingChanged = Event(rawValue: 131072)
    public static let editingDidEnd = Event(rawValue: 262144); public static let editingDidEndOnExit = Event(rawValue: 524288); public static let allEvents = Event(rawValue: 0xFFFFFFFF) }
  public struct State: OptionSet, Hashable { public let rawValue: UInt; public init(rawValue: UInt) { self.rawValue = rawValue }
    public static let normal = State([]); public static let highlighted = State(rawValue: 1); public static let disabled = State(rawValue: 2); public static let selected = State(rawValue: 4) }
  public enum ContentHorizontalAlignment: Int { case center, left, right, fill, leading, trailing }
  public enum ContentVerticalAlignment: Int { case center, top, bottom, fill }
  public convenience init(frame: CGRect, primaryAction: UIAction?) { self.init(frame: frame) }
  open var isEnabled = true; open var isSelected = false; open var isHighlighted = false; open var isTracking: Bool { false }; open var isTouchInside: Bool { false }
  open var contentHorizontalAlignment: ContentHorizontalAlignment = .center; open var contentVerticalAlignment: ContentVerticalAlignment = .center
  open var state: State { [] }; open var isContextMenuInteractionEnabled = false; open var showsMenuAsPrimaryAction = false; open var toolTip: String?
  open func addTarget(_ target: Any?, action: Selector, for e: Event) {}; open func removeTarget(_ target: Any?, action: Selector?, for e: Event) {}
  open func addAction(_ a: UIAction, for e: Event) {}; open func removeAction(_ a: UIAction, for e: Event) {}
  open func removeAction(identifiedBy id: UIAction.Identifier, for e: Event) {}
  open func sendActions(for e: Event) {}; open func sendAction(_ a: UIAction) {}
  open func beginTracking(_ t: UITouch, with e: UIEvent?) -> Bool { true }; open func continueTracking(_ t: UITouch, with e: UIEvent?) -> Bool { true }
  open func endTracking(_ t: UITouch?, with e: UIEvent?) {}; open func cancelTracking(with e: UIEvent?) {} }
public struct UIConfigurationTextAttributesTransformer { public init(_ transform: @escaping (AttributeContainer) -> AttributeContainer) {} }
public struct UIBackgroundConfiguration { public static func clear() -> UIBackgroundConfiguration { UIBackgroundConfiguration() }
  public static func listPlainCell() -> UIBackgroundConfiguration { UIBackgroundConfiguration() }
  public var backgroundColor: UIColor?; public var cornerRadius: CGFloat = 0; public var strokeColor: UIColor?; public var strokeWidth: CGFloat = 0
  public var strokeOutset: CGFloat = 0; public var visualEffect: UIVisualEffect?; public var image: UIImage?; public var customView: UIView?
  public var backgroundInsets: NSDirectionalEdgeInsets = .zero }
open class UIButton: UIControl {
  public enum ButtonType: Int { case custom, system, detailDisclosure, infoLight, infoDark, contactAdd, close }
  public enum Role: Int { case normal, primary, cancel, destructive }
  public struct Configuration {
    public enum CornerStyle { case fixed, dynamic, small, medium, large, capsule }
    public enum Size { case mini, small, medium, large }
    public enum TitleAlignment { case automatic, leading, center, trailing }
    public static func plain() -> Configuration { Configuration() }; public static func tinted() -> Configuration { Configuration() }
    public static func gray() -> Configuration { Configuration() }; public static func filled() -> Configuration { Configuration() }
    public static func borderless() -> Configuration { Configuration() }; public static func bordered() -> Configuration { Configuration() }
    public static func borderedTinted() -> Configuration { Configuration() }; public static func borderedProminent() -> Configuration { Configuration() }
    public var title: String?; public var subtitle: String?; public var attributedTitle: AttributedString?; public var attributedSubtitle: AttributedString?
    public var image: UIImage?; public var imagePlacement: NSDirectionalRectEdge = .leading; public var imagePadding: CGFloat = 0; public var titlePadding: CGFloat = 0
    public var preferredSymbolConfigurationForImage: UIImage.SymbolConfiguration?; public var titleAlignment: TitleAlignment = .automatic
    public var baseForegroundColor: UIColor?; public var baseBackgroundColor: UIColor?; public var background = UIBackgroundConfiguration()
    public var cornerStyle: CornerStyle = .dynamic; public var buttonSize: Size = .medium; public var contentInsets: NSDirectionalEdgeInsets = .zero
    public var titleTextAttributesTransformer: UIConfigurationTextAttributesTransformer?; public var subtitleTextAttributesTransformer: UIConfigurationTextAttributesTransformer?
    public var imageColorTransformer: UIConfigurationColorTransformer?; public var showsActivityIndicator = false; public var titleLineBreakMode: NSLineBreakMode = .byTruncatingTail
    public var automaticallyUpdateForSelection = true }
  public typealias ConfigurationUpdateHandler = (UIButton) -> Void
  public convenience init(type: ButtonType) { self.init(frame: .zero) }; public convenience init(type: ButtonType, primaryAction: UIAction?) { self.init(frame: .zero) }
  public convenience init(configuration: Configuration, primaryAction: UIAction? = nil) { self.init(frame: .zero) }
  public convenience init(primaryAction: UIAction?) { self.init(frame: .zero) }
  open var configuration: Configuration?; open var configurationUpdateHandler: ConfigurationUpdateHandler?; open var automaticallyUpdatesConfiguration = true
  open var menu: UIMenu?; open var changesSelectionAsPrimaryAction = false; open var isPointerInteractionEnabled = false; open var role: Role = .normal
  open var titleLabel: UILabel? { nil }; open var imageView: UIImageView? { nil }; open var currentTitle: String? { nil }; open var currentImage: UIImage? { nil }
  open var buttonType: ButtonType { .custom }; open var adjustsImageWhenHighlighted = true; open var showsTouchWhenHighlighted = false
  open func setNeedsUpdateConfiguration() {}; open func updateConfiguration() {}
  open func setTitle(_ t: String?, for s: State) {}; open func setTitleColor(_ c: UIColor?, for s: State) {}; open func setImage(_ i: UIImage?, for s: State) {}
  open func setBackgroundImage(_ i: UIImage?, for s: State) {}; open func setAttributedTitle(_ t: NSAttributedString?, for s: State) {}
  open func setPreferredSymbolConfiguration(_ c: UIImage.SymbolConfiguration?, forImageIn s: State) {}
  open func title(for s: State) -> String? { nil }; open func image(for s: State) -> UIImage? { nil } }
public struct UIConfigurationColorTransformer { public init(_ t: @escaping (UIColor) -> UIColor) {}; public static let grayscale = UIConfigurationColorTransformer { $0 } }
public struct NSDirectionalRectEdge: OptionSet { public let rawValue: UInt; public init(rawValue: UInt) { self.rawValue = rawValue }
  public static let top = NSDirectionalRectEdge(rawValue: 1); public static let leading = NSDirectionalRectEdge(rawValue: 2)
  public static let bottom = NSDirectionalRectEdge(rawValue: 4); public static let trailing = NSDirectionalRectEdge(rawValue: 8); public static let all = NSDirectionalRectEdge(rawValue: 15) }
open class UILabel: UIView {
  open var text: String?; open var attributedText: NSAttributedString?; open var font: UIFont! = UIFont.systemFont(ofSize: 17); open var textColor: UIColor! = .black
  open var textAlignment: NSTextAlignment = .natural; open var numberOfLines = 1; open var lineBreakMode: NSLineBreakMode = .byTruncatingTail
  open var adjustsFontSizeToFitWidth = false; open var minimumScaleFactor: CGFloat = 0; open var adjustsFontForContentSizeCategory = false
  open var isEnabled = true; open var highlightedTextColor: UIColor?; open var isHighlighted = false; open var preferredMaxLayoutWidth: CGFloat = 0
  open var allowsDefaultTighteningForTruncation = false; open var baselineAdjustment: Int = 0; open var showsExpansionTextWhenTruncated = false }
public class UIImageView: UIView {
  public convenience init(image: UIImage?) { self.init(frame: .zero) }; public convenience init(image: UIImage?, highlightedImage: UIImage?) { self.init(frame: .zero) }
  public var image: UIImage?; public var highlightedImage: UIImage?; public var isHighlighted = false; public var preferredSymbolConfiguration: UIImage.SymbolConfiguration?
  public var animationImages: [UIImage]?; public func startAnimating() {}; public func stopAnimating() {} }
public enum UIKeyboardType: Int { case `default`, asciiCapable, numbersAndPunctuation, URL, numberPad, phonePad, namePhonePad, emailAddress, decimalPad, twitter, webSearch, asciiCapableNumberPad }
public enum UIReturnKeyType: Int { case `default`, go, google, join, next, route, search, send, yahoo, done, emergencyCall, `continue` }
public enum UITextAutocapitalizationType: Int { case none, words, sentences, allCharacters }
public enum UITextAutocorrectionType: Int { case `default`, no, yes }
public enum UITextSpellCheckingType: Int { case `default`, no, yes }
public enum UITextSmartDashesType: Int { case `default`, no, yes }
public enum UITextSmartQuotesType: Int { case `default`, no, yes }
public protocol UITextFieldDelegate: AnyObject {}
public protocol UITextInputTraits: AnyObject {}
open class UITextPosition: NSObject {}
open class UITextRange: NSObject { open var start: UITextPosition { UITextPosition() }; open var end: UITextPosition { UITextPosition() }; open var isEmpty: Bool { true } }
open class UITextField: UIControl {
  public enum BorderStyle: Int { case none, line, bezel, roundedRect }
  public enum ViewMode: Int { case never, whileEditing, unlessEditing, always }
  public static let textDidChangeNotification = Notification.Name("UITextFieldTextDidChangeNotification")
  open var text: String?; open var attributedText: NSAttributedString?; open var placeholder: String?; open var attributedPlaceholder: NSAttributedString?
  open var font: UIFont?; open var textColor: UIColor?; open var textAlignment: NSTextAlignment = .natural; open var borderStyle: BorderStyle = .none
  open weak var delegate: UITextFieldDelegate?; open var clearButtonMode: ViewMode = .never; open var clearsOnBeginEditing = false; open var adjustsFontSizeToFitWidth = false
  open var minimumFontSize: CGFloat = 0; open var leftView: UIView?; open var leftViewMode: ViewMode = .never; open var rightView: UIView?; open var rightViewMode: ViewMode = .never
  open var keyboardType: UIKeyboardType = .default; open var returnKeyType: UIReturnKeyType = .default; open var autocapitalizationType: UITextAutocapitalizationType = .sentences
  open var autocorrectionType: UITextAutocorrectionType = .default; open var spellCheckingType: UITextSpellCheckingType = .default
  open var smartDashesType: UITextSmartDashesType = .default; open var smartQuotesType: UITextSmartQuotesType = .default; open var isSecureTextEntry = false
  open var enablesReturnKeyAutomatically = false; open var isEditing: Bool { false }; open override var inputAccessoryView: UIView? { get { nil } set {} }
  open var selectedTextRange: UITextRange?; open var beginningOfDocument: UITextPosition { UITextPosition() }; open var endOfDocument: UITextPosition { UITextPosition() }
  open func textRange(from a: UITextPosition, to b: UITextPosition) -> UITextRange? { nil } }
open class UIScrollView: UIView {
  public enum KeyboardDismissMode: Int { case none, onDrag, interactive, onDragWithAccessory, interactiveWithAccessory }
  public enum ContentInsetAdjustmentBehavior: Int { case automatic, scrollableAxes, never, always }
  public enum IndicatorStyle: Int { case `default`, black, white }
  open var contentSize: CGSize = .zero; open var contentOffset: CGPoint = .zero; open var contentInset: UIEdgeInsets = .zero; open var adjustedContentInset: UIEdgeInsets { .zero }
  open weak var delegate: UIScrollViewDelegate?; open var isScrollEnabled = true; open var isPagingEnabled = false; open var bounces = true
  open var alwaysBounceVertical = false; open var alwaysBounceHorizontal = false; open var showsVerticalScrollIndicator = true; open var showsHorizontalScrollIndicator = true
  open var verticalScrollIndicatorInsets: UIEdgeInsets = .zero; open var scrollIndicatorInsets: UIEdgeInsets = .zero; open var indicatorStyle: IndicatorStyle = .default
  open var keyboardDismissMode: KeyboardDismissMode = .none; open var contentInsetAdjustmentBehavior: ContentInsetAdjustmentBehavior = .automatic
  open var minimumZoomScale: CGFloat = 1; open var maximumZoomScale: CGFloat = 1; open var zoomScale: CGFloat = 1; open var delaysContentTouches = true; open var canCancelContentTouches = true
  open var isDragging: Bool { false }; open var isDecelerating: Bool { false }; open var isTracking: Bool { false }
  open func touchesShouldCancel(in view: UIView) -> Bool { true }; open func touchesShouldBegin(_ touches: Set<UITouch>, with event: UIEvent?, in view: UIView) -> Bool { true }
  open var panGestureRecognizer: UIPanGestureRecognizer { UIPanGestureRecognizer(target: nil, action: nil) }
  open var contentLayoutGuide: UILayoutGuide { UILayoutGuide() }; open var frameLayoutGuide: UILayoutGuide { UILayoutGuide() }
  open func setContentOffset(_ p: CGPoint, animated: Bool) {}; open func scrollRectToVisible(_ r: CGRect, animated: Bool) {}; open func flashScrollIndicators() {}
  open func setZoomScale(_ s: CGFloat, animated: Bool) {} }
public protocol UIScrollViewDelegate: AnyObject {}
public protocol UITextViewDelegate: UIScrollViewDelegate {}
open class UITextView: UIScrollView {
  public static let textDidChangeNotification = Notification.Name("UITextViewTextDidChangeNotification")
  public convenience init(frame: CGRect, textContainer: NSTextContainer?) { self.init(frame: frame) }
  public convenience init(usingTextLayoutManager: Bool) { self.init(frame: .zero) }
  open var text: String! = ""; open var attributedText: NSAttributedString! = NSAttributedString(string: ""); open var font: UIFont?; open var textColor: UIColor?
  open var textAlignment: NSTextAlignment = .natural; open var isEditable = true; open var isSelectable = true
  open var selectedRange = NSRange(location: 0, length: 0); open var typingAttributes: [NSAttributedString.Key: Any] = [:]; open var textContainerInset: UIEdgeInsets = .zero
  open var textContainer: NSTextContainer { NSTextContainer() }; open var layoutManager: NSLayoutManager { NSLayoutManager() }
  open var textStorage: NSTextStorage { NSTextStorage(string: "") }
  open var keyboardType: UIKeyboardType = .default; open var returnKeyType: UIReturnKeyType = .default; open var autocapitalizationType: UITextAutocapitalizationType = .sentences
  open var autocorrectionType: UITextAutocorrectionType = .default; open var spellCheckingType: UITextSpellCheckingType = .default
  open var smartDashesType: UITextSmartDashesType = .default; open var smartQuotesType: UITextSmartQuotesType = .default; open var allowsEditingTextAttributes = false
  open var selectedTextRange: UITextRange?; open var beginningOfDocument: UITextPosition { UITextPosition() }; open var endOfDocument: UITextPosition { UITextPosition() }
  open func textRange(from a: UITextPosition, to b: UITextPosition) -> UITextRange? { nil }
  open func caretRect(for p: UITextPosition) -> CGRect { .zero }; open func scrollRangeToVisible(_ r: NSRange) {} }
open class UISlider: UIControl {
  open var value: Float = 0; open var minimumValue: Float = 0; open var maximumValue: Float = 1; open var isContinuous = true
  open var minimumTrackTintColor: UIColor?; open var maximumTrackTintColor: UIColor?; open var thumbTintColor: UIColor?
  open var minimumValueImage: UIImage?; open var maximumValueImage: UIImage?
  open func setValue(_ v: Float, animated: Bool) {}; open func setThumbImage(_ i: UIImage?, for s: State) {}
  open func setMinimumTrackImage(_ i: UIImage?, for s: State) {}; open func setMaximumTrackImage(_ i: UIImage?, for s: State) {}
  open func thumbRect(forBounds b: CGRect, trackRect: CGRect, value: Float) -> CGRect { .zero }; open func trackRect(forBounds b: CGRect) -> CGRect { b } }
open class UISegmentedControl: UIControl {
  public static let noSegment = -1
  public convenience init(items: [Any]?) { self.init(frame: .zero) }; public convenience init(frame: CGRect, actions: [UIAction]) { self.init(frame: frame) }
  open var selectedSegmentIndex = 0; open var numberOfSegments: Int { 0 }; open var selectedSegmentTintColor: UIColor?; open var isMomentary = false
  open var apportionsSegmentWidthsByContent = false
  open func setTitle(_ t: String?, forSegmentAt i: Int) {}; open func titleForSegment(at i: Int) -> String? { nil }
  open func setImage(_ i: UIImage?, forSegmentAt s: Int) {}; open func setEnabled(_ e: Bool, forSegmentAt i: Int) {}; open func isEnabledForSegment(at i: Int) -> Bool { true }
  open func insertSegment(withTitle t: String?, at i: Int, animated: Bool) {}; open func insertSegment(action: UIAction, at i: Int, animated: Bool) {}
  open func removeAllSegments() {}; open func removeSegment(at i: Int, animated: Bool) {}
  open func setWidth(_ w: CGFloat, forSegmentAt i: Int) {}; open func setTitleTextAttributes(_ a: [NSAttributedString.Key: Any]?, for s: State) {} }
open class UISwitch: UIControl { open var isOn = false; open var onTintColor: UIColor?; open var thumbTintColor: UIColor?; open func setOn(_ on: Bool, animated: Bool) {} }
open class UIColorWell: UIControl { open var supportsAlpha = true; open var title: String?; open var selectedColor: UIColor? }
open class UIStepper: UIControl { open var autorepeat = true; open var wraps = false; open var value: Double = 0; open var minimumValue: Double = 0; open var maximumValue: Double = 100; open var stepValue: Double = 1 }
open class UIProgressView: UIView {
  public enum Style: Int { case `default`, bar }
  public convenience init(progressViewStyle: Style) { self.init(frame: .zero) }
  open var progress: Float = 0; open var progressTintColor: UIColor?; open var trackTintColor: UIColor?; open var progressViewStyle: Style = .default
  open func setProgress(_ p: Float, animated: Bool) {} }
open class UIActivityIndicatorView: UIView {
  public enum Style: Int { case medium = 100, large = 101 }
  public convenience init(style: Style) { self.init(frame: .zero) }
  open var style: Style = .medium; open var color: UIColor! = .gray; open var hidesWhenStopped = true; open var isAnimating: Bool { false }
  open func startAnimating() {}; open func stopAnimating() {} }
open class UIVisualEffect: NSObject {}
open class UIBlurEffect: UIVisualEffect {
  public enum Style: Int { case extraLight, light, dark, regular, prominent, systemUltraThinMaterial, systemThinMaterial, systemMaterial, systemThickMaterial, systemChromeMaterial,
    systemUltraThinMaterialLight, systemThinMaterialLight, systemMaterialLight, systemThickMaterialLight, systemChromeMaterialLight,
    systemUltraThinMaterialDark, systemThinMaterialDark, systemMaterialDark, systemThickMaterialDark, systemChromeMaterialDark }
  public convenience init(style: Style) { self.init() } }
open class UIVibrancyEffect: UIVisualEffect { public convenience init(blurEffect: UIBlurEffect) { self.init() } }
open class UIVisualEffectView: UIView { public convenience init(effect: UIVisualEffect?) { self.init(frame: .zero) }
  open var contentView: UIView { UIView() }; open var effect: UIVisualEffect? }
open class UIStackView: UIView {
  public enum Distribution: Int { case fill, fillEqually, fillProportionally, equalSpacing, equalCentering }
  public enum Alignment: Int { case fill, leading, firstBaseline, center, trailing, lastBaseline
    public static var top: Alignment { .leading }; public static var bottom: Alignment { .trailing } }
  public static let spacingUseDefault = CGFloat.greatestFiniteMagnitude; public static let spacingUseSystem = CGFloat.leastNormalMagnitude
  public convenience init(arrangedSubviews: [UIView]) { self.init(frame: .zero) }
  open var axis: NSLayoutConstraint.Axis = .horizontal; open var distribution: Distribution = .fill; open var alignment: Alignment = .fill; open var spacing: CGFloat = 0
  open var isBaselineRelativeArrangement = false; open var isLayoutMarginsRelativeArrangement = false
  open var arrangedSubviews: [UIView] { [] }; open func addArrangedSubview(_ v: UIView) {}; open func removeArrangedSubview(_ v: UIView) {}
  open func insertArrangedSubview(_ v: UIView, at i: Int) {}; open func setCustomSpacing(_ s: CGFloat, after v: UIView) {}; open func customSpacing(after v: UIView) -> CGFloat { 0 } }

// MARK: Gestures and interactions
public protocol UIGestureRecognizerDelegate: AnyObject {}
open class UIGestureRecognizer: NSObject {
  public enum State: Int { case possible, began, changed, ended, cancelled, failed; public static var recognized: State { .ended } }
  public init(target: Any?, action: Selector?) {}; public override init() {}
  open func addTarget(_ t: Any, action: Selector) {}; open func removeTarget(_ t: Any?, action: Selector?) {}
  open weak var delegate: UIGestureRecognizerDelegate?; open var state: State = .possible; open var isEnabled = true; open var view: UIView? { nil }
  open var cancelsTouchesInView = true; open var delaysTouchesBegan = false; open var delaysTouchesEnded = true; open var requiresExclusiveTouchType = true
  open var allowedTouchTypes: [NSNumber] = []; open var allowedPressTypes: [NSNumber] = []; open var numberOfTouches: Int { 0 }; open var name: String?
  open var modifierFlags: UIKeyModifierFlags { [] }; open var buttonMask: UIEvent.ButtonMask { [] }
  open func location(in v: UIView?) -> CGPoint { .zero }; open func location(ofTouch i: Int, in v: UIView?) -> CGPoint { .zero }
  open func require(toFail other: UIGestureRecognizer) {}; open func reset() {}
  open func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {}; open func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {}
  open func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {}; open func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {} }
public struct UIScrollTypeMask: OptionSet { public let rawValue: Int; public init(rawValue: Int) { self.rawValue = rawValue }
  public static let discrete = UIScrollTypeMask(rawValue: 1); public static let continuous = UIScrollTypeMask(rawValue: 2); public static let all = UIScrollTypeMask(rawValue: 3) }
open class UIPanGestureRecognizer: UIGestureRecognizer { open var minimumNumberOfTouches = 1; open var maximumNumberOfTouches = Int.max
  open var allowedScrollTypesMask: UIScrollTypeMask = []
  open func translation(in v: UIView?) -> CGPoint { .zero }; open func setTranslation(_ t: CGPoint, in v: UIView?) {}; open func velocity(in v: UIView?) -> CGPoint { .zero } }
open class UIPinchGestureRecognizer: UIGestureRecognizer { open var scale: CGFloat = 1; open var velocity: CGFloat { 0 } }
open class UIRotationGestureRecognizer: UIGestureRecognizer { open var rotation: CGFloat = 0; open var velocity: CGFloat { 0 } }
open class UITapGestureRecognizer: UIGestureRecognizer { open var numberOfTapsRequired = 1; open var numberOfTouchesRequired = 1; open var buttonMaskRequired: UIEvent.ButtonMask = .primary }
open class UILongPressGestureRecognizer: UIGestureRecognizer { open var minimumPressDuration: TimeInterval = 0.5; open var allowableMovement: CGFloat = 10
  open var numberOfTouchesRequired = 1; open var numberOfTapsRequired = 0 }
open class UISwipeGestureRecognizer: UIGestureRecognizer {
  public struct Direction: OptionSet { public let rawValue: UInt; public init(rawValue: UInt) { self.rawValue = rawValue }
    public static let right = Direction(rawValue: 1); public static let left = Direction(rawValue: 2); public static let up = Direction(rawValue: 4); public static let down = Direction(rawValue: 8) }
  open var direction: Direction = .right; open var numberOfTouchesRequired = 1 }
open class UIHoverGestureRecognizer: UIGestureRecognizer { open var zOffset: CGFloat { 0 }; open var altitudeAngle: CGFloat { 0 }; open var rollAngle: CGFloat { 0 }
  open func azimuthAngle(in v: UIView?) -> CGFloat { 0 }; open func azimuthUnitVector(in v: UIView?) -> CGVector { CGVector(dx: 1, dy: 0) } }
public protocol UIPencilInteractionDelegate: AnyObject {}
public enum UIPencilPreferredAction: Int { case ignore, switchEraser, switchPrevious, showColorPalette, showInkAttributes, showContextualPalette, runSystemShortcut }
public class UIPencilInteraction: NSObject, UIInteraction {
  public struct HoverPose { public var location: CGPoint { .zero }; public var zOffset: CGFloat { 0 }; public var azimuthAngle: CGFloat { 0 }
    public var azimuthUnitVector: CGVector { CGVector(dx: 1, dy: 0) }; public var altitudeAngle: CGFloat { 0 }; public var rollAngle: CGFloat { 0 } }
  public class Tap: NSObject { public var timestamp: TimeInterval { 0 }; public var hoverPose: HoverPose? { nil } }
  public class Squeeze: NSObject { public enum Phase: Int { case began, changed, ended, cancelled }; public var phase: Phase { .began }
    public var timestamp: TimeInterval { 0 }; public var hoverPose: HoverPose? { nil } }
  public convenience init(delegate: UIPencilInteractionDelegate) { self.init() }
  public weak var delegate: UIPencilInteractionDelegate?; public var isEnabled = true; public var view: UIView? { nil }
  public func willMove(to view: UIView?) {}; public func didMove(to view: UIView?) {}
  public class var preferredTapAction: UIPencilPreferredAction { .switchEraser }; public class var preferredSqueezeAction: UIPencilPreferredAction { .showContextualPalette }
  public class var prefersPencilOnlyDrawing: Bool { false }; public class var prefersHoverToolPreview: Bool { false } }
public protocol UIContextMenuInteractionDelegate: AnyObject {}
public class UIContextMenuInteraction: NSObject, UIInteraction { public convenience init(delegate: UIContextMenuInteractionDelegate) { self.init() }
  public var view: UIView? { nil }; public func willMove(to view: UIView?) {}; public func didMove(to view: UIView?) {}
  public func dismissMenu() {}; public func location(in v: UIView?) -> CGPoint { .zero } }
public class UIContextMenuConfiguration: NSObject {
  public typealias PreviewProvider = () -> UIViewController?; public typealias ActionProvider = ([UIMenuElement]) -> UIMenu?
  public convenience init(identifier: NSCopying? = nil, previewProvider: PreviewProvider? = nil, actionProvider: ActionProvider? = nil) { self.init() }
  public var identifier: NSCopying { NSString() } }
public enum UIEditMenuArrowDirection: Int { case automatic, up, down, left, right }
public class UIEditMenuConfiguration: NSObject {
  public convenience init(identifier: AnyHashable?, sourcePoint: CGPoint) { self.init() }
  public var preferredArrowDirection: UIEditMenuArrowDirection = .automatic; public var sourcePoint: CGPoint { .zero } }
// (Its methods are optional in UIKit: required here, so a name or type that is off is an error.)
public protocol UIEditMenuInteractionDelegate: AnyObject {
  func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration, suggestedActions: [UIMenuElement]) -> UIMenu?
  func editMenuInteraction(_ interaction: UIEditMenuInteraction, targetRectFor configuration: UIEditMenuConfiguration) -> CGRect }
public class UIEditMenuInteraction: NSObject, UIInteraction { public convenience init(delegate: UIEditMenuInteractionDelegate?) { self.init() }
  public var view: UIView? { nil }; public func willMove(to view: UIView?) {}; public func didMove(to view: UIView?) {}
  public func presentEditMenu(with configuration: UIEditMenuConfiguration) {}; public func dismissMenu() {}; public func reloadVisibleMenu() {}
  public func updateVisibleMenuPosition(animated: Bool) {} }
public protocol UIPointerInteractionDelegate: AnyObject {}
public class UIPointerInteraction: NSObject, UIInteraction { public convenience init(delegate: UIPointerInteractionDelegate?) { self.init() }
  public var view: UIView? { nil }; public func willMove(to view: UIView?) {}; public func didMove(to view: UIView?) {}; public var isEnabled = true }

// MARK: Drag and drop
public enum UIDropOperation: UInt { case cancel, forbidden, copy, move }
public class NSItemProvider: NSObject {
  public convenience init(object: Any) { self.init() }; public convenience init?(contentsOf url: URL) { self.init() }
  public convenience init(item: Any?, typeIdentifier: String?) { self.init() }
  public var registeredTypeIdentifiers: [String] { [] }; public var suggestedName: String?
  public func hasItemConformingToTypeIdentifier(_ t: String) -> Bool { false }; public func hasRepresentationConforming(toTypeIdentifier t: String, fileOptions: Int = 0) -> Bool { false }
  public func canLoadObject(ofClass c: Any.Type) -> Bool { false }
  @discardableResult public func loadObject(ofClass c: Any.Type, completionHandler: @escaping (Any?, Error?) -> Void) -> Progress { Progress(totalUnitCount: 1) }
  @discardableResult public func loadDataRepresentation(forTypeIdentifier t: String, completionHandler: @escaping (Data?, Error?) -> Void) -> Progress { Progress(totalUnitCount: 1) }
  @discardableResult public func loadFileRepresentation(forTypeIdentifier t: String, completionHandler: @escaping (URL?, Error?) -> Void) -> Progress { Progress(totalUnitCount: 1) }
  @discardableResult public func loadInPlaceFileRepresentation(forTypeIdentifier t: String, completionHandler: @escaping (URL?, Bool, Error?) -> Void) -> Progress { Progress(totalUnitCount: 1) }
  public func registerDataRepresentation(forTypeIdentifier t: String, visibility: Int = 0, loadHandler: @escaping (@escaping (Data?, Error?) -> Void) -> Progress?) {}
  public func registerFileRepresentation(forTypeIdentifier t: String, fileOptions: Int = 0, visibility: Int = 0, loadHandler: @escaping (@escaping (URL?, Bool, Error?) -> Void) -> Progress?) {} }
public class UIDragItem: NSObject { public convenience init(itemProvider: NSItemProvider) { self.init() }
  public var itemProvider: NSItemProvider { NSItemProvider() }; public var localObject: Any?; public var previewProvider: (() -> UIDragPreview?)? }
public class UIDragPreview: NSObject { public convenience init(view: UIView) { self.init() } }
public class UIPreviewParameters: NSObject { public var backgroundColor: UIColor?; public var visiblePath: UIBezierPath?; public var shadowPath: UIBezierPath? }
public class UIDragPreviewParameters: UIPreviewParameters {}
public class UIPreviewTarget: NSObject { public init(container: UIView, center: CGPoint, transform: CGAffineTransform = .identity) {}; public init(container: UIView, center: CGPoint) {} }
public class UIDragPreviewTarget: UIPreviewTarget {}
public class UITargetedPreview: NSObject { public init(view: UIView) {}; public init(view: UIView, parameters: UIPreviewParameters) {}
  public init(view: UIView, parameters: UIPreviewParameters, target: UIPreviewTarget) {}; public var view: UIView { UIView() } }
public class UITargetedDragPreview: UITargetedPreview { public func retargetedPreview(with t: UIDragPreviewTarget) -> UITargetedDragPreview { self } }
public protocol UIDragDropSession: AnyObject { var items: [UIDragItem] { get }; func location(in view: UIView) -> CGPoint
  func hasItemsConforming(toTypeIdentifiers t: [String]) -> Bool; func canLoadObjects(ofClass c: Any.Type) -> Bool; var allowsMoveOperation: Bool { get } }
public protocol UIDragSession: UIDragDropSession { var localContext: Any? { get set } }
public enum UIDropSessionProgressIndicatorStyle: UInt { case none, `default` }
public protocol UIDropSession: UIDragDropSession { var localDragSession: UIDragSession? { get }; var progressIndicatorStyle: UIDropSessionProgressIndicatorStyle { get set }
  func loadObjects(ofClass c: Any.Type, completion: @escaping ([Any]) -> Void) -> Progress }
public class UIDropProposal: NSObject { public convenience init(operation: UIDropOperation) { self.init() }; public var operation: UIDropOperation { .copy }; public var isPrecise = false }
public protocol UIDropInteractionDelegate: AnyObject {}
public protocol UIDragInteractionDelegate: AnyObject {}
public class UIDropInteraction: NSObject, UIInteraction { public convenience init(delegate: UIDropInteractionDelegate) { self.init() }
  public var view: UIView? { nil }; public func willMove(to view: UIView?) {}; public func didMove(to view: UIView?) {}; public var allowsSimultaneousDropSessions = false }
public class UIDragInteraction: NSObject, UIInteraction { public convenience init(delegate: UIDragInteractionDelegate) { self.init() }
  public var view: UIView? { nil }; public func willMove(to view: UIView?) {}; public func didMove(to view: UIView?) {}; public var isEnabled = true }

// MARK: View controllers and presentation
public protocol UIViewControllerTransitionCoordinatorContext: AnyObject { var isAnimated: Bool { get }; var isCancelled: Bool { get }; var transitionDuration: TimeInterval { get } }
public protocol UIViewControllerTransitionCoordinator: UIViewControllerTransitionCoordinatorContext {
  @discardableResult func animate(alongsideTransition animation: ((UIViewControllerTransitionCoordinatorContext) -> Void)?,
                                  completion: ((UIViewControllerTransitionCoordinatorContext) -> Void)?) -> Bool }
public enum UIModalPresentationStyle: Int { case fullScreen, pageSheet, formSheet, currentContext, custom, overFullScreen, overCurrentContext, popover, none = -1, automatic = -2 }
public enum UIModalTransitionStyle: Int { case coverVertical, flipHorizontal, crossDissolve, partialCurl }
public struct UIRectEdge: OptionSet { public let rawValue: UInt; public init(rawValue: UInt) { self.rawValue = rawValue }
  public static let top = UIRectEdge(rawValue: 1); public static let left = UIRectEdge(rawValue: 2); public static let bottom = UIRectEdge(rawValue: 4)
  public static let right = UIRectEdge(rawValue: 8); public static let all = UIRectEdge(rawValue: 15) }
public struct UIPopoverArrowDirection: OptionSet { public let rawValue: UInt; public init(rawValue: UInt) { self.rawValue = rawValue }
  public static let up = UIPopoverArrowDirection(rawValue: 1); public static let down = UIPopoverArrowDirection(rawValue: 2); public static let left = UIPopoverArrowDirection(rawValue: 4)
  public static let right = UIPopoverArrowDirection(rawValue: 8); public static let any = UIPopoverArrowDirection(rawValue: 15); public static let unknown = UIPopoverArrowDirection(rawValue: 0xFFFF) }
public protocol UIAdaptivePresentationControllerDelegate: AnyObject {}
public protocol UIPopoverPresentationControllerDelegate: UIAdaptivePresentationControllerDelegate {}
public protocol UIPopoverPresentationControllerSourceItem: AnyObject {}
open class UIPresentationController: NSObject { open weak var delegate: UIAdaptivePresentationControllerDelegate?
  open var presentedViewController: UIViewController { UIViewController() }; open var presentingViewController: UIViewController { UIViewController() }
  open var containerView: UIView? { nil }; open var presentedView: UIView? { nil } }
open class UIPopoverPresentationController: UIPresentationController {
  open var sourceView: UIView?; open var sourceRect: CGRect = .zero; open var barButtonItem: UIBarButtonItem?; open var sourceItem: UIPopoverPresentationControllerSourceItem?
  open var permittedArrowDirections: UIPopoverArrowDirection = .any; open var backgroundColor: UIColor?; open var passthroughViews: [UIView]?
  open var canOverlapSourceViewRect = false; open var popoverLayoutMargins: UIEdgeInsets = .zero }
open class UISheetPresentationController: UIPresentationController {
  public class Detent: NSObject { public class func medium() -> Detent { Detent() }; public class func large() -> Detent { Detent() } }
  open var detents: [Detent] = []; open var prefersGrabberVisible = false; open var preferredCornerRadius: CGFloat = 0; open var prefersScrollingExpandsWhenScrolledToEdge = true }
open class UINavigationItem: NSObject { open var title: String?; open var titleView: UIView?; open var leftBarButtonItem: UIBarButtonItem?; open var rightBarButtonItem: UIBarButtonItem?
  open var leftBarButtonItems: [UIBarButtonItem]?; open var rightBarButtonItems: [UIBarButtonItem]?; open var hidesBackButton = false; open var prompt: String? }
open class UIBarItem: NSObject { open var accessibilityLabel: String?; open var isEnabled = true; open var title: String?; open var image: UIImage? }
open class UIBarButtonItem: UIBarItem {
  public enum Style: Int { case plain, bordered, done }
  public enum SystemItem: Int { case done, cancel, edit, save, add, flexibleSpace, fixedSpace, compose, reply, action, organize, bookmarks, search, refresh, stop, camera, trash, play, pause, rewind, fastForward, undo, redo, pageCurl, close }
  public convenience init(title: String?, style: Style, target: Any?, action: Selector?) { self.init() }
  public convenience init(image: UIImage?, style: Style, target: Any?, action: Selector?) { self.init() }
  public convenience init(barButtonSystemItem: SystemItem, target: Any?, action: Selector?) { self.init() }
  public convenience init(systemItem: SystemItem, primaryAction: UIAction? = nil, menu: UIMenu? = nil) { self.init() }
  public convenience init(title: String? = nil, image: UIImage? = nil, primaryAction: UIAction? = nil, menu: UIMenu? = nil) { self.init() }
  public convenience init(customView: UIView) { self.init() }
  open var style: Style = .plain; open var menu: UIMenu?; open var tintColor: UIColor?; open var customView: UIView?; open var primaryAction: UIAction? }
extension UIBarButtonItem: UIPopoverPresentationControllerSourceItem {}
extension UIView: UIPopoverPresentationControllerSourceItem {}
open class UIViewController: UIResponder {
  public init(nibName: String?, bundle: Bundle?) {}; public required init?(coder: NSCoder) {}; public convenience override init() { self.init(nibName: nil, bundle: nil) }
  open var view: UIView! = UIView(); open var viewIfLoaded: UIView? { view }; open var isViewLoaded: Bool { true }; open func loadView() {}
  open func viewDidLoad() {}; open func viewWillAppear(_ a: Bool) {}; open func viewDidAppear(_ a: Bool) {}; open func viewWillDisappear(_ a: Bool) {}
  open func viewDidDisappear(_ a: Bool) {}; open func viewWillLayoutSubviews() {}; open func viewDidLayoutSubviews() {}; open func viewIsAppearing(_ a: Bool) {}
  open func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {}
  open func traitCollectionDidChange(_ previous: UITraitCollection?) {}; open func didReceiveMemoryWarning() {}
  open var title: String?; open var navigationItem: UINavigationItem { UINavigationItem() }; open var navigationController: UINavigationController? { nil }
  open var parent: UIViewController? { nil }; open var children: [UIViewController] { [] }; open var presentedViewController: UIViewController? { nil }
  open var presentingViewController: UIViewController? { nil }; open var isBeingPresented: Bool { false }; open var isBeingDismissed: Bool { false }
  open func addChild(_ c: UIViewController) {}; open func removeFromParent() {}; open func didMove(toParent p: UIViewController?) {}; open func willMove(toParent p: UIViewController?) {}
  open func present(_ vc: UIViewController, animated: Bool, completion: (() -> Void)? = nil) {}; open func dismiss(animated: Bool, completion: (() -> Void)? = nil) {}
  open var modalPresentationStyle: UIModalPresentationStyle = .automatic; open var modalTransitionStyle: UIModalTransitionStyle = .coverVertical; open var isModalInPresentation = false
  open var preferredContentSize: CGSize = .zero; open var popoverPresentationController: UIPopoverPresentationController? { nil }
  open var presentationController: UIPresentationController? { nil }; open var sheetPresentationController: UISheetPresentationController? { nil }
  open var transitionCoordinator: UIViewControllerTransitionCoordinator? { nil }; open var traitCollection: UITraitCollection { UITraitCollection() }
  open var overrideUserInterfaceStyle: UIUserInterfaceStyle = .unspecified; open var additionalSafeAreaInsets: UIEdgeInsets = .zero
  open var prefersStatusBarHidden: Bool { false }; open var prefersHomeIndicatorAutoHidden: Bool { false }; open var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { [] }
  open var prefersPointerLocked: Bool { false }; open var childForStatusBarHidden: UIViewController? { nil }; open var childForHomeIndicatorAutoHidden: UIViewController? { nil }
  open func setNeedsStatusBarAppearanceUpdate() {}; open func setNeedsUpdateOfHomeIndicatorAutoHidden() {}; open func setNeedsUpdateOfScreenEdgesDeferringSystemGestures() {}
  open func setNeedsUpdateOfPrefersPointerLocked() {}; open var definesPresentationContext = false; open var isEditing = false; open func setEditing(_ e: Bool, animated: Bool) {} }
open class UINavigationController: UIViewController {
  public convenience init(rootViewController: UIViewController) { self.init(nibName: nil, bundle: nil) }
  open var viewControllers: [UIViewController] = []; open var topViewController: UIViewController? { nil }; open var navigationBar: UINavigationBar { UINavigationBar() }
  open var isNavigationBarHidden = false; open func setNavigationBarHidden(_ h: Bool, animated: Bool) {}
  open func pushViewController(_ vc: UIViewController, animated: Bool) {}; @discardableResult open func popViewController(animated: Bool) -> UIViewController? { nil } }
open class UINavigationBar: UIView { open var prefersLargeTitles = false; open var tintColor_: UIColor? }
open class UIAlertAction: NSObject {
  public enum Style: Int { case `default`, cancel, destructive }
  public convenience init(title: String?, style: Style, handler: ((UIAlertAction) -> Void)? = nil) { self.init() }
  open var title: String? { nil }; open var style: Style { .default }; open var isEnabled = true }
open class UIAlertController: UIViewController {
  public enum Style: Int { case actionSheet, alert }
  public convenience init(title: String?, message: String?, preferredStyle: Style) { self.init(nibName: nil, bundle: nil) }
  open func addAction(_ a: UIAlertAction) {}; open var actions: [UIAlertAction] { [] }; open var preferredAction: UIAlertAction?
  open func addTextField(configurationHandler: ((UITextField) -> Void)? = nil) {}; open var textFields: [UITextField]? { nil }
  open var message: String?; open var preferredStyle: Style { .alert } }
public struct UIActivityType: Hashable { public let rawValue: String; public init(rawValue: String) { self.rawValue = rawValue }
  public static let print = UIActivityType(rawValue: "print"); public static let saveToCameraRoll = UIActivityType(rawValue: "save"); public static let assignToContact = UIActivityType(rawValue: "contact") }
open class UIActivity: NSObject { public typealias ActivityType = UIActivityType }
open class UIActivityViewController: UIViewController {
  public typealias CompletionWithItemsHandler = (UIActivity.ActivityType?, Bool, [Any]?, Error?) -> Void
  public convenience init(activityItems: [Any], applicationActivities: [UIActivity]?) { self.init(nibName: nil, bundle: nil) }
  open var completionWithItemsHandler: CompletionWithItemsHandler?; open var excludedActivityTypes: [UIActivity.ActivityType]? }
public protocol UIDocumentPickerDelegate: AnyObject {}
open class UIDocumentPickerViewController: UIViewController {
  public convenience init(forOpeningContentTypes types: [UTType], asCopy: Bool) { self.init(nibName: nil, bundle: nil) }
  public convenience init(forOpeningContentTypes types: [UTType]) { self.init(nibName: nil, bundle: nil) }
  public convenience init(forExporting urls: [URL], asCopy: Bool) { self.init(nibName: nil, bundle: nil) }
  public convenience init(forExporting urls: [URL]) { self.init(nibName: nil, bundle: nil) }
  open weak var delegate: UIDocumentPickerDelegate?; open var allowsMultipleSelection = false; open var shouldShowFileExtensions = false; open var directoryURL: URL? }
public protocol UIFontPickerViewControllerDelegate: AnyObject {}
open class UIFontPickerViewController: UIViewController {
  public class Configuration: NSObject { public var includeFaces = false; public var displayUsingSystemFont = false; public var filteredLanguagesPredicate: NSPredicate? }
  public convenience init(configuration: Configuration) { self.init(nibName: nil, bundle: nil) }
  open weak var delegate: UIFontPickerViewControllerDelegate?; open var selectedFontDescriptor: UIFontDescriptor? }

// MARK: Feedback, pasteboard
open class UIFeedbackGenerator: NSObject { open func prepare() {} }
open class UISelectionFeedbackGenerator: UIFeedbackGenerator { open func selectionChanged() {}; open func selectionChanged(at p: CGPoint) {} }
open class UIImpactFeedbackGenerator: UIFeedbackGenerator {
  public enum FeedbackStyle: Int { case light, medium, heavy, soft, rigid }
  public convenience init(style: FeedbackStyle) { self.init() }; public convenience init(style: FeedbackStyle, view: UIView) { self.init() }
  open func impactOccurred() {}; open func impactOccurred(intensity: CGFloat) {}; open func impactOccurred(at p: CGPoint) {}; open func impactOccurred(intensity: CGFloat, at p: CGPoint) {} }
open class UINotificationFeedbackGenerator: UIFeedbackGenerator {
  public enum FeedbackType: Int { case success, warning, error }
  open func notificationOccurred(_ t: FeedbackType) {}; open func notificationOccurred(_ t: FeedbackType, at p: CGPoint) {} }
open class UIPasteboard: NSObject {
  open class var general: UIPasteboard { UIPasteboard() }
  open var string: String?; open var strings: [String]?; open var image: UIImage?; open var images: [UIImage]?; open var url: URL?
  open var hasStrings: Bool { false }; open var hasImages: Bool { false }; open var hasURLs: Bool { false }; open var numberOfItems: Int { 0 }
  open var items: [[String: Any]] = []; open var itemProviders: [NSItemProvider] = []; open var types: [String] { [] }; open var changeCount: Int { 0 }
  open func setItemProviders(_ p: [NSItemProvider], localOnly: Bool, expirationDate: Date?) {}; open func setItems(_ i: [[String: Any]], options: [String: Any] = [:]) {}
  open func setData(_ d: Data, forPasteboardType t: String) {}; open func data(forPasteboardType t: String) -> Data? { nil }
  open func contains(pasteboardTypes t: [String]) -> Bool { false }; open func setValue(_ v: Any, forPasteboardType t: String) {}
  public static let changedNotification = Notification.Name("UIPasteboardChangedNotification") }

// MARK: Lists
public struct UIListContentConfiguration {
  public struct TextProperties { public var font = UIFont.systemFont(ofSize: 17); public var color = UIColor.label; public var numberOfLines = 1
    public var alignment: Int = 0; public var lineBreakMode: NSLineBreakMode = .byTruncatingTail; public var adjustsFontSizeToFitWidth = false }
  public struct ImageProperties { public var tintColor: UIColor?; public var maximumSize: CGSize = .zero; public var reservedLayoutSize: CGSize = .zero
    public var cornerRadius: CGFloat = 0; public var preferredSymbolConfiguration: UIImage.SymbolConfiguration? }
  public static func cell() -> UIListContentConfiguration { UIListContentConfiguration() }; public static func subtitleCell() -> UIListContentConfiguration { UIListContentConfiguration() }
  public static func valueCell() -> UIListContentConfiguration { UIListContentConfiguration() }
  public var text: String?; public var secondaryText: String?; public var attributedText: NSAttributedString?; public var image: UIImage?
  public var textProperties = TextProperties(); public var secondaryTextProperties = TextProperties(); public var imageProperties = ImageProperties()
  public var directionalLayoutMargins: NSDirectionalEdgeInsets = .zero; public var imageToTextPadding: CGFloat = 0; public var textToSecondaryTextVerticalPadding: CGFloat = 0 }
extension UIListContentConfiguration: UIContentConfiguration {}
public protocol UIContentConfiguration {}
public struct UIDropOperationProposalIntent {}
open class UITableViewCell: UIView {
  public enum CellStyle: Int { case `default`, value1, value2, subtitle }
  public enum SelectionStyle: Int { case none, blue, gray, `default` }
  public enum AccessoryType: Int { case none, disclosureIndicator, detailDisclosureButton, checkmark, detailButton }
  public enum EditingStyle: Int { case none, delete, insert }
  public init(style: CellStyle, reuseIdentifier: String?) { super.init(frame: .zero) }; public override init(frame: CGRect) { super.init(frame: frame) }
  public required init?(coder: NSCoder) { super.init(coder: coder) }
  open var contentView: UIView { UIView() }; open var textLabel: UILabel? { nil }; open var detailTextLabel: UILabel? { nil }; open var imageView: UIImageView? { nil }
  open var accessoryType: AccessoryType = .none; open var accessoryView: UIView?; open var editingAccessoryType: AccessoryType = .none; open var selectionStyle: SelectionStyle = .default
  open var backgroundView: UIView?; open var selectedBackgroundView: UIView?; open var isSelected = false; open var isHighlighted = false; open var isEditing = false
  open var indentationLevel = 0; open var indentationWidth: CGFloat = 10; open var separatorInset: UIEdgeInsets = .zero; open var showsReorderControl = false
  open var shouldIndentWhileEditing = true; open var reuseIdentifier: String? { nil }; open var focusStyle: Int = 0
  open var contentConfiguration: UIContentConfiguration?; open var backgroundConfiguration: UIBackgroundConfiguration?; open var automaticallyUpdatesContentConfiguration = true
  open func defaultContentConfiguration() -> UIListContentConfiguration { UIListContentConfiguration() }
  open func setSelected(_ s: Bool, animated: Bool) {}; open func setHighlighted(_ h: Bool, animated: Bool) {}; open func prepareForReuse() {}
  open func setNeedsUpdateConfiguration() {} }
public protocol UITableViewDataSource: AnyObject {}
public protocol UITableViewDelegate: UIScrollViewDelegate {}
public protocol UITableViewDragDelegate: AnyObject {}
public protocol UITableViewDropDelegate: AnyObject {}
public protocol UITableViewDropItem: AnyObject { var dragItem: UIDragItem { get }; var sourceIndexPath: IndexPath? { get }; var previewSize: CGSize { get } }
public protocol UITableViewDropPlaceholderContext: AnyObject {}
public enum UIViewAnimatingPosition: Int { case end, start, current }
public protocol UIDragAnimating: AnyObject { func addAnimations(_ a: @escaping () -> Void); func addCompletion(_ c: @escaping (UIViewAnimatingPosition) -> Void) }
public class UITableViewDropProposal: UIDropProposal {
  public enum Intent: Int { case unspecified, insertAtDestinationIndexPath, insertIntoDestinationIndexPath, automatic }
  public convenience init(operation: UIDropOperation, intent: Intent) { self.init(operation: operation) }; public var intent: Intent { .unspecified } }
public protocol UITableViewDropCoordinator: AnyObject {
  var items: [UITableViewDropItem] { get }; var destinationIndexPath: IndexPath? { get }; var proposal: UITableViewDropProposal { get }; var session: UIDropSession { get }
  @discardableResult func drop(_ item: UIDragItem, toRowAt indexPath: IndexPath) -> UIDragAnimating }
public class UIContextualAction: NSObject {
  public enum Style: Int { case normal, destructive }
  public typealias Handler = (UIContextualAction, UIView, @escaping (Bool) -> Void) -> Void
  public convenience init(style: Style, title: String?, handler: @escaping Handler) { self.init() }
  public var title: String?; public var backgroundColor: UIColor!; public var image: UIImage?; public var style: Style { .normal } }
public class UISwipeActionsConfiguration: NSObject { public convenience init(actions: [UIContextualAction]) { self.init() }; public var performsFirstActionWithFullSwipe = true }
open class UITableView: UIScrollView {
  public enum Style: Int { case plain, grouped, insetGrouped }
  public enum RowAnimation: Int { case fade, right, left, top, bottom, none, middle, automatic = 100 }
  public enum ScrollPosition: Int { case none, top, middle, bottom }
  public enum SeparatorStyle: Int { case none, singleLine, singleLineEtched }
  public static let automaticDimension: CGFloat = -1
  public convenience init(frame: CGRect, style: Style) { self.init(frame: frame) }
  open func footerView(forSection section: Int) -> UITableViewHeaderFooterView? { nil }
  open weak var dataSource: UITableViewDataSource?; open weak var dragDelegate: UITableViewDragDelegate?; open weak var dropDelegate: UITableViewDropDelegate?
  open var dragInteractionEnabled = false; open var hasActiveDrag: Bool { false }; open var hasActiveDrop: Bool { false }
  open var style: Style { .plain }; open var rowHeight: CGFloat = 44; open var estimatedRowHeight: CGFloat = 44; open var sectionHeaderHeight: CGFloat = 0; open var sectionFooterHeight: CGFloat = 0
  open var sectionHeaderTopPadding: CGFloat = 0; open var separatorStyle: SeparatorStyle = .singleLine; open var separatorColor: UIColor?; open var separatorInset: UIEdgeInsets = .zero
  open func rect(forSection s: Int) -> CGRect { .zero }; open func rectForHeader(inSection s: Int) -> CGRect { .zero }
  open var backgroundView: UIView?; open var tableHeaderView: UIView?; open var tableFooterView: UIView?; open var allowsSelection = true; open var allowsMultipleSelection = false
  open var allowsSelectionDuringEditing = false; open var allowsMultipleSelectionDuringEditing = false; open var remembersLastFocusedIndexPath = false
  open var isEditingTable: Bool { false }; open var cellLayoutMarginsFollowReadableWidth = false
  open func register(_ c: AnyClass?, forCellReuseIdentifier id: String) {}
  open func register(_ c: AnyClass?, forHeaderFooterViewReuseIdentifier id: String) {}; open var estimatedSectionHeaderHeight: CGFloat = 0
  open func dequeueReusableHeaderFooterView(withIdentifier id: String) -> UITableViewHeaderFooterView? { nil }
  open func dequeueReusableCell(withIdentifier id: String) -> UITableViewCell? { nil }
  open func dequeueReusableCell(withIdentifier id: String, for indexPath: IndexPath) -> UITableViewCell { UITableViewCell() }
  open func reloadData() {}; open func reloadRows(at p: [IndexPath], with a: RowAnimation) {}; open func reconfigureRows(at p: [IndexPath]) {}
  open func reloadSections(_ s: IndexSet, with a: RowAnimation) {}
  open func insertRows(at p: [IndexPath], with a: RowAnimation) {}; open func deleteRows(at p: [IndexPath], with a: RowAnimation) {}
  open func moveRow(at a: IndexPath, to b: IndexPath) {}; open func beginUpdates() {}; open func endUpdates() {}
  open func performBatchUpdates(_ u: (() -> Void)?, completion: ((Bool) -> Void)? = nil) {}
  open func selectRow(at p: IndexPath?, animated: Bool, scrollPosition: ScrollPosition) {}; open func deselectRow(at p: IndexPath, animated: Bool) {}
  open var indexPathForSelectedRow: IndexPath? { nil }; open var indexPathsForSelectedRows: [IndexPath]? { nil }; open var indexPathsForVisibleRows: [IndexPath]? { nil }
  open var visibleCells: [UITableViewCell] { [] }; open func cellForRow(at p: IndexPath) -> UITableViewCell? { nil }; open func indexPath(for c: UITableViewCell) -> IndexPath? { nil }
  open func indexPathForRow(at p: CGPoint) -> IndexPath? { nil }; open func rectForRow(at p: IndexPath) -> CGRect { .zero }
  open func numberOfRows(inSection s: Int) -> Int { 0 }; open var numberOfSections: Int { 1 }
  open func scrollToRow(at p: IndexPath, at pos: ScrollPosition, animated: Bool) {} }
open class UITableViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
  public init(style: UITableView.Style) { super.init(nibName: nil, bundle: nil) }
  public required init?(coder: NSCoder) { super.init(coder: coder) }
  open var tableView: UITableView! = UITableView(frame: .zero, style: .plain)
  open func numberOfSections(in t: UITableView) -> Int { 1 }
  open func tableView(_ t: UITableView, numberOfRowsInSection s: Int) -> Int { 0 }
  open func tableView(_ t: UITableView, cellForRowAt p: IndexPath) -> UITableViewCell { UITableViewCell() }
  open func tableView(_ t: UITableView, titleForHeaderInSection s: Int) -> String? { nil }
  open func tableView(_ t: UITableView, titleForFooterInSection s: Int) -> String? { nil }
  open func tableView(_ t: UITableView, didSelectRowAt p: IndexPath) {}
  open func tableView(_ t: UITableView, trailingSwipeActionsConfigurationForRowAt p: IndexPath) -> UISwipeActionsConfiguration? { nil } }
public protocol UICollectionViewDataSource: AnyObject {}
public protocol UICollectionViewDelegate: UIScrollViewDelegate {}
public protocol UICollectionViewDelegateFlowLayout: UICollectionViewDelegate {}
public protocol UICollectionViewDragDelegate: AnyObject {}
public protocol UICollectionViewDropDelegate: AnyObject {}
open class UICollectionReusableView: UIView { open func prepareForReuse() {}; open var reuseIdentifier: String? { nil } }
open class UICollectionViewCell: UICollectionReusableView {
  open var contentView: UIView { UIView() }; open var isSelected = false; open var isHighlighted = false; open var backgroundView: UIView?; open var selectedBackgroundView: UIView?
  open var contentConfiguration: UIContentConfiguration?; open var backgroundConfiguration: UIBackgroundConfiguration?; open func setNeedsUpdateConfiguration() {} }
open class UICollectionViewLayout: NSObject { open func invalidateLayout() {}; open var collectionView: UICollectionView? { nil }
  open var collectionViewContentSize: CGSize { .zero } }
open class UICollectionViewFlowLayout: UICollectionViewLayout {
  public enum ScrollDirection: Int { case vertical, horizontal }
  public static let automaticSize = CGSize(width: Double.greatestFiniteMagnitude, height: Double.greatestFiniteMagnitude)
  open var itemSize = CGSize(width: 50, height: 50); open var estimatedItemSize: CGSize = .zero; open var minimumLineSpacing: CGFloat = 10; open var minimumInteritemSpacing: CGFloat = 10
  open var sectionInset: UIEdgeInsets = .zero; open var scrollDirection: ScrollDirection = .vertical; open var headerReferenceSize: CGSize = .zero; open var footerReferenceSize: CGSize = .zero
  open var sectionInsetReference: Int = 0 }
open class UICollectionView: UIScrollView {
  public struct ScrollPosition: OptionSet { public let rawValue: UInt; public init(rawValue: UInt) { self.rawValue = rawValue }
    public static let top = ScrollPosition(rawValue: 1); public static let centeredVertically = ScrollPosition(rawValue: 2); public static let bottom = ScrollPosition(rawValue: 4)
    public static let left = ScrollPosition(rawValue: 8); public static let centeredHorizontally = ScrollPosition(rawValue: 16); public static let right = ScrollPosition(rawValue: 32) }
  public convenience init(frame: CGRect, collectionViewLayout: UICollectionViewLayout) { self.init(frame: frame) }
  open weak var dataSource: UICollectionViewDataSource?; open weak var dragDelegate: UICollectionViewDragDelegate?; open weak var dropDelegate: UICollectionViewDropDelegate?
  open var collectionViewLayout: UICollectionViewLayout = UICollectionViewFlowLayout(); open var allowsSelection = true; open var allowsMultipleSelection = false
  open var allowsMultipleSelectionDuringEditing = false; open var isEditing = false; open var dragInteractionEnabled = false; open var backgroundView: UIView?
  open func register(_ c: AnyClass?, forCellWithReuseIdentifier id: String) {}
  open func dequeueReusableCell(withReuseIdentifier id: String, for p: IndexPath) -> UICollectionViewCell { UICollectionViewCell() }
  open func reloadData() {}; open func reloadItems(at p: [IndexPath]) {}; open func reconfigureItems(at p: [IndexPath]) {}; open func reloadSections(_ s: IndexSet) {}
  open func insertItems(at p: [IndexPath]) {}; open func deleteItems(at p: [IndexPath]) {}; open func moveItem(at a: IndexPath, to b: IndexPath) {}
  open func performBatchUpdates(_ u: (() -> Void)?, completion: ((Bool) -> Void)? = nil) {}
  open var indexPathsForSelectedItems: [IndexPath]? { nil }; open var indexPathsForVisibleItems: [IndexPath] { [] }; open var visibleCells: [UICollectionViewCell] { [] }
  open func selectItem(at p: IndexPath?, animated: Bool, scrollPosition: ScrollPosition) {}; open func deselectItem(at p: IndexPath, animated: Bool) {}
  open func cellForItem(at p: IndexPath) -> UICollectionViewCell? { nil }; open func indexPath(for c: UICollectionViewCell) -> IndexPath? { nil }
  open func indexPathForItem(at p: CGPoint) -> IndexPath? { nil }; open func numberOfItems(inSection s: Int) -> Int { 0 }; open var numberOfSections: Int { 1 }
  open func scrollToItem(at p: IndexPath, at pos: ScrollPosition, animated: Bool) {}; open func layoutAttributesForItem(at p: IndexPath) -> UICollectionViewLayoutAttributes? { nil } }
open class UICollectionViewLayoutAttributes: NSObject { open var frame: CGRect = .zero; open var center: CGPoint = .zero; open var size: CGSize = .zero }
extension IndexPath { public init(row: Int, section: Int) { self.init(indexes: [section, row]) }; public init(item: Int, section: Int) { self.init(indexes: [section, item]) }
  public var row: Int { self[1] }; public var item: Int { self[1] }; public var section: Int { self[0] } }

extension URL {
  public func startAccessingSecurityScopedResource() -> Bool { true }
  public func stopAccessingSecurityScopedResource() {} }

open class UITableViewHeaderFooterView: UIView {
  public init(reuseIdentifier: String?) { super.init(frame: .zero) }; public required init?(coder: NSCoder) { super.init(coder: coder) }
  open var textLabel: UILabel? { nil }; open var contentView: UIView { UIView() }; open var backgroundConfiguration: UIBackgroundConfiguration?
}
