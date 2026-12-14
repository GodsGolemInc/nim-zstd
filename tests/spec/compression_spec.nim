## E テスト (外部仕様): zstd による圧縮 (zstd 1.5.7 の C の源を実行ファイルに組み込む。vendor/zstd)
## 仕様 ID は ZST-nn。

import std/[unittest, random]
import ../../src/nim_zstd

template expectCode(expected: set[CompressionErrorCode], body: untyped) =
  var raised = false
  try:
    body
  except CompressionError as e:
    raised = true
    check e.code in expected
  check raised

proc randomBytes(n: int, seed: int64): seq[byte] =
  var rng = initRand(seed)
  result = newSeq[byte](n)
  for i in 0 ..< n:
    result[i] = byte(rng.rand(255))

proc repetitive(n: int): seq[byte] =
  const phrase = "FUKAI-VOICE-RECORDING silence silence "
  result = newSeq[byte](n)
  for i in 0 ..< n:
    result[i] = byte(phrase[i mod phrase.len])

# SPEC: ZST-01
suite "ZST-01 圧縮して戻したバイト列は元と一致する":
  test "Given 空、1 バイト、圧縮できない 64 KiB、繰り返しの多い 4 MiB, When 圧縮して戻す, Then 元と一致する":
    for data in [newSeq[byte](), @[0x7F'u8], randomBytes(65536, 20261015), repetitive(4 * 1024 * 1024)]:
      check zstdDecompress(zstdCompress(data)) == data

  test "Given 繰り返しの多いデータ, When 圧縮する, Then 短くなり、zstd の枠 (magic 28 B5 2F FD) で始まる":
    let data = repetitive(100_000)
    let frame = zstdCompress(data)
    check frame.len < data.len div 10
    check frame[0 .. 3] == @[0x28'u8, 0xB5, 0x2F, 0xFD]

  test "Given 圧縮の段 1 と 22, When 圧縮して戻す, Then どちらも元と一致する":
    let data = repetitive(50_000)
    check zstdDecompress(zstdCompress(data, level = 1)) == data
    check zstdDecompress(zstdCompress(data, level = 22)) == data

  test "Given zstd 1.5.7 のコマンド (zstd -3 --check) が作った枠, When 戻す, Then 元の文字列と一致する":
    let frame = @[0x28'u8, 0xb5, 0x2f, 0xfd, 0x24, 0x29, 0xa5, 0x00, 0x00, 0x70, 0x74,
                  0x61, 0x6d, 0x61, 0x79, 0x75, 0x72, 0x61, 0x20, 0x7a, 0x73, 0x74,
                  0x64, 0x20, 0x01, 0x00, 0x11, 0x4e, 0x25, 0x40, 0x3b, 0xeb, 0xf1]
    var expected: seq[byte]
    for c in "tamayura zstd tamayura zstd tamayura zstd":
      expected.add byte(c)
    check zstdDecompress(frame) == expected

# SPEC: ZST-02
suite "ZST-02 壊れた圧縮のデータは例外。違うバイト列を返さない":
  test "Given 圧縮した枠のどの 1 バイトを変えても, When 戻す, Then CompressionError":
    let frame = zstdCompress(repetitive(3000))
    for at in 0 ..< frame.len:
      var altered = frame
      altered[at] = altered[at] xor 0x01
      expectCode({ceCorruptedData, ceInvalidArgument}):
        discard zstdDecompress(altered)

  test "Given 切り詰めた枠、後ろに余りのある枠、zstd でないバイト列, When 戻す, Then CompressionError (ceCorruptedData)":
    let frame = zstdCompress(repetitive(3000))
    expectCode({ceCorruptedData}): discard zstdDecompress(frame[0 ..< frame.len - 1])
    expectCode({ceCorruptedData}): discard zstdDecompress(frame & frame)
    expectCode({ceCorruptedData}): discard zstdDecompress(@[1'u8, 2, 3, 4, 5, 6, 7, 8])
    expectCode({ceCorruptedData}): discard zstdDecompress(newSeq[byte]())

# SPEC: ZST-03
suite "ZST-03 範囲外の指定は例外":
  test "Given 段が 1〜22 の外, When 圧縮する, Then CompressionError (ceInvalidArgument)":
    expectCode({ceInvalidArgument}): discard zstdCompress(@[1'u8], level = 0)
    expectCode({ceInvalidArgument}): discard zstdCompress(@[1'u8], level = 23)

  test "Given 戻した大きさが上限を超える枠, When 戻す, Then 確保せずに CompressionError (ceInvalidArgument)":
    let frame = zstdCompress(repetitive(10_000))
    expectCode({ceInvalidArgument}): discard zstdDecompress(frame, maxSize = 9_999)
    check zstdDecompress(frame, maxSize = 10_000) == repetitive(10_000)

# SPEC: ZST-04
suite "ZST-04 組み込んだ zstd の版は外から確かめられる":
  test "Given 組み込んだ zstd, When 版を尋ねる, Then 取り込んだ 1.5.7 である":
    check zstdVersion() == "1.5.7"

# SPEC: ZST-05
suite "ZST-05 大きさを書いていない枠は、使い手が知る大きさで戻す":
  # `printf '%s' "$text" | zstd -q -19`: 標準入力から流すと、枠は内容の大きさを書かない
  # (GDAL が書く TIFF のタイルと同じ形)。zstd 1.5.7 のコマンドが作った。
  const streamedText = "zstd fixture payload, repeated repeated repeated repeated repeated"
  let streamed = @[0x28'u8, 0xb5, 0x2f, 0xfd, 0x04, 0x68, 0x2d, 0x01, 0x00, 0xf8, 0x7a, 0x73,
                   0x74, 0x64, 0x20, 0x66, 0x69, 0x78, 0x74, 0x75, 0x72, 0x65, 0x20, 0x70,
                   0x61, 0x79, 0x6c, 0x6f, 0x61, 0x64, 0x2c, 0x20, 0x72, 0x65, 0x70, 0x65,
                   0x61, 0x74, 0x65, 0x64, 0x20, 0x01, 0x00, 0x23, 0x59, 0x9c, 0xf1, 0xd2,
                   0xd2, 0xc1]
  var streamedBytes: seq[byte]
  for c in streamedText:
    streamedBytes.add byte(c)

  test "Given 大きさを書いていない枠, When zstdDecompress で戻す, Then ceUnknownContentSize":
    expectCode({ceUnknownContentSize}): discard zstdDecompress(streamed)

  test "Given 大きさを書いていない枠と正しい大きさ, When zstdDecompressTo で戻す, Then 元と一致する":
    check zstdDecompressTo(streamed, streamedBytes.len) == streamedBytes

  test "Given 大きさを書いていない枠と違う大きさ (0、1 小さい、1 大きい), When 戻す, Then CompressionError (ceCorruptedData)":
    for wrong in [0, streamedBytes.len - 1, streamedBytes.len + 1]:
      expectCode({ceCorruptedData}): discard zstdDecompressTo(streamed, wrong)

  test "Given 大きさを書いている枠, When 同じ大きさで戻す, Then 元と一致し、違う大きさなら ceCorruptedData":
    let data = repetitive(10_000)
    let frame = zstdCompress(data)
    check zstdDecompressTo(frame, data.len) == data
    expectCode({ceCorruptedData}): discard zstdDecompressTo(frame, data.len - 1)
    expectCode({ceCorruptedData}): discard zstdDecompressTo(frame, data.len + 1)

  test "Given 大きさが maxSize を超える指定, When 戻す, Then 確保せずに ceInvalidArgument":
    expectCode({ceInvalidArgument}): discard zstdDecompressTo(streamed, 1_000_000, maxSize = 999_999)

  test "Given 大きさを書いていない枠の切り詰め、後ろの余り、空は CompressionError。1 バイトの書き換えは CompressionError か元と同じバイト列, When 戻す":
    expectCode({ceCorruptedData}): discard zstdDecompressTo(streamed[0 ..< streamed.len - 1], streamedBytes.len)
    expectCode({ceCorruptedData}): discard zstdDecompressTo(streamed & @[0'u8, 1, 2, 3], streamedBytes.len)
    expectCode({ceCorruptedData}): discard zstdDecompressTo(newSeq[byte](), 0)
    # 窓の大きさの 1 バイトは内容に効かないので、書き換えても戻る。そのときも元と同じバイト列である。
    for at in 0 ..< streamed.len:
      var altered = streamed
      altered[at] = altered[at] xor 0x01
      try:
        check zstdDecompressTo(altered, streamedBytes.len) == streamedBytes
      except CompressionError as e:
        check e.code in {ceCorruptedData, ceInvalidArgument}

# SPEC: ZST-06
suite "ZST-06 つないだ枠を、枠ごとに切り分ける":
  test "Given 2 つの枠をつないだバイト列, When 先頭の枠の長さを尋ねる, Then 1 つ目の枠の長さで、そこから 2 つ目の枠が始まる":
    let first = zstdCompress(repetitive(70_000))
    let second = zstdCompress(randomBytes(500, 7))
    let joined = first & second
    check zstdFrameLength(joined) == first.len
    check zstdFrameLength(joined.toOpenArray(first.len, joined.high)) == second.len
    check zstdDecompress(joined[first.len .. ^1]) == randomBytes(500, 7)
    check zstdFrameLength(first & @[0'u8, 1, 2]) == first.len

  test "Given 途中で切れた枠、zstd でないバイト列、空, When 長さを尋ねる, Then CompressionError (ceCorruptedData)":
    let frame = zstdCompress(repetitive(10_000))
    expectCode({ceCorruptedData}): discard zstdFrameLength(frame[0 ..< frame.len - 1])
    expectCode({ceCorruptedData}): discard zstdFrameLength(randomBytes(64, 3))
    expectCode({ceCorruptedData}): discard zstdFrameLength(newSeq[byte]())

