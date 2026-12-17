import Darwin
import Foundation
import Testing
import os

@testable import BabyUpdate

func runProcess(
  _ executable: String,
  _ arguments: [String],
  stdinURL: URL? = nil,
  stderrURL: URL? = nil
) async throws -> (status: Int32, pid: Int32) {
  let process = Process()
  process.executableURL = URL(filePath: executable)
  process.arguments = arguments
  process.standardOutput = FileHandle.nullDevice

  var inHandle: FileHandle?
  if let stdinURL {
    let handle = try FileHandle(forReadingFrom: stdinURL)
    process.standardInput = handle
    inHandle = handle
  } else {
    process.standardInput = FileHandle.nullDevice
  }

  var errHandle: FileHandle?
  if let stderrURL {
    try Data().write(to: stderrURL)
    let handle = try FileHandle(forWritingTo: stderrURL)
    process.standardError = handle
    errHandle = handle
  } else {
    process.standardError = FileHandle.nullDevice
  }

  defer {
    try? inHandle?.close()
    try? errHandle?.close()
  }

  return try await withCheckedThrowingContinuation { continuation in
    process.terminationHandler = { finished in
      continuation.resume(returning: (finished.terminationStatus, finished.processIdentifier))
    }
    do {
      try process.run()
    } catch {
      process.terminationHandler = nil
      continuation.resume(throwing: error)
    }
  }
}

private func temporaryFolder() throws -> URL {
  let folder = FileManager.default.temporaryDirectory
    .appending(path: "baby-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  return folder
}

private func exitedPID() async throws -> pid_t {
  let result = try await runProcess("/usr/bin/true", [])
  #expect(result.status == 0)
  return result.pid
}

@Test func swapsBundles() throws {
  let root = try temporaryFolder()
  defer { Installer.remove(root) }
  let installed = root.appending(path: "Baby.app")
  let staged = root.appending(path: "staged/Baby.app")
  try FileManager.default.createDirectory(at: installed, withIntermediateDirectories: true)
  try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
  try Data("old".utf8).write(to: installed.appending(path: "marker"))
  try Data("new".utf8).write(to: staged.appending(path: "marker"))

  try Installer.swap(staged, installed)
  #expect(try String(contentsOf: installed.appending(path: "marker"), encoding: .utf8) == "new")
  #expect(try String(contentsOf: staged.appending(path: "marker"), encoding: .utf8) == "old")
}

@Test func removesOnlyAbandonedStagingFolders() async throws {
  let root = try temporaryFolder()
  defer { Installer.remove(root) }
  let dead = root.appending(path: "\(Installer.stagingPrefix)7-\(try await exitedPID())-deadbeef")
  let mine = try Installer.makeStagingFolder(in: root, build: 7)
  let alive = root.appending(path: "\(Installer.stagingPrefix)7-1-cafebabe")
  let unrelated = root.appending(path: "Greendale.app")
  // a read-only folder inside a bundle must not block removal
  let locked = dead.appending(path: "Baby.app/Contents")
  for folder in [locked, alive, unrelated] {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }
  try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)

  Installer.removeLeftovers(in: root)
  #expect(!FileManager.default.fileExists(atPath: dead.path))
  #expect(FileManager.default.fileExists(atPath: mine.path))
  #expect(FileManager.default.fileExists(atPath: alive.path))
  #expect(FileManager.default.fileExists(atPath: unrelated.path))
}

@Test func runsCommandAfterProcessExits() async throws {
  let root = try temporaryFolder()
  defer { Installer.remove(root) }
  let marker = root.appending(path: "relaunched with spaces")

  var attributes: posix_spawnattr_t?
  posix_spawnattr_init(&attributes)
  defer { posix_spawnattr_destroy(&attributes) }
  var emptyMask = sigset_t()
  sigemptyset(&emptyMask)
  var allSignals = sigset_t()
  sigfillset(&allSignals)
  posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
  posix_spawnattr_setsigmask(&attributes, &emptyMask)
  posix_spawnattr_setsigdefault(&attributes, &allSignals)

  var actions: posix_spawn_file_actions_t?
  posix_spawn_file_actions_init(&actions)
  defer { posix_spawn_file_actions_destroy(&actions) }
  posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
  posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
  posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)

  let args = ["/bin/sleep", "30"]
  let argv = args.map { strdup($0) } + [nil]
  defer { argv.forEach { free($0) } }
  var pid: pid_t = 0
  try #require(posix_spawn(&pid, "/bin/sleep", &actions, &attributes, argv, environ) == 0)

  var reaped = false
  func terminateAndReap() {
    guard !reaped else { return }
    kill(pid, SIGKILL)
    var status: Int32 = 0
    while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
    reaped = true
  }
  defer { terminateAndReap() }

  try Installer.runAfterExit(of: pid, ["/usr/bin/touch", marker.path])
  try await Task.sleep(for: .milliseconds(200))
  var probeStatus: Int32 = 0
  #expect(waitpid(pid, &probeStatus, WNOHANG) == 0)
  #expect(!FileManager.default.fileExists(atPath: marker.path))

  terminateAndReap()
  for _ in 0..<250 where !FileManager.default.fileExists(atPath: marker.path) {
    try await Task.sleep(for: .milliseconds(20))
  }
  #expect(FileManager.default.fileExists(atPath: marker.path))
}

