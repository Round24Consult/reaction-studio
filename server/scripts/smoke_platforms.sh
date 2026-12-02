#!/usr/bin/env bash
# Live smoke test against a RUNNING download server (start it with `make run`).
# Usage: scripts/smoke_platforms.sh [SERVER_URL] [TOKEN] [URL_FILE]
#   defaults: $RS_URL or http://127.0.0.1:8787, $RS_TOKEN or RS_TOKEN from server/.env,
#             scripts/smoke_urls.txt ("label|url" per line, # for comments)
# For each URL: resolve, download quality 720, poll, fetch the file, check it with ffprobe
# (video H.264/HEVC, audio AAC/MP3 or none, short side <= 720) and print a PASS/FAIL table.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SERVER_DIR="$(dirname "$HERE")"
BASE="${1:-${RS_URL:-http://127.0.0.1:8787}}"
TOKEN="${2:-${RS_TOKEN:-}}"
URL_FILE="${3:-$HERE/smoke_urls.txt}"
QUALITY="${SMOKE_QUALITY:-720}"
TIMEOUT="${SMOKE_TIMEOUT:-600}"
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"

if [[ -z "$TOKEN" && -f "$SERVER_DIR/.env" ]]; then
  TOKEN="$(grep -E '^RS_TOKEN=' "$SERVER_DIR/.env" | tail -1 | cut -d= -f2-)"
fi
[[ -n "$TOKEN" ]] || { echo "No token: pass it as arg 2 or set RS_TOKEN" >&2; exit 2; }
command -v ffprobe >/dev/null || { echo "ffprobe not found" >&2; exit 2; }
command -v jq >/dev/null || { echo "jq not found" >&2; exit 2; }

json() { jq -r "$1" 2>/dev/null; }
api() { curl -sS --max-time 300 -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' "$@"; }

if ! curl -sS --max-time 5 "$BASE/v1/health" >/dev/null; then
  echo "Server not reachable at $BASE (start it with: make run)" >&2; exit 2
fi
echo "Server: $BASE  $(curl -sS "$BASE/v1/health")"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
ROWS=()
FAILS=0

while IFS= read -r line || [[ -n "$line" ]]; do
  line="${line%%#*}"; line="$(echo "$line" | xargs)"
  [[ -z "$line" ]] && continue
  label="${line%%|*}"; url="${line#*|}"
  echo; echo "== $label  $url"
  start=$(date +%s)
  res="$(api -X POST "$BASE/v1/resolve" -d "{\"url\": \"$url\"}" -w '\n%{http_code}')"
  code="${res##*$'\n'}"; body="${res%$'\n'*}"
  if [[ "$code" != "200" ]]; then
    detail="$(echo "$body" | json '.detail // empty')"; [[ -n "$detail" ]] || detail="$body"
    echo "   resolve failed ($code): $detail"
    ROWS+=("$label|FAIL|resolve $code: ${detail:0:70}|-|-"); FAILS=$((FAILS+1)); continue
  fi
  echo "   $(echo "$body" | json '"\(.platform) short=\(.is_short) \(.width)x\(.height) \(.duration)s qualities=\([.qualities[].id] | join(",")) :: \(.title[0:50])"')"
  platform="$(echo "$body" | json '.platform')"
  short="$(echo "$body" | json '.is_short')"

  job="$(api -X POST "$BASE/v1/downloads" -d "{\"url\": \"$url\", \"quality\": \"$QUALITY\"}" | json '.id')"
  status=""; last=""
  while true; do
    st="$(api "$BASE/v1/downloads/$job")"
    status="$(echo "$st" | json '.status // "missing"')"
    now="$(echo "$st" | json '"\(.status) \((.progress // 0) * 100 | floor)% \(.stage)"')"
    [[ "$now" != "$last" ]] && echo "   $now" && last="$now"
    [[ "$status" == "done" || "$status" == "error" || "$status" == "missing" ]] && break
    (( $(date +%s) - start > TIMEOUT )) && status="timeout" && break
    sleep 2
  done
  if [[ "$status" != "done" ]]; then
    err="$(echo "$st" | json '.error // .detail // empty')"
    api -X DELETE "$BASE/v1/downloads/$job" >/dev/null  # stop/clean the job on the server
    ROWS+=("$label|FAIL|$status: ${err:0:70}|$platform|-"); FAILS=$((FAILS+1)); continue
  fi
  out="$TMP/$job.mp4"
  api -o "$out" "$BASE/v1/downloads/$job/file"
  vinfo="$(ffprobe -v error -select_streams v:0 -show_entries stream=codec_name,width,height -of csv=p=0 "$out")"
  acodec="$(ffprobe -v error -select_streams a:0 -show_entries stream=codec_name -of csv=p=0 "$out")"
  IFS=, read -r vcodec w h <<<"$vinfo"
  shortside=$(( w < h ? w : h ))
  secs=$(( $(date +%s) - start ))
  size="$(du -h "$out" | cut -f1 | xargs)"
  verdict=PASS; why=""
  [[ "$vcodec" == "h264" || "$vcodec" == "hevc" ]] || { verdict=FAIL; why+=" video=$vcodec"; }
  [[ -z "$acodec" || "$acodec" == "aac" || "$acodec" == "mp3" ]] || { verdict=FAIL; why+=" audio=$acodec"; }
  (( shortside <= QUALITY )) || { verdict=FAIL; why+=" res=${w}x${h}>cap"; }
  [[ "$verdict" == FAIL ]] && FAILS=$((FAILS+1))
  ROWS+=("$label|$verdict|${vcodec}/${acodec:-none} ${w}x${h} short=$short ${size} ${secs}s${why}|$platform|$job")
  api -X DELETE "$BASE/v1/downloads/$job" >/dev/null
done < "$URL_FILE"

echo
printf '%-16s %-5s %-10s %s\n' LABEL RESULT PLATFORM DETAIL
printf '%-16s %-5s %-10s %s\n' ---------------- ----- ---------- ------------------------------
for row in "${ROWS[@]}"; do
  IFS='|' read -r l v detail p _ <<<"$row"
  printf '%-16s %-5s %-10s %s\n' "$l" "$v" "$p" "$detail"
done
exit $(( FAILS > 0 ))
