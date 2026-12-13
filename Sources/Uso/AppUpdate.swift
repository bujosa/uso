import CryptoKit
import Foundation
import Security

enum UpdateError: LocalizedError {
    case release, download, verification, installation, changed, launch
    case recovery(URL)

    var errorDescription: String? {
        switch self {
        case .release: "Couldn’t check GitHub for a compatible Uso release. Try again later."
        case .download: "Couldn’t download the update from GitHub. Check your connection and try again."
        case .verification: "The update didn’t pass verification. Your copy of Uso hasn’t changed."
        case .installation: "Couldn’t replace Uso. Make sure the app is in a writable Applications folder."
        case .changed: "This copy of Uso moved or changed during the update. Reopen Uso and try again."
        case .launch: "macOS couldn’t open the update. Your previous version has been restored."
        case .recovery(let backup):
            "Couldn’t reopen Uso or restore it automatically. Your previous copy is at \(backup.path)."
        }
    }
}

struct AppUpdate: Sendable {
    static let releases = URL(string: "https://github.com/bujosa/uso/releases/latest")!
    private static let latest = URL(string: "https://api.github.com/repos/bujosa/uso/releases/latest")!
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 60
        configuration.httpAdditionalHeaders = ["User-Agent": AppVersion.userAgent]
        return URLSession(configuration: configuration)
    }()

    enum Chip: String {
        case appleSilicon = "apple-silicon"
        case intel

        static var current: Self {
            // Use the hardware even if Uso is running under Rosetta.
            var arm64: Int32 = 0
            var size = MemoryLayout.size(ofValue: arm64)
            sysctlbyname("hw.optional.arm64", &arm64, &size, nil, 0)
            return arm64 == 1 ? .appleSilicon : .intel
        }

        var architecture: Int {
            self == .appleSilicon ? NSBundleExecutableArchitectureARM64 : NSBundleExecutableArchitectureX86_64
        }
    }

    let version: String
    let url: URL
    let digest: String

    static func check() async throws -> AppUpdate? {
        guard let (data, response) = try? await session.data(from: latest),
            (response as? HTTPURLResponse)?.statusCode == 200
        else { throw UpdateError.release }
        return try available(in: data, installed: AppVersion.current, chip: .current)
    }

    static func available(in data: Data, installed: String, chip: Chip) throws -> AppUpdate? {
        guard let release = JSON.object(from: data),
            release["draft"] as? Bool == false, release["prerelease"] as? Bool == false,
            let tag = release["tag_name"] as? String, tag.first == "v"
        else { throw UpdateError.release }
        let version = String(tag.dropFirst())
        let current = try components(installed)
        guard current.lexicographicallyPrecedes(try components(version)) else { return nil }

        let name = "Uso-\(version)-macOS-\(chip.rawValue).zip"
        guard let assets = release["assets"] as? [[String: Any]],
            let asset = assets.first(where: { $0["name"] as? String == name }),
            let digest = asset["digest"] as? String, digest.hasPrefix("sha256:"), digest.utf8.count == 71,
            digest.dropFirst(7).allSatisfy(\.isHexDigit),
            let url = URL(string: "https://github.com/bujosa/uso/releases/download/\(tag)/\(name)")
        else { throw UpdateError.release }
        return AppUpdate(version: version, url: url, digest: digest)
    }

    private static func components(_ version: String) throws -> [Int] {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { Int($0) }
        guard parts.count == 3, numbers.count == 3, numbers.allSatisfy({ $0 >= 0 }),
            numbers.map(String.init).joined(separator: ".") == version
        else { throw UpdateError.release }
        return numbers
    }

    func verify(_ archive: Data) throws {
        let hash = SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
        guard digest == "sha256:\(hash)" else { throw UpdateError.verification }
    }

    func install(relaunch: @Sendable (URL) async throws -> Void) async throws {
        let installed = Bundle.main.bundleURL
        let files = FileManager.default
        func installedID() -> (any NSObjectProtocol)? {
            // A fresh URL avoids cached resource values after a move or a second installer running.
            try? URL(fileURLWithPath: installed.path)
                .resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        }
        guard installed.pathExtension == "app",
            let originalID = installedID(),
            files.isWritableFile(atPath: installed.deletingLastPathComponent().path),
            let staging = try? files.url(
                for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: installed, create: true)
        else { throw UpdateError.installation }
        var keepBackup = false
        defer { if !keepBackup { try? files.removeItem(at: staging) } }

        guard let (archive, response) = try? await Self.session.download(from: url) else { throw UpdateError.download }
        defer { try? files.removeItem(at: archive) }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
            let data = try? Data(contentsOf: archive, options: .mappedIfSafe)
        else { throw UpdateError.download }
        try verify(data)
        let candidate = staging.appendingPathComponent("Uso.app")
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", archive.path, staging.path]
        ditto.standardError = FileHandle.nullDevice
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else { throw UpdateError.verification }
        try verifyApplication(at: candidate)
        guard originalID.isEqual(installedID()) else { throw UpdateError.changed }
        do {
            try await Self.replace(installed, with: candidate, relaunch: relaunch)
        } catch UpdateError.recovery(let backup) {
            keepBackup = true
            throw UpdateError.recovery(backup)
        }
    }

    private func verifyApplication(at candidate: URL) throws {
        // Uso's designated requirement pins both its identifier and the local release signing certificate.
        var running: SecCode?
        var original: SecStaticCode?
        var requirement: SecRequirement?
        var update: SecStaticCode?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard (try? candidate.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == false,
            SecCodeCopySelf([], &running) == errSecSuccess, let running,
            SecCodeCopyStaticCode(running, [], &original) == errSecSuccess, let original,
            SecCodeCopyDesignatedRequirement(original, [], &requirement) == errSecSuccess, let requirement,
            SecStaticCodeCreateWithPath(candidate as CFURL, [], &update) == errSecSuccess, let update,
            SecStaticCodeCheckValidity(update, flags, requirement) == errSecSuccess,
            let bundle = Bundle(url: candidate), bundle.bundleIdentifier == Bundle.main.bundleIdentifier,
            bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version,
            bundle.executableArchitectures?.contains(NSNumber(value: Chip.current.architecture)) == true
        else { throw UpdateError.verification }
    }

    // Swap on the same volume so there is never a gap at the installed path. The staged path
    // holds the previous app until Launch Services accepts the new one.
    static func replace(_ installed: URL, with candidate: URL, relaunch: @Sendable (URL) async throws -> Void)
        async throws
    {
        func swap() -> Bool { renamex_np(installed.path, candidate.path, UInt32(RENAME_SWAP)) == 0 }
        guard swap() else { throw UpdateError.installation }
        do {
            try await relaunch(installed)
        } catch {
            guard swap() else { throw UpdateError.recovery(candidate) }
            throw UpdateError.launch
        }
    }
}
