// Type-checking stub of the subset of QuartzCore used by the app. Not runnable.
@_exported import CoreGraphics
@_exported import Metal
public typealias CFTimeInterval = Double
public func CACurrentMediaTime() -> CFTimeInterval { 0 }
public protocol CAMetalDrawable: MTLDrawable {}
public struct CATransform3D { public init() {} }
public let CATransform3DIdentity = CATransform3D()
public struct CACornerMask: OptionSet { public let rawValue: UInt; public init(rawValue: UInt) { self.rawValue = rawValue }
  public static let layerMinXMinYCorner = CACornerMask(rawValue: 1); public static let layerMaxXMinYCorner = CACornerMask(rawValue: 2)
  public static let layerMinXMaxYCorner = CACornerMask(rawValue: 4); public static let layerMaxXMaxYCorner = CACornerMask(rawValue: 8) }
public struct CALayerCornerCurve: Hashable { public let rawValue: String; public init(rawValue: String) { self.rawValue = rawValue }
  public static let circular = CALayerCornerCurve(rawValue: "circular"); public static let continuous = CALayerCornerCurve(rawValue: "continuous") }
public struct CALayerContentsFilter: Hashable { public let rawValue: String; public init(rawValue: String) { self.rawValue = rawValue }
  public static let nearest = CALayerContentsFilter(rawValue: "nearest"); public static let linear = CALayerContentsFilter(rawValue: "linear"); public static let trilinear = CALayerContentsFilter(rawValue: "trilinear") }
public struct CALayerContentsGravity: Hashable { public let rawValue: String; public init(rawValue: String) { self.rawValue = rawValue }
  public static let center = CALayerContentsGravity(rawValue: "center"); public static let resize = CALayerContentsGravity(rawValue: "resize")
  public static let resizeAspect = CALayerContentsGravity(rawValue: "resizeAspect"); public static let resizeAspectFill = CALayerContentsGravity(rawValue: "resizeAspectFill") }
public struct CAShapeLayerLineCap: Hashable { public let rawValue: String; public init(rawValue: String) { self.rawValue = rawValue }
  public static let butt = CAShapeLayerLineCap(rawValue: "butt"); public static let round = CAShapeLayerLineCap(rawValue: "round"); public static let square = CAShapeLayerLineCap(rawValue: "square") }
public struct CAShapeLayerLineJoin: Hashable { public let rawValue: String; public init(rawValue: String) { self.rawValue = rawValue }
  public static let miter = CAShapeLayerLineJoin(rawValue: "miter"); public static let round = CAShapeLayerLineJoin(rawValue: "round"); public static let bevel = CAShapeLayerLineJoin(rawValue: "bevel") }
public struct CAShapeLayerFillRule: Hashable { public let rawValue: String; public init(rawValue: String) { self.rawValue = rawValue }
  public static let nonZero = CAShapeLayerFillRule(rawValue: "non-zero"); public static let evenOdd = CAShapeLayerFillRule(rawValue: "even-odd") }
public struct CAGradientLayerType: Hashable { public let rawValue: String; public init(rawValue: String) { self.rawValue = rawValue }
  public static let axial = CAGradientLayerType(rawValue: "axial"); public static let radial = CAGradientLayerType(rawValue: "radial"); public static let conic = CAGradientLayerType(rawValue: "conic") }
public struct CAMediaTimingFunctionName: Hashable { public let rawValue: String; public init(rawValue: String) { self.rawValue = rawValue }
  public static let linear = CAMediaTimingFunctionName(rawValue: "linear"); public static let easeIn = CAMediaTimingFunctionName(rawValue: "easeIn")
  public static let easeOut = CAMediaTimingFunctionName(rawValue: "easeOut"); public static let easeInEaseOut = CAMediaTimingFunctionName(rawValue: "easeInEaseOut") }
public class CAMediaTimingFunction: NSObject { public init(name: CAMediaTimingFunctionName) {} }
public struct CAMediaTimingFillMode: Hashable { public let rawValue: String; public init(rawValue: String) { self.rawValue = rawValue }
  public static let forwards = CAMediaTimingFillMode(rawValue: "forwards"); public static let backwards = CAMediaTimingFillMode(rawValue: "backwards"); public static let both = CAMediaTimingFillMode(rawValue: "both") }
public struct CAAnimationCalculationMode: Hashable { public let rawValue: String; public init(rawValue: String) { self.rawValue = rawValue }
  public static let linear = CAAnimationCalculationMode(rawValue: "linear"); public static let discrete = CAAnimationCalculationMode(rawValue: "discrete"); public static let paced = CAAnimationCalculationMode(rawValue: "paced") }
open class CAAnimation: NSObject {
  public var duration: Double = 0; public var repeatCount: Float = 0; public var autoreverses = false; public var beginTime: Double = 0
  public var timingFunction: CAMediaTimingFunction?; public var isRemovedOnCompletion = true; public var fillMode: CAMediaTimingFillMode = .forwards
  public var speed: Float = 1; public var timeOffset: Double = 0 }
