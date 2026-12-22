import "io" for Stdin, Stdout, File, FileFlags
import "os" for Process

var LIMIT = 4 * 1024 * 1024
// base64("hackeros-builder:tok")
var BASIC = "Basic aGFja2Vyb3MtYnVpbGRlcjp0b2s="

var sh = Fn.new {|cmd, args| Process.exec("sh", ["-c", cmd, "sh"] + args) }

var args = Process.arguments

if (args.count == 4 && args[0] == "start") {
  var port = args[1]
  var mode = args[2]
  var state = "/tmp/hosb-mock-%(port)"
  var server = "socat TCP-LISTEN:%(port),bind=127.0.0.1,reuseaddr,fork " +
      "EXEC:'wren tests/mock_registry.wren handle %(port) %(mode) %(state)'"
  var rc = sh.call("rm -rf \"$1\" && mkdir -p \"$1/uploads\" \"$1/blobs\" \"$1/manifests\" && " +
      "{ %(server) >/dev/null 2>&1 & echo $! > \"$2\"; }", [state, args[3]])
  Process.exit(rc)
}

if (args.count != 4 || args[0] != "handle") {
  System.print("uzycie: wren tests/mock_registry.wren start PORT bearer|basic|flaky PIDFILE")
  Process.exit(2)
}

var port = args[1]
var mode = args[2]
var state = args[3]

// ---------- zadanie ----------
var buf = ""
while (!buf.contains("\r\n\r\n")) buf = buf + Stdin.read()
var headEnd = buf.indexOf("\r\n\r\n")
var lines = buf[0...headEnd].split("\r\n")
var pending = buf[(headEnd + 4)..-1]

var requestLine = lines[0].split(" ")
var method = requestLine[0]
var target = requestLine[1].split("?")
var path = target[0]
var query = target.count > 1 ? target[1] : ""

var headers = {}
for (line in lines.skip(1)) {
  var colon = line.indexOf(":")
  if (colon > 0) {
    var name = line[0...colon].bytes.map {|b|
      return String.fromByte(b >= 65 && b <= 90 ? b + 32 : b)
    }.join()
    headers[name] = line[(colon + 1)..-1].trim()
  }
}
var length = headers.containsKey("content-length") ? Num.fromString(headers["content-length"]) : 0

if (headers["expect"] == "100-continue") {
  System.write("HTTP/1.1 100 Continue\r\n\r\n")
  Stdout.flush()
}

// Tresc zadania dopisywana na koniec pliku `file` (strumieniowo, binarnie).
var receive = Fn.new {|file|
  var flags = FileFlags.writeOnly | FileFlags.create
  File.openWithFlags(file, flags) {|out|
    var offset = out.size
    var left = length
    var chunk = pending
    while (left > 0) {
      if (chunk.bytes.count == 0) chunk = Stdin.read()
      var n = chunk.bytes.count
      out.writeBytes(chunk, offset)
      offset = offset + n
      left = left - n
      chunk = ""
    }
  }
}

// ---------- odpowiedz ----------
var head = Fn.new {|code, size, extra|
  System.write("HTTP/1.1 %(code) Mock\r\nContent-Length: %(size)\r\nConnection: close\r\n%(extra)\r\n")
  Stdout.flush()
}

var reply = Fn.new {|code, body, extra|
  head.call(code, body.bytes.count, extra)
  if (method != "HEAD") System.write(body)
  Stdout.flush()
}

var replyFile = Fn.new {|file|
  head.call(200, File.size(file), "")
  if (method != "HEAD") Process.exec("cat", [file])
}

var finish = Fn.new {|code, body, extra|
  reply.call(code, body, extra)
  Process.exit(0)
}

// Odpowiedz bledem dopiero po odebraniu calej tresci (inaczej curl dostaje reset).
var drain = Fn.new { receive.call("/dev/null") }

// ---------- autoryzacja ----------
if (path == "/token") {
  if (headers["authorization"] != BASIC) finish.call(401, "bad token", "")
  finish.call(200, "{\"token\":\"secret\"}", "")
}

var wanted = mode == "basic" ? BASIC : "Bearer secret"
if (headers["authorization"] != wanted) {
  var challenge = mode == "basic" ? "Basic realm=\"mock\"" :
      "Bearer realm=\"http://127.0.0.1:%(port)/token\",service=\"mock\""
  drain.call()
  finish.call(401, "unauthorized", "WWW-Authenticate: %(challenge)\r\n")
}

if (path == "/v2/") finish.call(200, "", "")

// /v2/<repo>/{manifests,blobs}/<klucz> oraz /v2/<repo>/blobs/uploads/[id]
var parts = path[4..-1].split("/")
var key = parts[-1]
var kind = parts[-2]
var manifest = Fn.new {
  return "%(state)/manifests/%(parts[0..-3].join("_"))__%(key)"
}

if (method == "GET" || method == "HEAD") {
  var file = null
  if (kind == "manifests") file = manifest.call()
  if (kind == "blobs") file = "%(state)/blobs/%(key.replace("sha256:", ""))"
  if (file != null && File.exists(file)) {
    replyFile.call(file)
    Process.exit(0)
  }
  finish.call(404, "not found", "")
}

if (method == "POST") {
  drain.call()
  var id = "u%(Process.pid)"
  File.create("%(state)/uploads/%(id)") {|f| }
  finish.call(202, "", "Location: %(path)%(id)\r\n")
}

var upload = "%(state)/uploads/%(key)"

if (method == "PATCH") {
  if (headers.containsKey("content-range") && length > LIMIT) {
    drain.call()
    finish.call(416, "{\"errors\":[{\"code\":\"REQUESTED_RANGE_NOT_SATISFIABLE\"}]}", "")
  }
  receive.call(upload)
  finish.call(202, "", "Location: %(path)\r\n")
}

if (method == "PUT") {
  if (kind == "manifests") {
    receive.call(manifest.call())
    finish.call(201, "", "")
  }
  var marker = "%(state)/failed"
  if (mode == "flaky" && !File.exists(marker)) {
    File.create(marker) {|f| }
    drain.call()
    finish.call(503, "try again", "")
  }
  if (!File.exists(upload)) {
    drain.call()
    finish.call(404, "unknown upload", "")
  }
  receive.call(upload)
  var hex = null
  for (param in query.split("&")) {
    if (param.startsWith("digest=")) hex = param[7..-1].replace("\%3A", ":").replace("sha256:", "")
  }
  var rc = sh.call("echo \"$1  $2\" | sha256sum -c --status && mv \"$2\" \"$3\"",
      [hex, upload, "%(state)/blobs/%(hex)"])
  if (rc != 0) finish.call(400, "digest mismatch", "")
  finish.call(201, "", "")
}

finish.call(405, "method not allowed", "")
