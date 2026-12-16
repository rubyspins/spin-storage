#!/bin/sh
# Streams real uploads through the native documents server: a 6 MiB file is spooled by
# Road and copied into the store a chunk at a time, downloaded through its link, and
# compared; a 9 MiB file is refused by the store's 8 MiB limit and leaves nothing behind.
# Prints the server's peak RSS (Linux) or its RSS afterwards (macOS). Needs SPINEL_ROOT, SPINOFF_LIB, ROAD_LIB; macOS or Linux.
set -eu
cd "$(dirname "$0")/.."
W=build/serve
rm -rf "$W" && mkdir -p "$W"
"$SPINEL_ROOT/bin/spinel" --strict-require -I lib -I "$SPINOFF_LIB" -I "$ROAD_LIB" examples/documents_server.rb \
  -o "$W/documents" > "$W/build.log" 2>&1
grep -i 'refus' "$W/build.log" || echo "build: no refusals"
port=46$(( $$ % 90 + 10 ))
export DOCUMENTS_DIR="$W/data" DOCUMENTS_LINK_SECRET=serve-check-secret-not-for-production MAX_BODY=16777216 DOCUMENTS_QUOTA=33554432
PORT=$port WORKERS=1 "$W/documents" serve > "$W/server.log" 2>&1 &
pid=$!
trap 'kill $pid 2>/dev/null || true' EXIT
i=0; until curl -s -o /dev/null "http://127.0.0.1:$port/"; do i=$((i+1)); [ $i -lt 50 ] || exit 1; sleep 0.1; done
head -c 6291456 /dev/urandom > "$W/six.bin"
head -c 9437184 /dev/urandom > "$W/nine.bin"
base=http://127.0.0.1:$port
echo "upload 6 MiB: $(curl -s -H 'x-user: ada' -F "file=@$W/six.bin;type=application/octet-stream;filename=six.bin" $base/documents | sed 's/"sha256":"[0-9a-f]*"/"sha256":".."/')"
link=$(curl -s -H 'x-user: ada' $base/documents/1 | sed 's/.*"link":"\([^"]*\)".*/\1/')
curl -s -D "$W/head.txt" -o "$W/back.bin" "$base$link"
echo "download: $(head -n 1 "$W/head.txt" | tr -d '\r'), $(grep -i '^content-disposition' "$W/head.txt" | tr -d '\r')"
if cmp -s "$W/six.bin" "$W/back.bin"; then echo "bytes: identical"; else echo "bytes: differ"; fi
echo "upload 9 MiB: $(curl -s -H 'x-user: ada' -F "file=@$W/nine.bin;filename=nine.bin" $base/documents)"
echo "stored files: $(find "$W/data/files" -type f ! -path '*/tmp/*' | wc -l | tr -d ' '), temp files: $(ls "$W/data/files/tmp" | wc -l | tr -d ' ')"
if [ -r "/proc/$pid/status" ]; then
  echo "server peak RSS: $(awk '/VmHWM/ { printf "%.1f MiB", $2 / 1024 }' "/proc/$pid/status")"
else
  echo "server RSS after both: $(ps -o rss= -p $pid | awk '{ printf "%.1f MiB", $1 / 1024 }')"
fi
