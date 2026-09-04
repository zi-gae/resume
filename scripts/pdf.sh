#!/usr/bin/env bash
#
# 이력서를 PDF로 출력한다.
#
#   ./scripts/pdf.sh                 -> 정건우_이력서.pdf 생성
#   ./scripts/pdf.sh 파일명.pdf       -> 파일명 지정
#   PAGE=/ ./scripts/pdf.sh          -> 사이드바 포함 웹 레이아웃으로 출력 (기본은 /print)
#   SKIP_BUILD=1 ./scripts/pdf.sh    -> _site 재빌드 없이 바로 출력
#
set -euo pipefail
set +m   # 백그라운드 프로세스 종료 시 "Terminated" 잡 제어 메시지 억제

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

OUT="${1:-정건우_이력서.pdf}"
PAGE="${PAGE:-/print}"

# ── 헤드리스 크롬 탐색 ──────────────────────────────────────────────
find_chrome() {
  local candidates=(
    "${CHROME:-}"
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    "/Applications/Chromium.app/Contents/MacOS/Chromium"
    "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge"
    "$(command -v google-chrome-stable 2>/dev/null || true)"
    "$(command -v google-chrome 2>/dev/null || true)"
    "$(command -v chromium 2>/dev/null || true)"
  )
  for c in "${candidates[@]}"; do
    [ -n "$c" ] && [ -x "$c" ] && { printf '%s' "$c"; return 0; }
  done
  return 1
}

CHROME_BIN="$(find_chrome)" || {
  echo "✗ 헤드리스 크롬을 찾지 못했습니다." >&2
  echo "  Chrome을 설치하거나 CHROME=/path/to/chrome 로 지정하세요." >&2
  exit 1
}

# ── 사이트 빌드 ─────────────────────────────────────────────────────
if [ "${SKIP_BUILD:-0}" != "1" ]; then
  echo "▸ Jekyll 빌드"
  bundle exec jekyll build --quiet
fi

# permalink 설정에 따라 /print 는 print.html 로도, print/index.html 로도 생성된다.
resolve_page() {
  local page="${1%/}"
  [ -z "$page" ] && page=""
  for candidate in "$page" "$page.html" "$page/index.html"; do
    [ -f "_site${candidate}" ] && { printf '%s' "$candidate"; return 0; }
  done
  [ -f "_site${page}/index.html" ] && { printf '%s/' "$page"; return 0; }
  return 1
}

PAGE="$(resolve_page "$PAGE")" || {
  echo "✗ _site 에서 '$PAGE' 를 찾지 못했습니다." >&2
  echo "  생성된 페이지: $(cd _site && ls *.html 2>/dev/null | tr '\n' ' ')" >&2
  exit 1
}

# ── 정적 서버 기동 (file:// 은 절대경로 CSS 를 못 읽어 HTTP 로 서빙) ──
PORT="$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1]);s.close()')"
python3 -m http.server "$PORT" --bind 127.0.0.1 --directory _site >/dev/null 2>&1 &
SERVER_PID=$!
disown "$SERVER_PID" 2>/dev/null || true   # 종료 시 잡 제어 메시지 방지
cleanup() { kill "$SERVER_PID" 2>/dev/null || true; }
trap cleanup EXIT

for _ in $(seq 1 50); do
  curl -sf -o /dev/null "http://127.0.0.1:$PORT/" && break
  sleep 0.1
done

# ── PDF 출력 ────────────────────────────────────────────────────────
echo "▸ PDF 렌더링 ($PAGE)"
PROFILE="$(mktemp -d)"
trap 'cleanup; rm -rf "$PROFILE"' EXIT

rm -f "$OUT"

# 크롬은 PDF 를 다 쓰고도 종료하지 않는 경우가 있어(헤드리스 셧다운 행업)
# 파일이 완성되면 직접 정리한다.
"$CHROME_BIN" \
  --headless \
  --disable-gpu \
  --user-data-dir="$PROFILE" \
  --no-first-run \
  --no-default-browser-check \
  --hide-scrollbars \
  --no-pdf-header-footer \
  --print-to-pdf-no-header \
  --virtual-time-budget=15000 \
  --print-to-pdf="$OUT" \
  "http://127.0.0.1:$PORT$PAGE" >/dev/null 2>&1 &
CHROME_PID=$!
trap 'kill "$CHROME_PID" 2>/dev/null || true; cleanup; rm -rf "$PROFILE"' EXIT

stable=0
for _ in $(seq 1 "${TIMEOUT:-60}"); do
  kill -0 "$CHROME_PID" 2>/dev/null || break        # 정상 종료
  if [ -s "$OUT" ]; then
    size_now=$(wc -c <"$OUT")
    if [ "$size_now" = "${size_prev:-}" ]; then
      stable=$((stable + 1))
      [ "$stable" -ge 2 ] && break                   # 2초간 크기 변화 없음 = 완료
    else
      stable=0
    fi
    size_prev="$size_now"
  fi
  sleep 1
done
kill "$CHROME_PID" 2>/dev/null || true
wait "$CHROME_PID" 2>/dev/null || true

[ -s "$OUT" ] || { echo "✗ PDF 생성 실패" >&2; exit 1; }

PAGES="$(python3 - "$OUT" <<'PY'
import re, sys
data = open(sys.argv[1], 'rb').read()
print(max(len(re.findall(rb'/Type\s*/Page[^s]', data)), 1))
PY
)"
SIZE="$(du -h "$OUT" | cut -f1)"
echo "✓ $OUT  (${PAGES}쪽, ${SIZE})"
