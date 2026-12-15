// Type-checking stub of the subset of os used by the app. Not runnable.
import Foundation
public func os_proc_available_memory() -> Int { 0 }
public struct Logger { public init(subsystem: String, category: String) {}; public init() {}
  public func debug(_ s: String) {}; public func info(_ s: String) {}; public func error(_ s: String) {}; public func notice(_ s: String) {} }
