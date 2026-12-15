// Type-checking stub of the subset of Compression used by the app. Not runnable.
import Foundation
public enum Algorithm: Int { case lz4, zlib, lzma, lzfse }
public enum FilterOperation: Int { case compress, decompress }
public class OutputFilter {
  public init(_ op: FilterOperation, using algorithm: Algorithm, bufferCapacity: Int = 65536, writingTo: @escaping (Data?) throws -> Void) throws {}
  public func write<D: DataProtocol>(_ data: D?) throws {}; public func finalize() throws {} }
public class InputFilter<D: DataProtocol> {
  public init(_ op: FilterOperation, using algorithm: Algorithm, bufferCapacity: Int = 65536, readingFrom: @escaping (Int) throws -> D?) throws {}
  public func readData(ofLength n: Int) throws -> Data? { nil } }
extension NSData {
  public enum CompressionAlgorithm: Int { case lzfse, lz4, lzma, zlib }
  public func compressed(using a: CompressionAlgorithm) throws -> NSData { self }
  public func decompressed(using a: CompressionAlgorithm) throws -> NSData { self } }
