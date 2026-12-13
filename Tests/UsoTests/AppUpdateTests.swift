import Foundation
import Testing

@testable import Uso

struct AppUpdateTests {
    private let digest = "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"

    private func release(
        tag: String = "v1.10.0", chip: String = "apple-silicon", draft: Bool = false, prerelease: Bool = false,
        checksum: String? = nil
    ) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "tag_name": tag, "draft": draft, "prerelease": prerelease,
            "assets": [
                [
                    "name": "Uso-\(tag.dropFirst())-macOS-\(chip).zip", "digest": checksum ?? digest,
                    "browser_download_url": "https://example.org/untrusted.zip",
                ]
            ],
        ])
    }

    @Test func selectsTheNativeArchiveFromTheFixedRepository() throws {
        for chip in [AppUpdate.Chip.appleSilicon, .intel] {
            let data = try release(chip: chip.rawValue)
            let update = try #require(try AppUpdate.available(in: data, installed: "1.9.12", chip: chip))
            #expect(update.version == "1.10.0")
            #expect(
                update.url.absoluteString
                    == "https://github.com/bujosa/uso/releases/download/v1.10.0/Uso-1.10.0-macOS-\(chip.rawValue).zip")
        }
    }

    @Test(arguments: ["1.10.0", "1.10.1", "2.0.0"])
    func neverReinstallsOrDowngrades(installed: String) throws {
        let update = try AppUpdate.available(in: release(), installed: installed, chip: .appleSilicon)
        #expect(update == nil)
    }

    @Test func rejectsUnpublishedOrInvalidReleases() throws {
        for data in try [
            release(draft: true), release(prerelease: true), release(tag: "v2.0.0-beta"),
            release(tag: "2.0.0"), release(tag: "v2.0.0/other"), release(tag: "v2..0.1"),
            release(chip: "intel"), release(checksum: "sha256:bad"), Data(),
        ] {
            #expect(throws: UpdateError.self) {
                try AppUpdate.available(in: data, installed: "1.5.2", chip: .appleSilicon)
            }
        }
        #expect(throws: UpdateError.self) {
            try AppUpdate.available(in: release(), installed: "dev", chip: .appleSilicon)
        }
    }

    @Test func detectsCorruptArchives() throws {
        let update = try #require(try AppUpdate.available(in: release(), installed: "1.5.2", chip: .appleSilicon))
        try update.verify(Data("abc".utf8))
        #expect(throws: UpdateError.self) { try update.verify(Data("abcd".utf8)) }
    }

    @Test func missingCandidateLeavesTheOriginalInPlace() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let installed = root.appendingPathComponent("Uso.app")
        try files.createDirectory(at: installed, withIntermediateDirectories: true)
        await #expect(throws: UpdateError.self) {
            try await AppUpdate.replace(installed, with: root.appendingPathComponent("missing.app")) { _ in
                Issue.record("An unsuccessful swap must not launch an app")
            }
        }
        #expect(files.fileExists(atPath: installed.path))
    }

    @Test(arguments: [true, false])
    func replacesTheAppAndRestoresItIfLaunchFails(launchSucceeds: Bool) async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let installed = root.appendingPathComponent("Uso.app")
        let candidate = root.appendingPathComponent("staging/Uso.app")
        try files.createDirectory(at: installed.appendingPathComponent("old"), withIntermediateDirectories: true)
        try files.createDirectory(at: candidate.appendingPathComponent("new"), withIntermediateDirectories: true)

        do {
            try await AppUpdate.replace(installed, with: candidate) { url in
                let files = FileManager.default
                #expect(url == installed)
                #expect(files.fileExists(atPath: url.appendingPathComponent("new").path))
                #expect(files.fileExists(atPath: candidate.appendingPathComponent("old").path))
                if !launchSucceeds { throw UpdateError.launch }
            }
            #expect(launchSucceeds)
        } catch UpdateError.launch {
            #expect(!launchSucceeds)
        }
        #expect(files.fileExists(atPath: installed.appendingPathComponent(launchSucceeds ? "new" : "old").path))
    }
}
