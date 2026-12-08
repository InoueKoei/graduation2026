#!/bin/bash
# ============================================================
#  build.sh — USB 版を組み立てる（Mac 側で1回やる作業）
#
#  ※ このフォルダ（usb-builder/）自体は USB に入れない。
#    ここにあるのは材料と手順書で、app も Python も MediaPipe も無い。
#    USB に入れるのは、下で組み立てられる出力フォルダのほう。
#
#    ./build.sh                      → ~/Downloads/KanaDance-USB へ
#    ./build.sh /Volumes/USB名/Kana  → 直接 USB へ
#    ./build.sh --refresh-poses      → 登録済みポーズを取り直して上書き
#    ./build.sh --no-python          → Python を同梱しない（PC 側に入っている場合）
#    ./build.sh --full               → 削らずに丸ごと入れる（約 45MB）
#    ./build.sh --allow-stale        → Supabase に届かなくても、手元の古い登録・線のまま作る
#                                     （既定では止まる。古いまま気づかずに USB を作らないため）
#
#  やること:
#    1. KanaDance 一式を app/ へコピー
#    2. runtime-config.js をローカル版に差し替え
#    3. MediaPipe を vendor/ へダウンロード（ここだけネットが要る）
#    4. Supabase の登録済みポーズを data/poses.json へ書き出し
#    5. 埋め込み版 Python を同梱（インストーラではなく ZIP を展開するだけ）
#    5.2 展示のリモコン用に AutoHotkey と remote.ahk を remote/ へ（音量キー → F13）
#    6. server.py と起動用 .bat を置く
#  出来上がったフォルダごと USB に入れれば、Windows 側は何も要らない。
# ============================================================
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$(dirname "$HERE")"                       # KanaDance 本体

REFRESH_POSES=0
ALLOW_STALE=0
WITH_PYTHON=1
SLIM=1
OUT=""
for arg in "$@"; do
  case "$arg" in
    --refresh-poses) REFRESH_POSES=1 ;;
    --allow-stale)   ALLOW_STALE=1 ;;
    --no-python)     WITH_PYTHON=0 ;;
    --with-python)   WITH_PYTHON=1 ;;
    --full)          SLIM=0 ;;
    --slim)          SLIM=1 ;;
    *) OUT="$arg" ;;
  esac
done
OUT="${OUT:-$HOME/Downloads/KanaDance-USB}"

VISION_VER="0.10.3"
# 64bit Windows 向け。32bit の PC なら amd64 を win32 に変える
PY_EMBED_VER="3.12.7"
CDN="https://cdn.jsdelivr.net/npm/@mediapipe/tasks-vision@${VISION_VER}"
MODEL_URL="https://storage.googleapis.com/mediapipe-models/pose_landmarker/pose_landmarker_lite/float16/1/pose_landmarker_lite.task"

echo "組み立て先: $OUT"
mkdir -p "$OUT/app/vendor/tasks-vision/wasm" "$OUT/app/vendor/models" "$OUT/data"

# ── 1. 本体をコピー（開発用のものは持っていかない）──────────
echo "[1/6] KanaDance をコピー"
for f in index.html style.css sumi-tokens.css config.js pose-matcher.js pose-history.js \
         renderer.js ui.js script.js pose-store.js store-local.js body-calibration.js recorder.js; do
  cp "$SRC/$f" "$OUT/app/$f"
done
# 撮影ボタンのアイコン
mkdir -p "$OUT/app/assets"
cp "$SRC/assets/"*.svg "$OUT/app/assets/"
# 字と線の対応の控え（下の 4. で Supabase の kana_lines から取り直す）
mkdir -p "$OUT/app/pose-sets"
cp "$SRC/pose-sets/"*.json "$OUT/app/pose-sets/"
# store-supabase.js は入れない。ローカル版では読まれないうえ、
# 置いておくと「ネットに出る経路が残っている」と誤解のもとになる

# ── 2. 環境設定をローカル版に差し替え ──────────────────────
echo "[2/6] runtime-config.js をローカル版に"
cp "$HERE/runtime-config.local.js" "$OUT/app/runtime-config.js"

