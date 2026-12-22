import "io" for Directory
import "os" for Process

for (tool in ["hsharp", "socat"]) {
  if (Process.exec("sh", ["-c", "command -v %(tool) >/dev/null"]) != 0) {
    System.print("Blad: brak '%(tool)' w PATH")
    Process.exit(2)
  }
}

var files = Process.arguments
if (files.count == 0) {
  files = Directory.list("src").where {|n| n.endsWith("_test.h#") }.map {|n| "src/" + n }.toList
  // List.sort nie porownuje napisow, wiec sortujemy po bajtach.
  files.sort {|a, b|
    var x = a.bytes
    var y = b.bytes
    var i = 0
    while (i < x.count && i < y.count && x[i] == y[i]) i = i + 1
    if (i == x.count || i == y.count) return x.count < y.count
    return x[i] < y[i]
  }
}

var failed = []
for (file in files) {
  System.print("\n=== %(file) ===")
  if (Process.exec("hsharp", ["test", file]) != 0) failed.add(file)
}

System.print("\nPliki testow: %(files.count), z bledami: %(failed.count)")
for (file in failed) System.print("  BLAD: %(file)")
Process.exit(failed.count == 0 ? 0 : 1)
