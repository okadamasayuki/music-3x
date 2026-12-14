#!/usr/bin/env python3
"""いくつかの教材を順につないで、ひとつの教材(音声・字幕・つながりの控え)を作る。

例: シス単の「単語のみ 1,2」と「単語のみ 3,4,5」をつないで「単語のみ 1〜5」を作る

    python3 tools/combine_decks.py "シス単　単語のみ　1〜5" \
        "シス単　単語のみ　1,2.mp4" "シス単　単語のみ　3,4,5.mp4"

出来るもの(どれも Media フォルダに置く):
    <名前>.m4a         つないだ音声(AAC 128 kbps)
    <名前>.srt         つないだ字幕(後ろの教材の時刻は前の教材の長さだけずらす)
    <名前>.parts.json  元の教材の並び。アプリはこれを見て、覚えた印・できた印を元の教材と共有する

音声の作り方:
    1. 元の音声を Apple の復号器で読み出す(アプリの再生機と同じ復号器なので、字幕の時刻とずれない)
    2. 標本化周波数が違えば、高い方へ Apple の変換器(bats)でそろえる(時刻は変わらない)
    3. つないで、Apple の AAC 符号器で一度だけ符号化する。頭の余白は編集リスト(elst)で示す
       (iTunSMPB だけだと、ffmpeg などは余白の分を時刻に数えてしまう)
    後ろの教材の時刻のずらし幅は、前の教材の標本数 ÷ 標本化周波数(ちょうどの値)。

字幕だけ直したとき(元の教材の字幕を書き換えたとき)は、--srt-only で字幕だけ作り直す。
ずらし幅は <名前>.parts.json に控えてある値を使う。

Media フォルダは Mac 版のもの(~/Library/Application Support/Music3x/Media)。
作ったら iPhone の Documents/Media へも同じ 3 つを置く(devicectl device copy to)。
"""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

DEFAULT_MEDIA = os.path.expanduser("~/Library/Application Support/Music3x/Media")


def probe(path):
    out = subprocess.run(
        ["ffprobe", "-v", "error", "-select_streams", "a:0",
         "-show_entries", "stream=sample_rate,channels", "-of", "json", path],
        check=True, capture_output=True, text=True).stdout
    s = json.loads(out)["streams"][0]
    return int(s["sample_rate"]), int(s["channels"])


def decode(path, rate, work, n):
    """Apple の復号器で読み、rate へそろえた 32bit 浮動小数のステレオ生データにする。標本数を返す。"""
    # 復号と変換は分けて行う。一度に行うと 0.44 標本ずれた(変換を分けると元の波形と 110 dB で一致)
    native = os.path.join(work, f"part{n}-native.caf")
    caf = os.path.join(work, f"part{n}.caf")
    raw = os.path.join(work, f"part{n}.f32")
    subprocess.run(["afconvert", "-f", "caff", "-d", "LEF32", path, native], check=True)
    if probe(path)[0] == rate:
        os.rename(native, caf)
    else:
        subprocess.run(["afconvert", "-f", "caff", "-d", f"LEF32@{rate}",
                        "-r", "127", "--src-complexity", "bats", native, caf], check=True)
        os.remove(native)
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", caf, "-f", "f32le", "-c:a", "pcm_f32le", raw],
                   check=True)
    os.remove(caf)
    return raw, os.path.getsize(raw) // 8


TIME = re.compile(r"(\d+):(\d+):(\d+)[,.](\d+)")


def parse_srt(text):
    text = text.replace("\r\n", "\n").replace("\r", "\n").replace("﻿", "")
    cues = []
    for block in text.split("\n\n"):
        lines = [l for l in block.split("\n") if l.strip()]
        k = next((i for i, l in enumerate(lines) if "-->" in l), None)
        if k is None:
            continue
        a, b = lines[k].split("-->")[:2]
        cues.append((secs(a), secs(b.strip().split()[0]), "\n".join(lines[k + 1:])))
    return cues