# ── 3. MediaPipe を同梱（ここだけネットが要る）──────────────
echo "[3/6] MediaPipe をダウンロード（約 23MB）"
# url dest — 途中で切れたファイルを掴まないよう、.part に落としてから置き換える。
# 一度でも中途半端なものが残ると、次回「済」と判断されて壊れたまま出荷されてしまう。
fetch() {
  local url="$1" dest="$2" name
  name="$(basename "$dest")"

  # 前回の圧縮済み（.gz）があるなら、それで足りているので取りに行かない
  if [ -s "$dest.gz" ] && [ "$SLIM" = "1" ]; then
    echo "      済: $name（圧縮済み）"
    return 0
  fi

  if [ -s "$dest" ]; then
    # 完成品として置いてあるものは、相手のサイズが分かる場合だけ突き合わせる
    local remote local_size
    remote=$(curl -fsSLI -m 60 "$url" 2>/dev/null | tr -d '\r' | awk 'tolower($1)=="content-length:"{print $2}' | tail -1)
    local_size=$(wc -c < "$dest" | tr -d ' ')
    if [ -z "$remote" ] || [ "$remote" = "$local_size" ]; then
      echo "      済: $name"
      return 0
    fi
    echo "      取り直し: $name（$local_size / $remote バイト）"
    rm -f "$dest"
  fi

  echo "      取得: $name"
  # 細い回線でも落ちないよう、再試行と再開を効かせる
  if ! curl -fsSL --retry 5 --retry-delay 3 --retry-all-errors -C - \
        --connect-timeout 30 -m 900 -o "$dest.part" "$url"; then
    rm -f "$dest.part"
    echo "      ✗ $name を取得できませんでした"
    return 1
  fi
  mv "$dest.part" "$dest"
}
fetch "$CDN/vision_bundle.mjs"                 "$OUT/app/vendor/tasks-vision/vision_bundle.mjs"
fetch "$CDN/wasm/vision_wasm_internal.js"      "$OUT/app/vendor/tasks-vision/wasm/vision_wasm_internal.js"
fetch "$CDN/wasm/vision_wasm_internal.wasm"    "$OUT/app/vendor/tasks-vision/wasm/vision_wasm_internal.wasm"
# SIMD の無い環境向けの控え（8.4MB）。WASM SIMD は 2021年以降の Chrome / Edge なら
# どれでも使えるので既定では入れない。古い環境用に残すなら --full。
if [ "$SLIM" = "0" ]; then
  fetch "$CDN/wasm/vision_wasm_nosimd_internal.js"   "$OUT/app/vendor/tasks-vision/wasm/vision_wasm_nosimd_internal.js"
  fetch "$CDN/wasm/vision_wasm_nosimd_internal.wasm" "$OUT/app/vendor/tasks-vision/wasm/vision_wasm_nosimd_internal.wasm"
else
  rm -f "$OUT/app/vendor/tasks-vision/wasm/vision_wasm_nosimd_internal."*
fi
fetch "$MODEL_URL"                             "$OUT/app/vendor/models/pose_landmarker_lite.task"

# ── 4. 登録済みポーズを持ち込む ────────────────────────────
# 空のまま持っていくと判別モードが使えないので、Supabase の中身を書き出す。
# 既にある poses.json は壊さない（Windows 側で登録したぶんが消えるため）。
POSES="$OUT/data/poses.json"
if [ "$REFRESH_POSES" = "1" ] || [ ! -s "$POSES" ] || [ "$(cat "$POSES")" = "[]" ]; then
  echo "[4/6] 登録済みポーズを書き出し"
  CREDS=$(python3 - "$SRC/runtime-config.js" <<'PYEOF'
import re, sys
s = open(sys.argv[1], encoding='utf-8').read()
block = s[s.index('supabase:'):]
url = re.search(r"url:\s*'([^']+)'", block).group(1)
key = re.search(r"anonKey:\s*'([^']+)'", block).group(1)
print(url); print(key)
PYEOF
)
  SB_URL=$(echo "$CREDS" | sed -n 1p)
  SB_KEY=$(echo "$CREDS" | sed -n 2p)
  if curl -fsSL -m 60 -H "apikey: $SB_KEY" -H "Authorization: Bearer $SB_KEY" \
       "$SB_URL/rest/v1/poses?select=letter,points,created_at&order=id.asc" -o "$POSES.new"; then
    python3 -c "
