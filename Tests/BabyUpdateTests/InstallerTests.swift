import Foundation
import Testing
import os

@testable import BabyUpdate

private func temporaryFolder() throws -> URL {
  let folder = FileManager.default.temporaryDirectory
    .appending(path: "baby-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  return folder
}

private func exitedPID() throws -> pid_t {
  let process = Process()
  process.executableURL = URL(filePath: "/usr/bin/true")
  try process.run()
  process.waitUntilExit()
  return process.processIdentifier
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

@Test func removesOnlyAbandonedStagingFolders() throws {
  let root = try temporaryFolder()
  defer { Installer.remove(root) }
  let dead = root.appending(path: "\(Installer.stagingPrefix)7-\(try exitedPID())-deadbeef")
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
  let input = Pipe()
  let child = Process()
  child.executableURL = URL(filePath: "/bin/cat")
  child.standardInput = input
  child.standardOutput = FileHandle.nullDevice
  try child.run()
  defer {
    try? input.fileHandleForWriting.close()
    if child.isRunning { child.terminate() }
    child.waitUntilExit()
  }

  try Installer.runAfterExit(of: child.processIdentifier, ["/usr/bin/touch", marker.path])
  try await Task.sleep(for: .milliseconds(200))
  #expect(child.isRunning)
  #expect(!FileManager.default.fileExists(atPath: marker.path))

  try input.fileHandleForWriting.close()
  child.waitUntilExit()
  for _ in 0..<50 where !FileManager.default.fileExists(atPath: marker.path) {
    try await Task.sleep(for: .milliseconds(100))
  }
  #expect(FileManager.default.fileExists(atPath: marker.path))
}

@Test func keepsRecoveryCopiesAfterTheirOwnerExits() throws {
  let root = try temporaryFolder()
  defer { Installer.remove(root) }
  let folder = root.appending(path: "\(Installer.stagingPrefix)7-\(try exitedPID())-deadbeef")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  let app = folder.appending(path: "Baby.app")
  try Data("previous version".utf8).write(to: app)
  try Data().write(to: folder.appending(path: "recovery-required"))
  Installer.removeLeftovers(in: root)
  #expect(try Data(contentsOf: app) == Data("previous version".utf8))
}

@Test func removesRecoveryCopiesOnceTheInstalledBabyHasLaunched() throws {
  let root = try temporaryFolder()
  defer { Installer.remove(root) }
  let installed = root.appending(path: "Baby.app")
  let contents = installed.appending(path: "Contents")
  try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
  try PropertyListSerialization.data(
    fromPropertyList: ["CFBundleVersion": "8"], format: .xml, options: 0
  ).write(to: contents.appending(path: "Info.plist"))
  let folder = root.appending(path: "\(Installer.stagingPrefix)7-\(try exitedPID())-deadbeef")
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
  let ditto = Process()
  ditto.executableURL = URL(filePath: "/usr/bin/ditto")
  ditto.arguments = [
    "-c", "-k", "--sequesterRsrc", "--keepParent", root.appending(path: "source/Baby.app").path,
    zip.path,
  ]
  try ditto.run()
  ditto.waitUntilExit()
  #expect(ditto.terminationStatus == 0)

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
  let fd = open(leakedFile.path, O_RDONLY)
  #expect(fd >= 3)
  defer { close(fd) }
  _ = fcntl(fd, F_SETFD, 0)

  let out = root.appending(path: "result")
  try Installer.runAfterExit(
    of: try exitedPID(),
    ["/bin/sh", "-c", "if (exec <&\"$1\") 2>/dev/null; then echo leaked; else echo closed; fi >\"$2\"", "probe", String(fd), out.path])
  for _ in 0..<50 where !FileManager.default.fileExists(atPath: out.path) {
    try await Task.sleep(for: .milliseconds(50))
  }
  #expect(try String(contentsOf: out, encoding: .utf8) == "closed\n")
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