open class CAPropertyAnimation: CAAnimation { public convenience init(keyPath: String?) { self.init() }; public var keyPath: String?; public var isAdditive = false }
open class CABasicAnimation: CAPropertyAnimation { public var fromValue: Any?; public var toValue: Any?; public var byValue: Any? }
open class CAKeyframeAnimation: CAPropertyAnimation { public var values: [Any]?; public var keyTimes: [NSNumber]?; public var calculationMode: CAAnimationCalculationMode = .linear
  public var timingFunctions: [CAMediaTimingFunction]? }
open class CAAnimationGroup: CAAnimation { public var animations: [CAAnimation]? }
open class CALayer: NSObject {
  public override init() {}; public init(layer: Any) {}
  public var frame: CGRect = .zero; public var bounds: CGRect = .zero; public var position: CGPoint = .zero; public var anchorPoint = CGPoint(x: 0.5, y: 0.5)
  public var zPosition: CGFloat = 0; public var transform = CATransform3DIdentity
  public func affineTransform() -> CGAffineTransform { .identity }; public func setAffineTransform(_ t: CGAffineTransform) {}
  public var cornerRadius: CGFloat = 0; public var cornerCurve: CALayerCornerCurve = .circular; public var maskedCorners: CACornerMask = []
  public var borderWidth: CGFloat = 0; public var borderColor: CGColor?; public var backgroundColor: CGColor?
  public var shadowColor: CGColor?; public var shadowOpacity: Float = 0; public var shadowRadius: CGFloat = 3; public var shadowOffset: CGSize = .zero; public var shadowPath: CGPath?
  public var masksToBounds = false; public var opacity: Float = 1; public var isHidden = false; public var isOpaque = false
  public var contents: Any?; public var contentsScale: CGFloat = 1; public var contentsGravity: CALayerContentsGravity = .resize; public var contentsRect: CGRect = .zero
  public var magnificationFilter: CALayerContentsFilter = .linear; public var minificationFilter: CALayerContentsFilter = .linear
  public var mask: CALayer?; public var sublayers: [CALayer]?; public var superlayer: CALayer? { nil }; public var name: String?
  public var compositingFilter: Any?; public var allowsGroupOpacity = true; public var shouldRasterize = false; public var rasterizationScale: CGFloat = 1
  public var needsDisplayOnBoundsChange = false; public var actions: [String: Any]?; public var drawsAsynchronously = false; public var allowsEdgeAntialiasing = false
  public func addSublayer(_ l: CALayer) {}; public func insertSublayer(_ l: CALayer, at i: UInt32) {}; public func insertSublayer(_ l: CALayer, below s: CALayer?) {}
  public func insertSublayer(_ l: CALayer, above s: CALayer?) {}; public func removeFromSuperlayer() {}
  public func setNeedsDisplay() {}; public func setNeedsLayout() {}; public func layoutIfNeeded() {}; public func display() {}; open func draw(in ctx: CGContext) {}
  public func add(_ a: CAAnimation, forKey key: String?) {}; public func removeAnimation(forKey key: String) {}; public func removeAllAnimations() {}
  public func animation(forKey key: String) -> CAAnimation? { nil }; public var animationKeys: [String]? { nil }
  public func presentation() -> Self? { nil }; public func convert(_ p: CGPoint, to l: CALayer?) -> CGPoint { p }; public func convert(_ r: CGRect, to l: CALayer?) -> CGRect { r }
  public func render(in ctx: CGContext) {} }
open class CAShapeLayer: CALayer {
  public var path: CGPath?; public var fillColor: CGColor?; public var strokeColor: CGColor?; public var lineWidth: CGFloat = 1
  public var lineDashPattern: [NSNumber]?; public var lineDashPhase: CGFloat = 0; public var lineCap: CAShapeLayerLineCap = .butt; public var lineJoin: CAShapeLayerLineJoin = .miter
  public var fillRule: CAShapeLayerFillRule = .nonZero; public var strokeStart: CGFloat = 0; public var strokeEnd: CGFloat = 1; public var miterLimit: CGFloat = 10 }
open class CAGradientLayer: CALayer { public var colors: [Any]?; public var locations: [NSNumber]?; public var startPoint = CGPoint.zero; public var endPoint = CGPoint.zero
  public var type: CAGradientLayerType = .axial }
open class CATextLayer: CALayer { public var string: Any?; public var fontSize: CGFloat = 12; public var foregroundColor: CGColor? }
open class CAMetalLayer: CALayer { public var device: MTLDevice?; public var pixelFormat: MTLPixelFormat = .bgra8Unorm; public var drawableSize: CGSize = .zero
  public var framebufferOnly = true; public var maximumDrawableCount = 3; public func nextDrawable() -> CAMetalDrawable? { nil } }
open class CATransaction: NSObject {
  public class func begin() {}; public class func commit() {}; public class func flush() {}
  public class func setDisableActions(_ b: Bool) {}; public class func disableActions() -> Bool { false }
  public class func setAnimationDuration(_ d: Double) {}; public class func animationDuration() -> Double { 0 }
  public class func setCompletionBlock(_ b: (() -> Void)?) {}; public class func setAnimationTimingFunction(_ f: CAMediaTimingFunction?) {} }
public class CADisplayLink: NSObject { public init(target: Any, selector: Selector) {}; public func add(to r: RunLoop, forMode m: RunLoop.Mode) {}; public func invalidate() {}
  public var isPaused = false; public var timestamp: Double { 0 }; public var targetTimestamp: Double { 0 }; public var duration: Double { 0 } }
