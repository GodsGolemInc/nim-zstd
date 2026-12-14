## zstd compression through the zstd C source compiled into the program.
##
## The single-file zstd 1.5.7 (vendor/zstd/zstd.c, see NOTICE) is compiled in
## with `{.compile.}`: no libzstd is loaded from the machine, so the code that
## runs is the code that was reviewed and hashed. The system libzstd was not
## kept as a second path: a program whose compression depends on what each
## machine has installed cannot be signed as one thing.
##
## Frames carry their content size and a content checksum, so a damaged frame
## raises instead of decompressing to other bytes.
##
## Compressing before encrypting lets the ciphertext length reveal how
## compressible the plaintext was (the CRIME kind of leak). This package does
## not decide that for its user.
##
## License: zstd is dual-licensed BSD (3-clause) OR GPLv2; it is used here
## under the BSD license only.

import std/os

const
  vendorDir = currentSourcePath().parentDir / ".." / "vendor" / "zstd"
  optimize = "-O3"

{.compile(vendorDir / "zstd.c", optimize).}

type
  CompressionErrorCode* = enum
    ceInvalidArgument   ## level or size limit outside its range
    ceCorruptedData     ## not one whole, intact zstd frame
    ceUnknownContentSize ## the frame does not state its content size; see `zstdDecompressTo`
    ceAllocationFailed  ## zstd could not allocate its context

  CompressionError* = object of CatchableError
    code*: CompressionErrorCode

const
  MinLevel* = 1
  MaxLevel* = 22
  DefaultLevel* = 3
  DefaultMaxSize* = 256 * 1024 * 1024
    ## Largest content size `zstdDecompress` allocates unless told otherwise
  ZstdContentSizeUnknown = high(uint64)       # ZSTD_CONTENTSIZE_UNKNOWN
  ZstdContentSizeError = high(uint64) - 1     # ZSTD_CONTENTSIZE_ERROR
  ZstdCompressionLevel = 100.cint             # ZSTD_c_compressionLevel
  ZstdChecksumFlag = 201.cint                 # ZSTD_c_checksumFlag

# An `openArray[byte]` parameter is the C pair (pointer, length) (`NI` is as wide as
# `size_t` where Nim runs), so no call below needs `addr`, `unsafeAddr` or `cast`.
proc zstdCompressBound(srcSize: csize_t): csize_t
  {.importc: "ZSTD_compressBound", cdecl, raises: [].}
proc zstdIsError(code: csize_t): cuint
  {.importc: "ZSTD_isError", cdecl, raises: [].}
proc zstdGetErrorName(code: csize_t): cstring
  {.importc: "ZSTD_getErrorName", cdecl, raises: [].}
proc zstdCreateCCtx(): pointer
  {.importc: "ZSTD_createCCtx", cdecl, raises: [].}
proc zstdFreeCCtx(cctx: pointer): csize_t
  {.importc: "ZSTD_freeCCtx", cdecl, raises: [].}
proc zstdSetParameter(cctx: pointer, param: cint, value: cint): csize_t
  {.importc: "ZSTD_CCtx_setParameter", cdecl, raises: [].}
proc zstdCompress2(cctx: pointer, dst: var openArray[byte],
                   src: openArray[byte]): csize_t
  {.importc: "ZSTD_compress2", cdecl, raises: [].}
proc zstdDecompressC(dst: var openArray[byte], src: openArray[byte]): csize_t
  {.importc: "ZSTD_decompress", cdecl, raises: [].}
proc zstdFrameContentSize(src: openArray[byte]): culonglong
  {.importc: "ZSTD_getFrameContentSize", cdecl, raises: [].}
proc zstdFindFrameCompressedSize(src: openArray[byte]): csize_t
  {.importc: "ZSTD_findFrameCompressedSize", cdecl, raises: [].}
proc zstdVersionString(): cstring
  {.importc: "ZSTD_versionString", cdecl, raises: [].}

proc fail(code: CompressionErrorCode, msg: string): ref CompressionError =
  (ref CompressionError)(code: code, msg: msg)

proc zstdVersion*(): string {.raises: [].} =
  ## The version of the zstd compiled in, e.g. "1.5.7".
  $zstdVersionString()