@Test func keepsRecoveryCopiesAfterTheirOwnerExits() async throws {
  let root = try temporaryFolder()
  defer { Installer.remove(root) }
  let folder = root.appending(path: "\(Installer.stagingPrefix)7-\(try await exitedPID())-deadbeef")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  let app = folder.appending(path: "Baby.app")
  try Data("previous version".utf8).write(to: app)
  try Data().write(to: folder.appending(path: "recovery-required"))
  Installer.removeLeftovers(in: root)
  #expect(try Data(contentsOf: app) == Data("previous version".utf8))
}

@Test func removesRecoveryCopiesOnceTheInstalledBabyHasLaunched() async throws {
  let root = try temporaryFolder()
  defer { Installer.remove(root) }
  let installed = root.appending(path: "Baby.app")
  let contents = installed.appending(path: "Contents")
  try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
  try PropertyListSerialization.data(
    fromPropertyList: ["CFBundleVersion": "8"], format: .xml, options: 0
  ).write(to: contents.appending(path: "Info.plist"))
  let folder = root.appending(path: "\(Installer.stagingPrefix)7-\(try await exitedPID())-deadbeef")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  try Data().write(to: folder.appending(path: "recovery-required"))

  // a different running build means the installed bundle isn't the one that launched
  Installer.removeLeftovers(in: root, installed: installed, runningBuild: 7)
  #expect(FileManager.default.fileExists(atPath: folder.path))
  // a missing installed bundle proves nothing either
  Installer.removeLeftovers(
    in: root, installed: root.appending(path: "Missing.app"), runningBuild: 8)
  #expect(FileManager.default.fileExists(atPath: folder.path))

  Installer.removeLeftovers(in: root, installed: installed, runningBuild: 8)
  #expect(!FileManager.default.fileExists(atPath: folder.path))
  #expect(FileManager.default.fileExists(atPath: installed.path))
}

@Test func unzipsDittoArchives() async throws {
  let root = try temporaryFolder()
  defer { Installer.remove(root) }
  let app = root.appending(path: "source/Baby.app/Contents")
  try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
  try Data("Troy Barnes".utf8).write(to: app.appending(path: "Info.plist"))
  let zip = root.appending(path: "Baby.zip")
  let ditto = try await runProcess(
    "/usr/bin/ditto",
    [
      "-c", "-k", "--sequesterRsrc", "--keepParent",
      root.appending(path: "source/Baby.app").path, zip.path,
    ])
  #expect(ditto.status == 0)

  let out = try Installer.makeStagingFolder(in: root, build: 1)
  try await Installer.unzip(zip, into: out)
  let unpacked = out.appending(path: "Baby.app/Contents/Info.plist")
  #expect(try String(contentsOf: unpacked, encoding: .utf8) == "Troy Barnes")
}

@Test func removesReadOnlyRootFolder() throws {
  let root = try temporaryFolder()
  defer { Installer.remove(root) }
  let lockedRoot = root.appending(path: "locked-stage")
  try FileManager.default.createDirectory(
    at: lockedRoot.appending(path: "Baby.app"), withIntermediateDirectories: true)
  try FileManager.default.setAttributes(
    [.posixPermissions: 0o500], ofItemAtPath: lockedRoot.path)

  Installer.remove(lockedRoot)
  #expect(!FileManager.default.fileExists(atPath: lockedRoot.path))
}

