// Type-checking stub of the subset of CoreText used by the app. Not runnable.
@_exported import CoreGraphics
import Foundation
public typealias CFArray = NSArray
public typealias CFError = NSError
public final class CTFont {}
public final class CTFontDescriptor {}
public enum CTFontManagerScope: UInt32 { case none = 0, process = 1, persistent = 2, session = 3 }
@discardableResult
public func CTFontManagerRegisterFontsForURL(_ url: CFURL, _ scope: CTFontManagerScope,
                                             _ error: UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Bool { false }
@discardableResult
public func CTFontManagerUnregisterFontsForURL(_ url: CFURL, _ scope: CTFontManagerScope,
                                               _ error: UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Bool { false }
public func CTFontManagerCreateFontDescriptorsFromURL(_ url: CFURL) -> CFArray? { nil }
public func CTFontDescriptorCopyAttribute(_ d: CTFontDescriptor, _ attribute: CFString) -> CFTypeRef? { nil }
public func CTFontCreateWithName(_ name: CFString, _ size: CGFloat, _ matrix: UnsafePointer<CGAffineTransform>?) -> CTFont { CTFont() }
public func CTFontCopyName(_ font: CTFont, _ key: CFString) -> CFString? { nil }
public let kCTFontNameAttribute: CFString = "NSFontNameAttribute"
public let kCTFontStyleNameKey: CFString = "kCTFontStyleNameKey"