import json, sys
rows = json.load(open(sys.argv[1], encoding='utf-8'))
json.dump(rows, open(sys.argv[2], 'w', encoding='utf-8'), ensure_ascii=False, indent=2)
print('      %d 件（%s）' % (len(rows), ''.join(sorted({r['letter'] for r in rows}))))
" "$POSES.new" "$POSES"
    rm -f "$POSES.new"
  else
    rm -f "$POSES.new"
    if [ "$ALLOW_STALE" != "1" ]; then
      echo "      ✗ 登録済みポーズを取得できませんでした。Supabase のプロジェクトが一時停止していないか"
      echo "        （無料プランは使わないと止まる。管理画面の Restore で戻る）、ネットにつながっているかを確かめてください。"
      echo "        手元の古いままで作るなら --allow-stale"
      exit 1
    fi
    echo "      取得できませんでした。--allow-stale なので手元のまま進めます"
    [ -s "$POSES" ] || echo "[]" > "$POSES"
  fi
else
  echo "[4/6] poses.json は既にあるので触りません（取り直すなら --refresh-poses）"
fi

# 字と線の表（kana_lines）を控えに書き出す。USB 版はネットが無いので、これを読んで判定する。
# 取れなければリポジトリの pose-sets/kana-lines.json（上でコピー済み）のまま。
LINES_JSON="$OUT/app/pose-sets/kana-lines.json"
CREDS=$(python3 - "$SRC/runtime-config.js" <<'PYEOF'
import re, sys
s = open(sys.argv[1], encoding='utf-8').read()
block = s[s.index('supabase:'):]
url = re.search(r"url:\s*'([^']+)'", block).group(1)
key = re.search(r"anonKey:\s*'([^']+)'", block).group(1)
print(url); print(key)
PYEOF
)
SB_URL=$(echo "$CREDS" | sed -n 1p)
SB_KEY=$(echo "$CREDS" | sed -n 2p)
if curl -fsSL -m 60 -H "apikey: $SB_KEY" -H "Authorization: Bearer $SB_KEY" \
     "$SB_URL/rest/v1/kana_lines?select=letter,strokes&order=letter.asc" -o "$LINES_JSON.new"; then
  python3 -c "
import json, sys
from datetime import datetime
rows = json.load(open(sys.argv[1], encoding='utf-8'))
if not rows: sys.exit('      kana_lines が空なので、リポジトリの控えのまま')
out = {'_meta': {'purpose': 'KanaDance の字と線の対応（USB 版の控え）', 'source': 'Supabase kana_lines', 'exportedAt': datetime.now().strftime('%Y-%m-%d %H:%M')},
       'lines': {r['letter']: r['strokes'] for r in rows}}
