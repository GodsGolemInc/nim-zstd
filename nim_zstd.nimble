# Package
version       = "0.1.0"
author        = "Gods & Golem, Inc."
description   = "zstd 1.5.7 for Nim: byte compression on the vendored single-file zstd C source, compiled into the program"
license       = "Apache-2.0"
srcDir        = "src"

# Dependencies
requires "nim >= 2.0.0"
# No other dependency: zstd is compiled in from vendor/zstd (see NOTICE), no
# libzstd is loaded from the machine.

task test, "Run the tests":
  for name in ["compression"]:
    exec "nim c -r --mm:orc --hints:off -d:debug tests/spec/" & name & "_spec.nim"
