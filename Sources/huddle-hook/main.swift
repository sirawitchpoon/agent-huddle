// The PermissionRequest hook. It passes Claude's request to the Agent Huddle app and prints the app's answer.
//
// Whatever goes wrong, it prints nothing and exits 0. Claude then acts as if there were no hook, and its own prompt
// decides. So this file has no error messages, and it uses only Darwin because Foundation slows down the start.
import Darwin

func leave() -> Never { _exit(0) }

func seconds() -> Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1e9 }

/// Waits until `fd` is ready. Leaves at the deadline, or when Claude is gone and nobody is left to read the answer.
func wait(_ fd: Int32, _ events: Int32, until deadline: Double, parent: pid_t) {
  while true {
    let left = deadline - seconds()
    if left <= 0 || getppid() != parent { leave() }
    var poller = pollfd(fd: fd, events: Int16(events), revents: 0)
    let ready = poll(&poller, 1, Int32(min(left, 2) * 1000) + 1)
    if ready > 0 { return }
    if ready < 0 && errno != EINTR { leave() }
  }
}

func run() -> Never {
  // Claude sends SIGTERM when its own prompt was answered or the session ends.
  for number in [SIGTERM, SIGINT, SIGHUP] { signal(number) { _ in _exit(0) } }
  signal(SIGPIPE, SIG_IGN)

  let parent = getppid()
  var maxWait = 3590.0
  if let flag = CommandLine.arguments.firstIndex(of: "--max-wait"), flag + 1 < CommandLine.arguments.count,
    let value = Double(CommandLine.arguments[flag + 1]), value >= 0, value <= 86400
  {
    maxWait = value
  }
  let deadline = seconds() + maxWait
  /// The app says within this time whether a person will see the request. It may have to ask `claude` first.
  let patience = 8.0

  var path: String
  if let custom = getenv("HUDDLE_SOCKET") {
    path = String(cString: custom)
  } else if let home = getenv("HOME") {
    path = String(cString: home) + "/Library/Application Support/AgentHuddle/broker.sock"
  } else {
    leave()
  }

  var chunk = [UInt8](repeating: 0, count: 65536)

  /// Appends what is available. False at the end of the stream.
  func receive(_ fd: Int32, into data: inout [UInt8], atMost limit: Int = 65536, until end: Double) -> Bool {
    wait(fd, POLLIN, until: end, parent: parent)
    let count = read(fd, &chunk, limit)
    if count > 0 { data += chunk[..<count] }
    if count < 0 && errno != EINTR && errno != EAGAIN { leave() }
    return count != 0
  }

  // Read all of stdin before connecting, so Claude never gets a broken pipe from a hook that left early.
  var request: [UInt8] = []
  while receive(STDIN_FILENO, into: &request, until: deadline) {}
  if request.isEmpty || request.count > 64 << 20 { leave() }

  let connection = socket(AF_UNIX, SOCK_STREAM, 0)
  var address = sockaddr_un()
  address.sun_family = sa_family_t(AF_UNIX)
  if connection < 0 || path.utf8.count >= MemoryLayout.size(ofValue: address.sun_path) { leave() }
  withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
  _ = fcntl(connection, F_SETFL, O_NONBLOCK)
  let connected = withUnsafePointer(to: &address) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      connect(connection, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
    }
  }
  if connected != 0 {
    if errno != EINPROGRESS { leave() }
    wait(connection, POLLOUT, until: seconds() + 0.15, parent: parent)
  }

  let size = request.count
  let frame = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: size >> $0) } + request
  let answerBy = min(deadline, seconds() + patience)
  var sent = 0
  while sent < frame.count {
    wait(connection, POLLOUT, until: answerBy, parent: parent)
    let count = frame.withUnsafeBytes { write(connection, $0.baseAddress! + sent, $0.count - sent) }
    if count > 0 { sent += count } else if errno != EINTR && errno != EAGAIN { leave() }
  }

  // The app closes the connection to say that it has no answer. An incomplete frame counts as none.
  var held: [UInt8] = []
  while held.isEmpty {
    if !receive(connection, into: &held, atMost: 1, until: answerBy) { leave() }
  }

  var reply: [UInt8] = []
  var expected = 4
  while reply.count < expected {
    if !receive(connection, into: &reply, until: deadline) { leave() }
    if reply.count >= 4 { expected = 4 + reply[..<4].reduce(0) { $0 << 8 | Int($1) } }
  }

  // From here the answer is complete, so a late SIGTERM must not cut it in half.
  signal(SIGTERM, SIG_IGN)
  var printed = 4
  while printed < expected {
    let count = reply.withUnsafeBytes { write(STDOUT_FILENO, $0.baseAddress! + printed, expected - printed) }
    if count > 0 {
      printed += count
    } else if errno == EAGAIN {
      wait(STDOUT_FILENO, POLLOUT, until: deadline, parent: parent)
    } else if errno != EINTR {
      leave()
    }
  }
  leave()
}

run()