json.dump(out, open(sys.argv[2], 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
print('      字と線 %d 字（%s）' % (len(rows), ''.join(r['letter'] for r in rows)))
" "$LINES_JSON.new" "$LINES_JSON" || true
  rm -f "$LINES_JSON.new"
else
  rm -f "$LINES_JSON.new"
  if [ "$ALLOW_STALE" != "1" ]; then
    echo "      ✗ 字と線の表（kana_lines）を取得できませんでした。Supabase のプロジェクトが一時停止していないか、"
    echo "        ネットにつながっているかを確かめてください。リポジトリの控えのままで作るなら --allow-stale"
    exit 1
  fi
  echo "      字と線の表を取得できませんでした。--allow-stale なのでリポジトリの控えのまま"
fi

# ── 5. Python を同梱 ───────────────────────────────────────
# python.org の「embeddable package」は**インストーラではなく ZIP**。
# 展開して python.exe を直接叩くだけで動き、管理者権限もレジストリも要らない。
# VC++ ランタイム（vcruntime140.dll）も中に入っているので別途インストール不要。
if [ "$WITH_PYTHON" = "1" ]; then
  if [ -f "$OUT/python/python.exe" ]; then
    echo "[5/6] Python は同梱済み"
  else
    echo "[5/6] 埋め込み版 Python を同梱（約 11MB）"
    PY_ZIP="$OUT/.python-embed.zip"
    # 本体と同じく、再試行・再開つきで取る（細い回線だと 11MB でも落ちる）
    if fetch "https://www.python.org/ftp/python/${PY_EMBED_VER}/python-${PY_EMBED_VER}-embed-amd64.zip" "$PY_ZIP"; then
      mkdir -p "$OUT/python"
      unzip -oq "$PY_ZIP" -d "$OUT/python"
      echo "      展開しました（python/python.exe）"
    else
      echo "      取得できませんでした。PC 側の Python を使う前提で進めます"
    fi
    rm -f "$PY_ZIP"
  fi

  # server.py が使わないものを落とす。
  #   ssl   … http.client が try/except で読むだけ。HTTPS は使わない
  #   bz2/lzma … shutil が try/except で読むだけ
  #   sqlite3 / decimal / expat / zoneinfo 等 … 一度も読まれない
  # どれも「無ければ無いで動く」形で書かれていることを確認済み。
  if [ "$SLIM" = "1" ] && [ -d "$OUT/python" ]; then
    BEFORE=$(du -sk "$OUT/python" | cut -f1)
    for f in \
      libcrypto-3.dll libssl-3.dll _ssl.pyd _hashlib.pyd \
      sqlite3.dll _sqlite3.pyd \
      _bz2.pyd _lzma.pyd \
      _decimal.pyd pyexpat.pyd _elementtree.pyd \
      _msi.pyd _wmi.pyd winsound.pyd _zoneinfo.pyd \
      python.cat pythonw.exe ; do
      rm -f "$OUT/python/$f"
    done
    AFTER=$(du -sk "$OUT/python" | cut -f1)
    echo "      使わない物を削除（$(( (BEFORE - AFTER) / 1024 ))MB 減）"
  fi
else
  echo "[5/6] Python は同梱しません（--no-python）"
fi

# ── 5.2 展示のリモコン（AutoHotkey）を同梱 ─────────────────
# ELECOM P-SRB01BK は音量キーを送るので、AutoHotkey で F13 に変えて KanaDance に届ける。
# 公式の ZIP（インストーラではない）から AutoHotkey64.exe だけを取り出す。版は実機で確かめた 2.0.32 に固定し、
# 公開されている SHA-256 と合わなければ止める（リモコンが効かない USB を気づかずに作らないため）。
AHK_VER="2.0.32"
echo "[5.2] リモコン用の AutoHotkey ${AHK_VER} を同梱"
mkdir -p "$OUT/remote"
AHK_ZIP="$OUT/.ahk.zip"
rm -f "$AHK_ZIP"
if ! fetch "https://www.autohotkey.com/download/2.0/AutoHotkey_${AHK_VER}.zip" "$AHK_ZIP"; then
  echo "      ✗ AutoHotkey を取得できませんでした。ネットにつないでから作り直してください"
  exit 1
fi
AHK_WANT=$(curl -fsSL -m 60 "https://www.autohotkey.com/download/2.0/AutoHotkey_${AHK_VER}.zip.sha256" | tr -d ' \r\n' | cut -c1-64 | tr 'A-F' 'a-f')
AHK_GOT=$(shasum -a 256 "$AHK_ZIP" | cut -d' ' -f1)
if [ -z "$AHK_WANT" ] || [ "$AHK_WANT" != "$AHK_GOT" ]; then
  rm -f "$AHK_ZIP"
  echo "      ✗ AutoHotkey の ZIP が公式の SHA-256 と合いません（期待 ${AHK_WANT:-取得失敗} / 実際 $AHK_GOT）"
  exit 1
fi
unzip -oq "$AHK_ZIP" AutoHotkey64.exe license.txt -d "$OUT/remote"
rm -f "$AHK_ZIP"
cp "$HERE/remote/remote.ahk" "$OUT/remote/remote.ahk"
echo "      remote/AutoHotkey64.exe と remote.ahk（SHA-256 一致）"

# ── 5.5 大きいものを圧縮して置く ────────────────────────────
# サーバが Content-Encoding: gzip を付けて返すので、ブラウザ側は何も変わらない。
# wasm は 8.3MB → 2.5MB、bundle は 0.84MB → 0.11MB になる。
if [ "$SLIM" = "1" ]; then
  PACKED=0
  for f in \
    "$OUT/app/vendor/tasks-vision/wasm/vision_wasm_internal.wasm" \
    "$OUT/app/vendor/tasks-vision/wasm/vision_wasm_internal.js" \
    "$OUT/app/vendor/tasks-vision/vision_bundle.mjs" \
    "$OUT/app/vendor/models/pose_landmarker_lite.task" ; do
    if [ -f "$f" ]; then
      gzip -9 -c "$f" > "$f.gz" && rm -f "$f"
      PACKED=$((PACKED + 1))
    fi
  done
  [ "$PACKED" -gt 0 ] && echo "      $PACKED 個を圧縮して置いた（配信時に展開される）"
else
  # --full のときは圧縮を戻す（素のファイルで置く）
  for f in "$OUT/app/vendor"/*/*.gz "$OUT/app/vendor"/*/*/*.gz; do
    [ -f "$f" ] && gzip -d "$f"
  done
fi

# ── 6. 起動まわり ──────────────────────────────────────────
echo "[6/6] サーバと起動ファイル"
cp "$HERE/server.py" "$OUT/server.py"
cp "$HERE/KanaDance を起動.bat" "$OUT/KanaDance を起動.bat"
# 名前に濁点・半濁点のかなを使わない。Mac は FAT32/exFAT に書くとき濁点を分けた形（NFD）にし、
# Windows はそれを別の名前として扱うので、manifest.json の照合で「ありません」になる
rm -f "$OUT/はじめにお読みください.txt"
cp "$HERE/README_USB.txt" "$OUT/最初に読む.txt"

# ── 7. コピー漏れを見つけるための一覧 ──────────────────────
# フォルダを分けてコピーすると1つ抜けたり途中で切れたりしやすい。
# server.py が起動時にこの一覧と突き合わせて、名指しで知らせる。
python3 - "$OUT" <<'PYEOF'
import json, os, sys, unicodedata
root = sys.argv[1]
manifest = {}
for base, dirs, files in os.walk(root):
    dirs[:] = [d for d in dirs if d not in ('data', '__pycache__')]
    for name in files:
        if name in ('manifest.json',) or name.startswith('.'):
            continue
        full = os.path.join(base, name)
        rel = os.path.relpath(full, root).replace(os.sep, '/')
        # NFC と NFD で形が変わる名前（濁点・半濁点のかな）は、USB に写すと Windows で見つからなくなる
        if unicodedata.normalize('NFC', rel) != unicodedata.normalize('NFD', rel):
            sys.exit('      ✗ 名前に濁点・半濁点のかながあります（USB で壊れる）: ' + rel)
        manifest[rel] = os.path.getsize(full)
with open(os.path.join(root, 'manifest.json'), 'w', encoding='utf-8') as f:
    json.dump(manifest, f, ensure_ascii=False, indent=1, sort_keys=True)
print('      一覧を作成（%d ファイル）' % len(manifest))
PYEOF


SIZE=$(du -sh "$OUT" | cut -f1)
echo
echo "────────────────────────────────────────────────"
echo "  できました（$SIZE）"
echo "    $OUT"
echo
echo "  USB に入れるのは、いま出来た↑このフォルダです。"
echo "  中身だけでなく、フォルダごとコピーしてください。"
echo "  （usb-builder/ のほうは道具なので USB には入れません）"
echo
echo "  Windows では中の「KanaDance を起動.bat」をダブルクリック。"
echo "────────────────────────────────────────────────"
