# nim-zstd

バイト列の圧縮（zstd）を Nim から呼ぶ。計算は、取り込んだ zstd 1.5.7 の C が行う。ここにあるのは呼び口だけである。

## 取り込んだもの

- zstd **v1.5.7**（2025-02-19）の 1 ファイル版 `vendor/zstd/zstd.c`（無編集、SHA-256 は [NOTICE](NOTICE)）
- ライセンス: zstd は BSD（3 条項）と GPLv2 の二重。ここでは BSD だけで使う。文は `vendor/zstd/LICENSE`
- プログラムに組み込む（`{.compile.}`）。機械の libzstd は読まない。実行ファイルが 2.1MiB の C を 1 回コンパイルする

## 使い方

```nim
import nim_zstd

let frame = zstdCompress(data)               # 段 1〜22、既定 3。内容の大きさと checksum を持つ 1 つの枠
let back = zstdDecompress(frame)             # 壊れた枠は CompressionError。違うバイト列は返さない
let limited = zstdDecompress(frame, maxSize = 1_000_000)  # 戻す大きさの上限（既定 256 MiB）。超えるなら確保せずに失敗
echo zstdVersion()                           # "1.5.7"
```

失敗は `CompressionError`（`code`: `ceInvalidArgument`、`ceCorruptedData`、`ceAllocationFailed`）。

## 範囲

圧縮するかどうかは使い手が中身の種類ごとに選ぶ。暗号化の前に圧縮すると暗号文の長さが漏れる（CRIME 型）。このパッケージは暗号を知らないので、その規則は使い手の側の仕様で決める。

## 試す

```sh
nimble --useSystemNim test
```