def secs(s):
    h, m, sec, frac = TIME.search(s).groups()
    return int(h) * 3600 + int(m) * 60 + int(sec) + int(frac) / (10 ** len(frac))


def stamp(t):
    ms = int(round(t * 1000))
    h, ms = divmod(ms, 3600_000)
    m, ms = divmod(ms, 60_000)
    s, ms = divmod(ms, 1000)
    return f"{h:02d}:{m:02d}:{s:02d},{ms:03d}"


def write_srt(media, name, parts, offsets):
    out = []
    n = 0
    for part, offset in zip(parts, offsets):
        base = os.path.splitext(part)[0]
        with open(os.path.join(media, base + ".srt"), encoding="utf-8") as f:
            for start, end, text in parse_srt(f.read()):
                n += 1
                out.append(f"{n}\n{stamp(start + offset)} --> {stamp(end + offset)}\n{text}\n")
    with open(os.path.join(media, name + ".srt"), "w", encoding="utf-8") as f:
        f.write("\n".join(out))
    return n


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("name", help="作る教材の名前(拡張子なし)")
    ap.add_argument("parts", nargs="*", help="つなぐ教材の音声ファイル名(Media フォルダの中、つなぐ順)")
    ap.add_argument("--media", default=DEFAULT_MEDIA)
    ap.add_argument("--srt-only", action="store_true", help="字幕だけ作り直す(ずらし幅は .parts.json から)")
    ap.add_argument("--bitrate", default="128k")
    args = ap.parse_args()
    media = args.media
    manifest_path = os.path.join(media, args.name + ".parts.json")

    if args.srt_only:
        with open(manifest_path, encoding="utf-8") as f:
            manifest = json.load(f)
        n = write_srt(media, args.name, manifest["parts"], manifest["offsets"])
        print(f"字幕 {n} 件を書きました")
        return

    if len(args.parts) < 2:
        sys.exit("つなぐ教材を 2 つ以上指定してください")
    paths = [os.path.join(media, p) for p in args.parts]
    rate = max(probe(p)[0] for p in paths)
    work = tempfile.mkdtemp(prefix="combine-", dir=os.environ.get("TMPDIR"))
    try:
        raws, offsets, total = [], [], 0
        for n, path in enumerate(paths):
            raw, count = decode(path, rate, work, n)
            raws.append(raw)
            offsets.append(total / rate)
            total += count
            print(f"{os.path.basename(path)}: {count} 標本 = {count / rate:.6f} 秒(ずらし {offsets[-1]:.6f} 秒)")
        out = os.path.join(media, args.name + ".m4a")
        tmp_out = os.path.join(work, "out.m4a")
        enc = subprocess.Popen(
            ["ffmpeg", "-v", "error", "-y", "-f", "f32le", "-ar", str(rate), "-ac", "2", "-i", "-",
             "-c:a", "aac_at", "-aac_at_mode", "cbr", "-b:a", args.bitrate, "-aac_at_quality", "0",
             "-movflags", "+faststart", tmp_out],
            stdin=subprocess.PIPE)
        for raw in raws:
            with open(raw, "rb") as f:
                shutil.copyfileobj(f, enc.stdin, 1 << 22)
        enc.stdin.close()
        if enc.wait() != 0:
            sys.exit("符号化に失敗しました")
        shutil.move(tmp_out, out)
        print(f"音声: {out}(全 {total} 標本 = {total / rate:.6f} 秒)")
    finally:
        shutil.rmtree(work, ignore_errors=True)

    manifest = {"parts": args.parts, "offsets": offsets, "sampleRate": rate}
    with open(manifest_path, "w", encoding="utf-8") as f:
        json.dump(manifest, f, ensure_ascii=False, indent=2)
    n = write_srt(media, args.name, args.parts, offsets)
    print(f"字幕 {n} 件、つながりの控え {manifest_path}")


if __name__ == "__main__":
    main()
