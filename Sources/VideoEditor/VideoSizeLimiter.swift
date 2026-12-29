import AppKit

@MainActor
struct VideoSizeLimiter {
    let url: URL
    let icon: NSImage

    static func installed() -> VideoSizeLimiter? {
        let workspace = NSWorkspace.shared
        let candidates = workspace.urlsForApplications(withBundleIdentifier: "tech.infiniter.video-size-limiter")
        let directories = FileManager.default.urls(for: .applicationDirectory, in: .allDomainsMask)
        guard let url = installation(in: candidates, applicationDirectories: directories) else { return nil }
        return VideoSizeLimiter(url: url, icon: workspace.icon(forFile: url.path))
    }

    // Launch Services also lists development builds and old backups.
    static func installation(in candidates: [URL], applicationDirectories: [URL]) -> URL? {
        candidates.first { candidate in
            applicationDirectories.contains { directory in
                candidate.path.hasPrefix(directory.path + "/")
            } && FileManager.default.fileExists(atPath: candidate.path)
        }
    }

    func open(_ video: URL) async throws {
        _ = try await NSWorkspace.shared.open([video], withApplicationAt: url, configuration: .init())
    }
}
