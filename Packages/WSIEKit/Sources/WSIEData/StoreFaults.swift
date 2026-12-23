import Foundation
import GRDB

/// A test hook that makes a chosen store call throw what a device throws
/// (app-spec 4.1, "Store faults"). It sits at `AppDatabase`'s entry points,
/// which every repository goes through, so the real repositories, SQL and
/// transactions run and only the planned call fails.
///
/// Only `AppDatabase.inMemory()` makes one, so only `DataStore.inMemory`
/// has one; the store on disk has none (`StoreFaultTests`). `package`
/// access keeps the type and `DataStore.faults` out of the app target,
/// which is outside the package. Unarmed, it changes nothing.
///
/// Calls may come from any thread, so the plan sits behind a lock. A
/// fixture arms after its data is in.
package final class StoreFaults: @unchecked Sendable {
    /// Which entry point a plan hits.
    package enum Access: Sendable, Hashable {
        /// `AppDatabase.read`. The fault is thrown before the read runs.
        case read
        /// `write`, `erase` and `write(erasingIf:)`. The fault is thrown
        /// inside the transaction after the block's statements ran, so
        /// GRDB rolls all of them back, as when a commit fails on a device.
        /// An erase's log scrub does not run.
        case write
    }

    /// The SQLite result code the planned `DatabaseError` carries.
    package enum Code: Sendable, Hashable {
        /// `SQLITE_FULL`: the disk is full.
        case diskFull
        /// `SQLITE_IOERR`: the disk failed to read or write.
        case ioError

        var resultCode: ResultCode {
            switch self {
            case .diskFull: .SQLITE_FULL
            case .ioError: .SQLITE_IOERR
            }
        }
    }

    private struct Plan {
        let access: Access
        let code: Code
        var skip: Int
        let repeats: Bool
    }

    private let lock = NSLock()
    private var plan: Plan?
    private var thrownCount = 0

    init() {}

    /// After `skip` calls of `access` pass, the next one throws a
    /// `DatabaseError` with `code`. A call counts when it reaches the
    /// check: a read before it runs, a write once all its statements ran
    /// (a write that throws on its own neither counts nor ends the plan). With `repeats`, every later call of
    /// `access` throws too, until `disarm()`; without it the plan ends
    /// after one throw. Calls of the other access always pass. Arming
    /// replaces any earlier plan.
    package func arm(_ access: Access, code: Code = .diskFull, skip: Int = 0, repeats: Bool = false) {
        precondition(skip >= 0, "StoreFaults.arm: skip must not be negative")
        lock.withLock { plan = Plan(access: access, code: code, skip: skip, repeats: repeats) }
    }

    /// Ends the plan: every call passes again.
    package func disarm() {
        lock.withLock { plan = nil }
    }

    /// The faults thrown so far, by every plan.
    package var thrown: Int {
        lock.withLock { thrownCount }
    }

    /// Called by `AppDatabase` at each entry point: throws when the plan
    /// says this call fails.
    func check(_ access: Access) throws {
        let code: Code? = lock.withLock {
            guard let current = plan, current.access == access else { return nil }
            if current.skip > 0 {
                plan?.skip -= 1
                return nil
            }
            if !current.repeats { plan = nil }
            thrownCount += 1
            return current.code
        }
        if let code {
            throw DatabaseError(resultCode: code.resultCode, message: "planned fault (StoreFaults)")
        }
    }
}