@Test(arguments: [false, true])
func cleanupDoesNotChangeSymlinkTargets(nested: Bool) throws {
  let root = try temporaryFolder()
  defer { Installer.remove(root) }
  let target = root.appending(path: "Greendale/Records")
  let files = FileManager.default
  try files.createDirectory(at: target, withIntermediateDirectories: true)
  let marker = target.appending(path: "Troy.txt")
  try Data("Troy Barnes".utf8).write(to: marker)
  try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: target.path)
  let stage = root.appending(path: "stage")
  if nested {
    try files.createDirectory(at: stage, withIntermediateDirectories: true)
  }
  let link = nested ? stage.appending(path: "link") : stage
  try files.createSymbolicLink(at: link, withDestinationURL: target.deletingLastPathComponent())

  Installer.remove(stage)
  #expect(!files.fileExists(atPath: stage.path))
  #expect(try Data(contentsOf: marker) == Data("Troy Barnes".utf8))
  #expect(try files.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int == 0o500)
}

@Test func closesExtraFileDescriptorsInWaiter() async throws {
  let root = try temporaryFolder()
  defer { Installer.remove(root) }
  let leakedFile = root.appending(path: "secret")
  try Data("secret".utf8).write(to: leakedFile)
  let rawFD = open(leakedFile.path, O_RDONLY)
  try #require(rawFD >= 3)
  // Avoid low FDs (e.g., sh's internal saved-fd range) so concurrent tests cannot collide.
  let fd = fcntl(rawFD, F_DUPFD, 42)
  close(rawFD)
  try #require(fd >= 42)
  defer { close(fd) }
  _ = fcntl(fd, F_SETFD, 0)

  let out = root.appending(path: "result")
  try Installer.runAfterExit(
    of: try await exitedPID(),
    [
      "/bin/sh", "-c",
      "if (exec <&\"$1\") 2>/dev/null; then res=leaked; else res=closed; fi; printf '%s\\n' \"$res\" >\"$2.tmp\" && /bin/mv -f \"$2.tmp\" \"$2\"",
      "probe", String(fd), out.path,
    ])
  for _ in 0..<250 where !FileManager.default.fileExists(atPath: out.path) {
    try await Task.sleep(for: .milliseconds(20))
  }
  let content = try String(contentsOf: out, encoding: .utf8)
  #expect(content == "closed\n")
}

@Test func rejectsCorruptArchives() async throws {
  let root = try temporaryFolder()
  defer { Installer.remove(root) }
  let zip = root.appending(path: "bad.zip")
  try Data("not a zip".utf8).write(to: zip)
  await #expect(throws: CocoaError.self) {
    try await Installer.unzip(zip, into: root)
  }
}

@Test func cancelsRunningUnzipAndAlreadyCancelledTask() async throws {
  let root = try temporaryFolder()
  defer { Installer.remove(root) }
  let fifo = root.appending(path: "hang.zip")
  try #require(mkfifo(fifo.path, 0o600) == 0)

  // an already-cancelled task fails immediately without starting ditto
  let preOut = try Installer.makeStagingFolder(in: root, build: 1)
  let preCancelled = Task {
    while !Task.isCancelled { await Task.yield() }
    try await Installer.unzip(fifo, into: preOut)
  }
  preCancelled.cancel()
  await #expect(throws: CancellationError.self) {
    try await preCancelled.value
  }

  // cancelling while ditto is actively reading terminates the child process promptly
  let out = try Installer.makeStagingFolder(in: root, build: 2)
  let unzipTask = Task {
    try await Installer.unzip(fifo, into: out)
  }
  defer { unzipTask.cancel() }

  // opening the write end non-blocking succeeds once ditto has opened the FIFO for reading
  var fd: Int32 = -1
  let openDeadline = ContinuousClock.now + .seconds(5)
  while ContinuousClock.now < openDeadline {
    fd = open(fifo.path, O_WRONLY | O_NONBLOCK)
    if fd >= 0 { break }
    try #require(errno == ENXIO)
    try await Task.sleep(for: .milliseconds(10))
  }
  try #require(fd >= 0)

  let writerFD = OSAllocatedUnfairLock<Int32?>(initialState: fd)
  @Sendable func closeWriter() {
    if let openFD = writerFD.withLock({ state -> Int32? in
      let current = state
      state = nil
      return current
    }) {
      close(openFD)
    }
  }
  let watchdog = Task {
    try? await Task.sleep(for: .seconds(5))
    closeWriter()
  }
  defer {
    watchdog.cancel()
    closeWriter()
  }

  let startedAt = ContinuousClock.now
  unzipTask.cancel()
  await #expect(throws: CancellationError.self) {
    try await unzipTask.value
  }
  #expect(ContinuousClock.now - startedAt < .seconds(5))
  // writerFD is still open, proving ditto was terminated by cancellation rather than EOF
  #expect(writerFD.withLock { $0 != nil })
}
