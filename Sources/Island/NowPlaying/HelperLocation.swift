import Foundation

/// Where the bundled music helper (mediaremote-adapter, see ThirdParty/) lives.
public struct HelperLocation: Equatable, Sendable {
    public let script: URL
    public let framework: URL
    public let testClient: URL

    public init(script: URL, framework: URL, testClient: URL) {
        self.script = script; self.framework = framework; self.testClient = testClient
    }

    /// The bundle's `Contents/Resources/MediaRemoteAdapter/`; else, in debug builds only,
    /// `<package root>/.build/mediaremote-adapter/` (the package root is found by walking up from
    /// this file to `Package.swift`, which works for `swift test` and `.build/debug`). nil if missing.
    public static func find(bundle: Bundle = .main) -> HelperLocation? {
        if let resources = bundle.resourceURL,
           let found = location(in: resources.appendingPathComponent("MediaRemoteAdapter", isDirectory: true)) {
            return found
        }
        #if DEBUG
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let fm = FileManager.default
        while dir.path != "/" {
            if fm.fileExists(atPath: dir.appendingPathComponent("Package.swift").path) {
                return location(in: dir.appendingPathComponent(".build/mediaremote-adapter", isDirectory: true))
            }
            dir = dir.deletingLastPathComponent()
        }
        #endif
        return nil
    }

    private static func location(in dir: URL) -> HelperLocation? {
        let script = dir.appendingPathComponent("mediaremote-adapter.pl")
        let framework = dir.appendingPathComponent("MediaRemoteAdapter.framework")
        let client = dir.appendingPathComponent("MediaRemoteAdapterTestClient")
        let fm = FileManager.default
        guard fm.fileExists(atPath: script.path), fm.fileExists(atPath: framework.path),
              fm.isExecutableFile(atPath: client.path) else { return nil }
        return HelperLocation(script: script, framework: framework, testClient: client)
    }
}
