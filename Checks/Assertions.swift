// Minimal assertion runner for Macs with Command Line Tools but no XCTest.
// The same test method bodies are used; no audio capture is started.
import Foundation

class CheckCase {}
enum CheckFailure: Error { case missingValue }
enum CheckLog {
    private static let lock = NSLock()
    private static var failures: [String] = []
    static var count: Int { lock.withLock { failures.count } }
    static func fail(_ message: String, file: StaticString = #filePath, line: UInt = #line) {
        lock.withLock { failures.append("\(file):\(line): \(message)") }
        print("FAIL \(file):\(line): \(message)")
    }
}
func expectTrue(_ value: @autoclosure () -> Bool, _ message: @autoclosure () -> String = "Expected true",
                file: StaticString = #filePath, line: UInt = #line) {
    if !value() { CheckLog.fail(message(), file: file, line: line) }
}
func expectFalse(_ value: @autoclosure () -> Bool, _ message: @autoclosure () -> String = "Expected false",
                 file: StaticString = #filePath, line: UInt = #line) {
    if value() { CheckLog.fail(message(), file: file, line: line) }
}
func expectEqual<T: Equatable>(_ lhs: @autoclosure () -> T, _ rhs: @autoclosure () -> T,
               _ message: @autoclosure () -> String = "Values differ",
               file: StaticString = #filePath, line: UInt = #line) {
    let a = lhs(), b = rhs()
    if a != b { CheckLog.fail("\(message()): \(a) != \(b)", file: file, line: line) }
}
func expectEqual<T: BinaryFloatingPoint>(_ lhs: @autoclosure () -> T, _ rhs: @autoclosure () -> T,
               accuracy: T, _ message: @autoclosure () -> String = "Outside tolerance",
               file: StaticString = #filePath, line: UInt = #line) {
    let a = lhs(), b = rhs()
    if !a.isFinite || !b.isFinite || abs(a - b) > accuracy {
        CheckLog.fail("\(message()): \(a) != \(b)", file: file, line: line)
    }
}
func expectNotEqual<T: Equatable>(_ lhs: @autoclosure () -> T, _ rhs: @autoclosure () -> T,
               _ message: @autoclosure () -> String = "Expected distinct values",
               file: StaticString = #filePath, line: UInt = #line) {
    if lhs() == rhs() { CheckLog.fail(message(), file: file, line: line) }
}
func expectLessThan<T: Comparable>(_ lhs: @autoclosure () -> T, _ rhs: @autoclosure () -> T,
               _ message: @autoclosure () -> String = "Expected smaller value",
               file: StaticString = #filePath, line: UInt = #line) {
    if !(lhs() < rhs()) { CheckLog.fail(message(), file: file, line: line) }
}
func expectNil(_ value: @autoclosure () -> Any?, _ message: @autoclosure () -> String = "Expected nil",
               file: StaticString = #filePath, line: UInt = #line) {
    if value() != nil { CheckLog.fail(message(), file: file, line: line) }
}
func requireValue<T>(_ value: @autoclosure () -> T?, file: StaticString = #filePath,
                     line: UInt = #line) throws -> T {
    guard let result = value() else {
        CheckLog.fail("Required value was nil", file: file, line: line)
        throw CheckFailure.missingValue
    }
    return result
}
func recordFailure(_ message: String, file: StaticString = #filePath, line: UInt = #line) {
    CheckLog.fail(message, file: file, line: line)
}
