import Foundation
import IOKit.pwr_mgt

public struct PowerAssertionInfo: Sendable, Codable {
    public let holderPID: pid_t
    public let holderName: String
    /// When a system daemon (like coreaudiod) holds an assertion on behalf of a user process,
    /// this holds that client PID (e.g. from "Created for PID: 96950").
    public let attributedPID: pid_t?
    public let assertionType: String
    public let assertionName: String
    public let blocksSleep: Bool

    public init(
        holderPID: pid_t,
        holderName: String,
        attributedPID: pid_t?,
        assertionType: String,
        assertionName: String,
        blocksSleep: Bool
    ) {
        self.holderPID = holderPID
        self.holderName = holderName
        self.attributedPID = attributedPID
        self.assertionType = assertionType
        self.assertionName = assertionName
        self.blocksSleep = blocksSleep
    }

    public var effectivePID: pid_t {
        attributedPID ?? holderPID
    }
}

public enum AssertionReader {
    private static let sleepBlockingTypes: Set<String> = [
        "PreventUserIdleSystemSleep",
        "PreventUserIdleDisplaySleep",
        "PreventSystemSleep",
        "NoIdleSleepAssertion",
        "NoDisplaySleepAssertion",
        "NetworkClientActive",
    ]

    public static func read(onlySleepBlockers: Bool = true) -> [PowerAssertionInfo] {
        var unmanagedDict: Unmanaged<CFDictionary>?
        let status = IOPMCopyAssertionsByProcess(&unmanagedDict)
        guard status == kIOReturnSuccess,
              let dict = unmanagedDict?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else {
            return []
        }

        var results: [PowerAssertionInfo] = []
        for (pidKey, entries) in dict {
            let holderPID = pid_t(pidKey.int32Value)
            for item in entries {
                let type = (item["AssertType"] as? String) ?? ""

                let holderName = (item["Process Name"] as? String) ?? ""
                let assertName = (item["AssertName"] as? String) ?? ""
                // macOS holds this one whenever the screen is on, so it says nothing about what blocks sleep.
                let isScreenOn = holderName == "powerd" && assertName.localizedCaseInsensitiveContains("while display is on")
                let blocks = sleepBlockingTypes.contains(type) && !isScreenOn
                if onlySleepBlockers && !blocks { continue }

                // coreaudiod / powerd often set "AssertionOnBehalfOfPID" or similar keys.
                var attributed: pid_t? = nil
                if let onBehalf = (item["AssertionOnBehalfOfPID"] as? NSNumber)?.int32Value, onBehalf > 0 {
                    attributed = pid_t(onBehalf)
                } else if let creatorPID = (item["AssertPID"] as? NSNumber)?.int32Value,
                          creatorPID > 0, creatorPID != holderPID {
                    attributed = pid_t(creatorPID)
                }

                results.append(PowerAssertionInfo(
                    holderPID: holderPID,
                    holderName: holderName,
                    attributedPID: attributed,
                    assertionType: type,
                    assertionName: assertName,
                    blocksSleep: blocks
                ))
            }
        }

        return results.sorted { lhs, rhs in
            if lhs.holderPID != rhs.holderPID { return lhs.holderPID < rhs.holderPID }
            return lhs.assertionType < rhs.assertionType
        }
    }
}
