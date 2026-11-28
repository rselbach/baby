import Darwin
import Foundation

/// Sends requests to a running Baby.
public enum ControlClient {
  /// Sends `request` to the Baby listening at `url` and returns its reply.
  /// Throws ``ControlError/notRunning`` when nothing is listening and
  /// ``ControlError/busy`` when Baby turns the connection away.
  public static func send(
    _ request: ControlRequest, to url: URL = ControlSocket.defaultURL
  ) throws -> ControlResponse {
    let fd = try makeSocket()
    defer { close(fd) }
    try configure(fd, timeout: 10)
    let failure = try withAddress(url.path) { connect(fd, $0, $1) == 0 ? 0 : errno }
    switch failure {
    case 0:
      break
    case ENOENT, ECONNREFUSED:
      throw ControlError.notRunning
    default:
      throw ControlError.system("connect", failure)
    }
    do {
      try writeMessage(fd, ControlCoding.encoder().encode(request))
    } catch ControlError.system(_, let code) where code == EPIPE {
      // a busy Baby answers and hangs up without reading; its reply is
      // still waiting to be read
    }
    let reply = try readMessage(fd)
    let response: ControlResponse
    do {
      response = try ControlCoding.decoder().decode(ControlResponse.self, from: reply)
    } catch {
      throw ControlError.badMessage
    }
    if response.error == ControlError.busy.errorDescription { throw ControlError.busy }
    return response
  }
}
