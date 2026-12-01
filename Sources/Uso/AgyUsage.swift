import Foundation

/// Antigravity's own `/usage`, read through its CLI (`agy -p /usage --output-format json`). It answers from the
/// CLI's quota cache without a model turn, and it still lists the Gemini group with both its 5-hour and weekly
/// windows when Google's quota summary leaves Gemini out for other clients.
enum AgyUsage {
    static func executable(fileManager: FileManager = .default) -> URL? {
        [
            Paths.file(".local", "bin", "agy"),
            URL(fileURLWithPath: "/opt/homebrew/bin/agy"),
            URL(fileURLWithPath: "/usr/local/bin/agy"),
        ].first { fileManager.isExecutableFile(atPath: $0.path) }
    }

    /// The `/usage` groups in the shape of `retrieveUserQuotaSummary`, or nil when agy is missing, slow or unsure.
    static func read(timeout: TimeInterval = 20) async -> [String: Any]? {
        guard let agy = executable() else { return nil }
        let output = await Task.detached(priority: .utility) { run(agy, timeout: timeout) }.value
        return output.flatMap { JSON.object(from: $0) }.flatMap(summary(fromPrint:))
    }

    static func summary(fromPrint root: [String: Any]) -> [String: Any]? {
        guard JSON.string(root["status"]) == "SUCCESS",
            let command = JSON.dictionary(root["command"]), JSON.string(command["name"]) == "usage",
            let data = JSON.dictionary(command["data"])
        else { return nil }
        let groups = JSON.array(data["groups"]).compactMap { item -> [String: Any]? in
            guard let group = JSON.dictionary(item), let name = JSON.string(group["name"]) else { return nil }
            let buckets = JSON.array(group["buckets"]).compactMap { item -> [String: Any]? in
                guard let bucket = JSON.dictionary(item), let remaining = bucket["remaining_fraction"] else {
                    return nil
                }
                var row: [String: Any] = ["remainingFraction": remaining]
                if let id = JSON.string(bucket["id"]) { row["bucketId"] = id }
                if let window = JSON.string(bucket["window"]) { row["window"] = window }
                if let name = JSON.string(bucket["name"]) { row["displayName"] = name }
                // An untouched window reports the Unix epoch as its reset.
                if let reset = bucket["reset_time"], let date = Clock.date(from: reset), date.timeIntervalSince1970 > 0
                {
                    row["resetTime"] = reset
                }
                return row
            }
            return buckets.isEmpty ? nil : ["displayName": name, "buckets": buckets]
        }
        return groups.isEmpty ? nil : ["groups": groups]
    }

    private static func run(_ executable: URL, timeout: TimeInterval) -> Data? {
        let process = Process()
        process.executableURL = executable
        process.arguments = ["-p", "/usage", "--output-format", "json", "--print-timeout", "\(Int(timeout))s"]
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout + 2, execute: watchdog)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()
        guard process.terminationStatus == 0, !data.isEmpty else { return nil }
        return data
    }
}
