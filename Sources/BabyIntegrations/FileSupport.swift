import Foundation

/// Errors thrown while reading or updating an agent's configuration.
public struct IntegrationError: LocalizedError, Equatable, Sendable {
  public let message: String
  public var errorDescription: String? { message }

  public init(_ message: String) {
    self.message = message
  }
}

/// Helpers for safely mutating agent configuration files, preserving symlinks
/// (common with dotfiles repositories) and unrelated user settings.
enum ConfigFiles {
  /// Header placed at the top of drop-in plugin files owned by Baby.
  static let managedHeader = "// Managed by Baby — https://rselbach.com/baby/"

  /// Resolves any symlink chain at `url` so writes update the target instead
  /// of replacing a dotfiles symlink with a regular file.
  static func resolvedTarget(_ url: URL) -> URL {
    let files = FileManager.default
    if (try? files.destinationOfSymbolicLink(atPath: url.path)) != nil {
      return url.resolvingSymlinksInPath()
    }
    return url
  }

  /// Writes `data` atomically to `url`, following an existing symlink if `url`
  /// is one so dotfiles symlinks remain intact.
  static func writePreservingSymlink(_ data: Data, to url: URL) throws {
    let target = resolvedTarget(url)
    let files = FileManager.default
    let folder = target.deletingLastPathComponent()
    try files.createDirectory(at: folder, withIntermediateDirectories: true)

    let existingMode =
      (try? files.attributesOfItem(atPath: target.path)[.posixPermissions] as? NSNumber)?
      .uint16Value

    let temp = folder.appending(path: ".\(target.lastPathComponent).baby-\(UUID().uuidString).tmp")
    do {
      try data.write(to: temp, options: .withoutOverwriting)
      if let mode = existingMode {
        try? files.setAttributes([.posixPermissions: mode], ofItemAtPath: temp.path)
      }
      if files.fileExists(atPath: target.path) {
        _ = try files.replaceItemAt(target, withItemAt: temp)
      } else {
        try files.moveItem(at: temp, to: target)
      }
    } catch {
      try? files.removeItem(at: temp)
      throw error
    }
  }

  /// Reads a JSON object from `url`, returning an empty object when the file
  /// does not exist or is whitespace-only. Throws if the file is malformed or
  /// not a JSON object so Baby never clobbers broken user config.
  static func readJSONObject(at url: URL) throws -> [String: Any] {
    let files = FileManager.default
    guard files.fileExists(atPath: url.path) else { return [:] }
    let data = try Data(contentsOf: url)
    if String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
      .isEmpty
    {
      return [:]
    }
    let parsed: Any
    do {
      parsed = try JSONSerialization.jsonObject(with: data, options: [])
    } catch {
      throw IntegrationError("\(url.path) is not valid JSON: \(error.localizedDescription)")
    }
    guard let dictionary = parsed as? [String: Any] else {
      throw IntegrationError("\(url.path) must contain a JSON object.")
    }
    return dictionary
  }

  /// Encodes `object` as pretty-printed JSON with sorted keys and a trailing newline.
  static func writeJSONObject(_ object: [String: Any], to url: URL) throws {
    var data = try JSONSerialization.data(
      withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    data.append(0x0A)
    try writePreservingSymlink(data, to: url)
  }

  /// Reports whether a drop-in file at `url` exists and carries Baby's header.
  static func isManagedFile(at url: URL) -> Bool {
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
    return text.hasPrefix(managedHeader)
  }

  /// Ensures `[features]` contains `hooks = true` in a TOML file without
  /// reformatting or stripping comments from unrelated lines.
  /// Returns the updated TOML text, or `nil` if no change was needed.
  static func ensureTOMLFeatureHooksEnabled(_ text: String) -> String? {
    let lineEnding = text.contains("\r\n") ? "\r\n" : "\n"
    var lines = text.components(separatedBy: lineEnding)
    let hadTrailingNewline = text.hasSuffix(lineEnding)
    if hadTrailingNewline, lines.last == "" {
      lines.removeLast()
    }

    var inFeatures = false
    var featuresHeaderIndex: Int?
    var featuresEndIndex: Int?
    var hooksLineIndex: Int?

    for (index, line) in lines.enumerated() {
      let trimmed = stripTOMLComment(line).trimmingCharacters(in: .whitespaces)
      if trimmed.hasPrefix("["), trimmed.hasSuffix("]"), !trimmed.hasPrefix("[[") {
        let header = trimmed.dropFirst().dropLast().trimmingCharacters(in: .whitespaces)
        if inFeatures {
          featuresEndIndex = index
          inFeatures = false
        }
        if header == "features" {
          inFeatures = true
          featuresHeaderIndex = index
        }
        continue
      }
      if inFeatures, let eq = trimmed.firstIndex(of: "=") {
        let key = trimmed[..<eq].trimmingCharacters(in: .whitespaces)
        let value = trimmed[trimmed.index(after: eq)...].trimmingCharacters(in: .whitespaces)
        if key == "hooks" {
          if value == "true" { return nil }
          hooksLineIndex = index
          break
        }
      }
    }

    if let hooksLineIndex {
      lines[hooksLineIndex] = "hooks = true"
    } else if let headerIndex = featuresHeaderIndex {
      let insertAt = featuresEndIndex ?? lines.count
      // Insert right before any trailing blank lines at the end of [features].
      var pos = insertAt
      while pos > headerIndex + 1, lines[pos - 1].trimmingCharacters(in: .whitespaces).isEmpty {
        pos -= 1
      }
      lines.insert("hooks = true", at: pos)
    } else {
      if !lines.isEmpty, !(lines.last?.trimmingCharacters(in: .whitespaces).isEmpty ?? true) {
        lines.append("")
      }
      lines.append("[features]")
      lines.append("hooks = true")
    }

    return lines.joined(separator: lineEnding) + lineEnding
  }

  private static func stripTOMLComment(_ line: String) -> String {
    var inDoubleQuote = false
    var inSingleQuote = false
    var escaped = false
    var result = ""
    for ch in line {
      if escaped {
        result.append(ch)
        escaped = false
        continue
      }
      if ch == "\\", inDoubleQuote {
        result.append(ch)
        escaped = true
        continue
      }
      if ch == "\"", !inSingleQuote {
        inDoubleQuote.toggle()
      } else if ch == "'", !inDoubleQuote {
        inSingleQuote.toggle()
      } else if ch == "#", !inDoubleQuote, !inSingleQuote {
        break
      }
      result.append(ch)
    }
    return result
  }
}
