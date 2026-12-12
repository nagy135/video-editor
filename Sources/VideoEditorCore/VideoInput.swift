import Foundation
import UniformTypeIdentifiers

public enum VideoInput {
    public static func paths(from text: String) -> [URL] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            var path = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
            if path.count >= 2, let first = path.first, first == path.last, first == "\"" || first == "'" {
                path.removeFirst()
                path.removeLast()
            }
            if let url = URL(string: path), url.isFileURL { return url }
            path = (path as NSString).expandingTildeInPath
            guard path.hasPrefix("/") else { return nil }
            return URL(fileURLWithPath: path)
        }
    }

    public static let contentTypes: [UTType] = [.movie, .audio]

    public static func isMedia(_ url: URL) -> Bool {
        guard url.isFileURL,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentTypeKey]),
              values.isRegularFile == true else { return false }
        let type = UTType(filenameExtension: url.pathExtension)
        return contentTypes.contains { values.contentType?.conforms(to: $0) == true || type?.conforms(to: $0) == true }
    }
}
