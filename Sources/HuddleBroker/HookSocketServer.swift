import Darwin
import Foundation
import HuddleCore

public enum SocketError: Error, Equatable {
  case pathTooLong
  case alreadyRunning
  case system(String, Int32)
}

/// The unix socket that hook shims connect to. One connection is one request, and a reply can only go to the
/// connection it names. A frame is a 4-byte big-endian length and that many bytes. Before its frame the server sends
/// one byte that says "a person will see this". A hook that does not get it soon leaves, so an app that hangs cannot
/// hold up a run that nobody watches.
final class HookSocketServer: @unchecked Sendable {
  enum Event: Sendable {
    case request(RequestID, Data)
    case closed(RequestID)
  }

  private final class Client {
    let fd: Int32
    let source: DispatchSourceRead
    var buffer = Data()
    var delivered = false
    var held = false
    init(fd: Int32, source: DispatchSourceRead) {
      self.fd = fd
      self.source = source
    }
  }

  let events: AsyncStream<Event>
  private let continuation: AsyncStream<Event>.Continuation
  private let path: String
  // Everything below is touched on this queue only, which is what makes @unchecked Sendable true.
  private let queue = DispatchQueue(label: "huddle.socket")
  private var listener: DispatchSourceRead?
  /// Locked for as long as we run, so two copies can never take the socket from each other.
  private var lock: Int32 = -1
  private var clients: [RequestID: Client] = [:]
  private let maxFrame = 64 << 20

  init(path: String) {
    self.path = path
    (events, continuation) = AsyncStream.makeStream()
  }

  func start() throws {
    try queue.sync {
      let lock = open(path + ".lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
      guard lock >= 0 else { throw SocketError.system("open", errno) }
      guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
        Darwin.close(lock)
        throw SocketError.alreadyRunning
      }
      self.lock = lock
      unlink(path)
      let fd = socket(AF_UNIX, SOCK_STREAM, 0)
      guard fd >= 0 else { throw SocketError.system("socket", errno) }
      do {
        try withSocketAddress(path) { address, length in
          if bind(fd, address, length) != 0 { throw SocketError.system("bind", errno) }
        }
        if chmod(path, 0o600) != 0 { throw SocketError.system("chmod", errno) }
        if listen(fd, 64) != 0 { throw SocketError.system("listen", errno) }
      } catch {
        Darwin.close(fd)
        throw error
      }
      configure(fd)
      let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
      source.setEventHandler { [weak self] in self?.accept(from: fd) }
      source.setCancelHandler { Darwin.close(fd) }
      source.resume()
      listener = source
    }
  }

  /// Tells the hook that its request is on screen and that waiting is worth it.
  func hold(_ id: RequestID) {
    queue.sync {
      guard let client = clients[id], !client.held else { return }
      client.held = true
      // One byte always fits in an empty socket buffer. If the hook is gone, its close event says so.
      _ = send(client.fd, [Self.heldMark], 1, 0)
    }
  }

  private static let heldMark: UInt8 = 1

  /// Writes the decision and closes. False when the hook is already gone, in which case nothing reached Claude.
  func reply(_ id: RequestID, _ bytes: Data) -> Bool {
    queue.sync {
      guard let client = clients[id] else { return false }
      defer { drop(id) }
      var size = UInt32(bytes.count).bigEndian
      let frame = (client.held ? Data() : Data([Self.heldMark])) + Data(bytes: &size, count: 4) + bytes
      return frame.withUnsafeBytes { raw in
        var sent = 0
        while sent < raw.count {
          let count = send(client.fd, raw.baseAddress! + sent, raw.count - sent, 0)
          if count > 0 {
            sent += count
          } else if errno == EAGAIN {
            var poller = pollfd(fd: client.fd, events: Int16(POLLOUT), revents: 0)
            if poll(&poller, 1, 2000) <= 0 { return false }
          } else if errno != EINTR {
            return false
          }
        }
        return true
      }
    }
  }

  /// Closes without a byte, which tells the hook to stay silent.
  func close(_ id: RequestID) { queue.sync { drop(id) } }

  func stop() {
    queue.sync {
      guard let listener else { return }
      listener.cancel()
      self.listener = nil
      unlink(path)
      Darwin.close(lock)
      lock = -1
      clients.keys.forEach(drop)
      continuation.finish()
    }
  }

  private func accept(from listener: Int32) {
    while true {
      let fd = Darwin.accept(listener, nil, nil)
      if fd < 0 { return }
      var user = uid_t()
      var group = gid_t()
      guard getpeereid(fd, &user, &group) == 0, user == getuid() else {
        Darwin.close(fd)
        continue
      }
      configure(fd)
      let id = RequestID()
      let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
      source.setEventHandler { [weak self] in self?.receive(id) }
      source.setCancelHandler { Darwin.close(fd) }
      clients[id] = Client(fd: fd, source: source)
      source.resume()
    }
  }

  private func receive(_ id: RequestID) {
    guard let client = clients[id] else { return }
    var chunk = [UInt8](repeating: 0, count: 65536)
    while true {
      let count = read(client.fd, &chunk, chunk.count)
      if count < 0 && errno == EINTR { continue }
      if count < 0 && errno == EAGAIN { break }
      guard count > 0 else {
        drop(id)
        if client.delivered { continuation.yield(.closed(id)) }
        return
      }
      if !client.delivered { client.buffer.append(contentsOf: chunk[..<count]) }
    }
    guard !client.delivered, client.buffer.count >= 4 else { return }
    let size = client.buffer.prefix(4).reduce(0) { $0 << 8 | Int($1) }
    if size > maxFrame { return drop(id) }
    guard client.buffer.count >= 4 + size else { return }
    client.delivered = true
    continuation.yield(.request(id, Data(client.buffer.dropFirst(4).prefix(size))))
    client.buffer = Data()
  }

  private func drop(_ id: RequestID) {
    clients.removeValue(forKey: id)?.source.cancel()
  }

  private func configure(_ fd: Int32) {
    var on: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    _ = fcntl(fd, F_SETFL, O_NONBLOCK)
    // A child process that inherited a connection would keep its hook waiting after we are gone.
    _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
  }
}

/// True when a broker answers on this path. A file left by a crash does not.
func connectsTo(_ path: String) -> Bool {
  let fd = socket(AF_UNIX, SOCK_STREAM, 0)
  guard fd >= 0 else { return false }
  defer { close(fd) }
  return (try? withSocketAddress(path) { connect(fd, $0, $1) == 0 }) ?? false
}

func withSocketAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> T) throws -> T {
  var address = sockaddr_un()
  address.sun_family = sa_family_t(AF_UNIX)
  let bytes = Array(path.utf8) + [0]
  guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw SocketError.pathTooLong }
  withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
  return try withUnsafePointer(to: &address) {
    try $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      try body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
    }
  }
}
