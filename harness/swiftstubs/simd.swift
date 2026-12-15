// Type-checking stub of the subset of simd used by the app. Not runnable.
import Foundation
public func simd_length<V: SIMD>(_ v: V) -> V.Scalar where V.Scalar: BinaryFloatingPoint { 0 }
public func simd_length_squared<V: SIMD>(_ v: V) -> V.Scalar where V.Scalar: BinaryFloatingPoint { 0 }
public func simd_distance<V: SIMD>(_ a: V, _ b: V) -> V.Scalar where V.Scalar: BinaryFloatingPoint { 0 }
public func simd_distance_squared<V: SIMD>(_ a: V, _ b: V) -> V.Scalar where V.Scalar: BinaryFloatingPoint { 0 }
public func simd_dot<V: SIMD>(_ a: V, _ b: V) -> V.Scalar where V.Scalar: BinaryFloatingPoint { 0 }
public func simd_normalize<V: SIMD>(_ v: V) -> V where V.Scalar: BinaryFloatingPoint { v }
public func simd_mix<V: SIMD>(_ a: V, _ b: V, _ t: V) -> V where V.Scalar: BinaryFloatingPoint { a }
public func simd_clamp<V: SIMD>(_ v: V, _ lo: V, _ hi: V) -> V where V.Scalar: BinaryFloatingPoint { v }
public func simd_cross(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> { a }
public func length<V: SIMD>(_ v: V) -> V.Scalar where V.Scalar: BinaryFloatingPoint { 0 }
public func length_squared<V: SIMD>(_ v: V) -> V.Scalar where V.Scalar: BinaryFloatingPoint { 0 }
public func distance<V: SIMD>(_ a: V, _ b: V) -> V.Scalar where V.Scalar: BinaryFloatingPoint { 0 }
public func distance_squared<V: SIMD>(_ a: V, _ b: V) -> V.Scalar where V.Scalar: BinaryFloatingPoint { 0 }
public func dot<V: SIMD>(_ a: V, _ b: V) -> V.Scalar where V.Scalar: BinaryFloatingPoint { 0 }
public func normalize<V: SIMD>(_ v: V) -> V where V.Scalar: BinaryFloatingPoint { v }
public func cross(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> { a }
public func mix<V: SIMD>(_ a: V, _ b: V, t: V.Scalar) -> V where V.Scalar: BinaryFloatingPoint { a }
public func mix<V: SIMD>(_ a: V, _ b: V, t: V) -> V where V.Scalar: BinaryFloatingPoint { a }
public func mix(_ a: Float, _ b: Float, t: Float) -> Float { a }
public func mix(_ a: Double, _ b: Double, t: Double) -> Double { a }
public func clamp<V: SIMD>(_ v: V, min lo: V.Scalar, max hi: V.Scalar) -> V where V.Scalar: BinaryFloatingPoint { v }
public func clamp<V: SIMD>(_ v: V, min lo: V, max hi: V) -> V where V.Scalar: BinaryFloatingPoint { v }
public func abs<V: SIMD>(_ v: V) -> V where V.Scalar: BinaryFloatingPoint { v }
public func floor<V: SIMD>(_ v: V) -> V where V.Scalar: BinaryFloatingPoint { v }
public func ceil<V: SIMD>(_ v: V) -> V where V.Scalar: BinaryFloatingPoint { v }
public func round<V: SIMD>(_ v: V) -> V where V.Scalar: BinaryFloatingPoint { v }
public func reduce_add<V: SIMD>(_ v: V) -> V.Scalar where V.Scalar: BinaryFloatingPoint { 0 }
public func reduce_max<V: SIMD>(_ v: V) -> V.Scalar where V.Scalar: BinaryFloatingPoint { 0 }
public func reduce_min<V: SIMD>(_ v: V) -> V.Scalar where V.Scalar: BinaryFloatingPoint { 0 }
public typealias simd_float2 = SIMD2<Float>; public typealias simd_float3 = SIMD3<Float>; public typealias simd_float4 = SIMD4<Float>
public struct simd_float3x3 { public var columns: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>); public init() { columns = (.zero, .zero, .zero) }
  public init(_ c0: SIMD3<Float>, _ c1: SIMD3<Float>, _ c2: SIMD3<Float>) { columns = (c0, c1, c2) }
  public init(diagonal: SIMD3<Float>) { columns = (.zero, .zero, .zero) }; public init(rows: [SIMD3<Float>]) { columns = (.zero, .zero, .zero) }
  public var inverse: simd_float3x3 { self }; public var transpose: simd_float3x3 { self }
  public static func * (a: simd_float3x3, b: SIMD3<Float>) -> SIMD3<Float> { b }; public static func * (a: simd_float3x3, b: simd_float3x3) -> simd_float3x3 { a } }
