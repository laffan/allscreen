// Type-checking stub of the subset of UniformTypeIdentifiers used by the app. Not runnable.
import Foundation
public struct UTType: Hashable, Sendable {
  public let identifier: String
  public init?(_ identifier: String) { self.identifier = identifier }
  public init?(filenameExtension: String) { identifier = filenameExtension }
  public init?(filenameExtension: String, conformingTo: UTType) { identifier = filenameExtension }
  public init(exportedAs identifier: String) { self.identifier = identifier }
  public init(importedAs identifier: String) { self.identifier = identifier }
  public var preferredFilenameExtension: String? { nil }; public var localizedDescription: String? { nil }
  public func conforms(to t: UTType) -> Bool { false }
  public static let png = UTType("public.png")!; public static let jpeg = UTType("public.jpeg")!; public static let image = UTType("public.image")!
  public static let data = UTType("public.data")!; public static let content = UTType("public.content")!; public static let item = UTType("public.item")!
  public static let font = UTType("public.font")!; public static let truetypeFont = UTType("public.truetype-ttf-font")!
  public static let openTypeFont = UTType("public.opentype-font")!; public static let json = UTType("public.json")!
  public static let folder = UTType("public.folder")!; public static let pdf = UTType("com.adobe.pdf")!; public static let tiff = UTType("public.tiff")!
  public static let heic = UTType("public.heic")!; public static let zip = UTType("public.zip-archive")!; public static let plainText = UTType("public.plain-text")! }
extension URL { public var contentTypeStub: UTType? { nil } }
