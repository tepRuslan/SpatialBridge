#!/usr/bin/env python3
"""Execute the checked-in test bodies without requiring full Xcode/XCTest."""
from pathlib import Path
import os
import re
import subprocess

root = Path(__file__).resolve().parents[1]
os.chdir(root)
scratch = root / ".build" / "clt-checks"
scratch.mkdir(parents=True, exist_ok=True)
substitutions = {
    "XCTestCase": "CheckCase", "XCTAssertTrue": "expectTrue",
    "XCTAssertFalse": "expectFalse", "XCTAssertEqual": "expectEqual",
    "XCTAssertNotEqual": "expectNotEqual", "XCTAssertLessThan": "expectLessThan",
    "XCTAssertNil": "expectNil", "XCTUnwrap": "requireValue", "XCTFail": "recordFailure",
}
calls, suites = [], []
for path in sorted((root / "Tests/SpatialBridgeTests").glob("*.swift")):
    original = path.read_text()
    for name, body in re.findall(r"final class (\w+): XCTestCase \{(.*?)^\}", original, re.M | re.S):
        for method, modifiers in re.findall(r"func (test\w+)\(\)([^\{]*)\{", body):
            prefix = ("try " if "throws" in modifiers else "") + ("await " if "async" in modifiers else "")
            invocation = f"{prefix}{name}().{method}()"
            if "throws" in modifiers:
                invocation = f'do {{ {invocation} }} catch {{ CheckLog.fail("{method}: \\(error)") }}'
            calls.append(f'let before{len(calls)} = CheckLog.count\n{invocation}\n'
                         f'if CheckLog.count == before{len(calls)} {{ print("PASS {method}") }}')
    transformed = original.replace("import XCTest\n", "").replace("@testable import SpatialBridge\n", "")
    for old, new in substitutions.items():
        transformed = transformed.replace(old, new)
    output = scratch / path.name
    output.write_text(transformed)
    suites.append(str(output))
runner = scratch / "CheckRunner.swift"
runner.write_text('import Foundation\n@main struct CheckRunner {\n@MainActor static func main() async {\n'
                  + "\n".join(calls)
                  + f'\nprint("Checks: {len(calls)}, failures: \\(CheckLog.count)")\n'
                    'exit(CheckLog.count == 0 ? 0 : 1)\n}}\n')
include = str(root / "Sources/CaptureBridge/include")
obj = str(scratch / "CaptureBridge.o")
target = "arm64-apple-macosx14.2"
subprocess.run(["xcrun", "clang++", "-std=c++17", "-g", "-fobjc-arc", "-DDEBUG", "-target", target,
                "-I", include, "-c", "Sources/CaptureBridge/AudioCaptureBridge.mm", "-o", obj], check=True)
sources = [str(p) for p in (root / "Sources/SpatialBridge/Audio").glob("*.swift")]
sources += [str(root / "Sources/SpatialBridge/AudioSource.swift"),
            str(root / "Sources/SpatialBridge/RelayViewModel.swift"),
            str(root / "Sources/SpatialBridge/AppPreferences.swift")]
executable = str(scratch / "SpatialBridgeChecks")
subprocess.run(["xcrun", "swiftc", "-g", "-DDEBUG", "-Xcc", "-DDEBUG", "-target", target,
                "-module-cache-path", str(scratch / "module-cache"), "-I", include,
                *sources, "Checks/Assertions.swift", *suites, str(runner), obj, "-lc++",
                "-framework", "AppKit", "-framework", "ServiceManagement", "-framework", "AVFoundation", "-framework", "CoreAudio",
                "-o", executable], check=True)
subprocess.run([executable], check=True)