proc zstdCompress*(data: seq[byte], level: int = DefaultLevel): seq[byte]
    {.raises: [CompressionError].} =
  ## One zstd frame holding `data`, with its content size and checksum.
  ## Raises CompressionError: ceInvalidArgument (level outside 1 .. 22),
  ## ceAllocationFailed.
  if level < MinLevel or level > MaxLevel:
    raise fail(ceInvalidArgument, "Level must be " & $MinLevel & " .. " & $MaxLevel)
  let cctx = zstdCreateCCtx()
  if cctx.isNil:
    raise fail(ceAllocationFailed, "ZSTD_createCCtx failed")
  var failure: ref CompressionError = nil
  try:
    for (param, value) in [(ZstdCompressionLevel, cint(level)), (ZstdChecksumFlag, 1.cint)]:
      let code = zstdSetParameter(cctx, param, value)
      if zstdIsError(code) != 0:
        raise fail(ceInvalidArgument, "ZSTD_CCtx_setParameter: " & $zstdGetErrorName(code))
    result = newSeq[byte](int(zstdCompressBound(csize_t(data.len))))
    let written = zstdCompress2(cctx, result, data)
    if zstdIsError(written) != 0:
      raise fail(ceCorruptedData, "ZSTD_compress2: " & $zstdGetErrorName(written))
    result.setLen(int(written))
  except CompressionError as e:
    failure = e
  # Free the context on both paths; the first failure is the one reported.
  let freed = zstdFreeCCtx(cctx)
  if not failure.isNil:
    raise failure
  if zstdIsError(freed) != 0:
    raise fail(ceInvalidArgument, "ZSTD_freeCCtx: " & $zstdGetErrorName(freed))

proc decompressInto(frame: seq[byte], size: int): seq[byte]
    {.raises: [CompressionError].} =
  ## `frame` must hold exactly `size` bytes of content.
  result = newSeq[byte](size)
  # A one-byte buffer, offered as zero bytes of room, keeps the pointer valid
  # when the content is empty.
  var empty = newSeq[byte](1)
  let got =
    if result.len == 0: zstdDecompressC(toOpenArray(empty, 0, -1), frame)
    else: zstdDecompressC(result, frame)
  if zstdIsError(got) != 0:
    raise fail(ceCorruptedData, "ZSTD_decompress: " & $zstdGetErrorName(got))
  if uint64(got) != uint64(size):
    raise fail(ceCorruptedData, "zstd frame content size does not match")

proc zstdDecompress*(frame: seq[byte], maxSize: Natural = DefaultMaxSize): seq[byte]
    {.raises: [CompressionError].} =
  ## The bytes held by exactly one whole zstd frame (as written by
  ## `zstdCompress`). Raises CompressionError: ceCorruptedData (not one intact
  ## frame: bad magic, truncated, trailing bytes, checksum mismatch),
  ## ceUnknownContentSize (a streamed frame; use `zstdDecompressTo`),
  ## ceInvalidArgument (content size above `maxSize`; nothing is allocated).
  let declared = uint64(zstdFrameContentSize(frame))
  if declared == ZstdContentSizeError:
    raise fail(ceCorruptedData, "Not a zstd frame")
  if declared == ZstdContentSizeUnknown:
    raise fail(ceUnknownContentSize, "zstd frame does not state its content size")
  if declared > uint64(maxSize):
    raise fail(ceInvalidArgument,
      "zstd frame holds " & $declared & " bytes, above the limit " & $maxSize)
  decompressInto(frame, int(declared))

proc zstdDecompressTo*(frame: seq[byte], size: Natural,
                       maxSize: Natural = DefaultMaxSize): seq[byte]
    {.raises: [CompressionError].} =
  ## The content of exactly one whole zstd frame whose content the caller
  ## knows to be `size` bytes, whether or not the frame states its size (a
  ## frame written as a stream, such as a GDAL TIFF tile, does not). Raises
  ## CompressionError: ceCorruptedData (not one intact frame, or its content
  ## is not `size` bytes, or it states another size), ceInvalidArgument
  ## (`size` above `maxSize`; nothing is allocated).
  if size > maxSize:
    raise fail(ceInvalidArgument,
      "expected size " & $size & " is above the limit " & $maxSize)
  let declared = uint64(zstdFrameContentSize(frame))
  if declared == ZstdContentSizeError:
    raise fail(ceCorruptedData, "Not a zstd frame")
  if declared != ZstdContentSizeUnknown and declared != uint64(size):
    raise fail(ceCorruptedData,
      "zstd frame holds " & $declared & " bytes, expected " & $size)
  decompressInto(frame, size)

proc zstdFrameLength*(bytes: openArray[byte]): int {.raises: [CompressionError].} =
  ## The length in bytes of the one zstd frame `bytes` starts with; what
  ## follows it (another frame, anything) is not looked at. For cutting
  ## frames written one after another into single frames. Raises
  ## CompressionError (ceCorruptedData) when `bytes` does not start with a
  ## whole frame.
  if bytes.len == 0:
    raise fail(ceCorruptedData, "No zstd frame in no bytes")
  let n = zstdFindFrameCompressedSize(bytes)
  if zstdIsError(n) != 0:
    raise fail(ceCorruptedData, "ZSTD_findFrameCompressedSize: " & $zstdGetErrorName(n))
  int(n)
