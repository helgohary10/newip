import Foundation

nonisolated(unsafe) var failed = 0
nonisolated(unsafe) var passed = 0
let lock = NSLock()

func check(_ ok: Bool, _ what: String) {
    lock.withLock {
        if ok { passed += 1 } else { failed += 1 }
        print(ok ? "[PASS] \(what)" : "[FAIL] \(what)")
    }
}

await RouterTests.run()
print("Summary: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
