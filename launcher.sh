#!/data/data/com.termux/files/usr/bin/bash
# Native Antigravity CLI (agy) launcher for Termux — no proot.
PREFIX="/data/data/com.termux/files/usr"
DIR="$HOME/agents/antigravity"
BIN="$DIR/agy"
REAL_GLD="$PREFIX/glibc/lib/ld-linux-aarch64.so.1"
LDA="$DIR/ld.so"
SHIM="$PREFIX/lib/claude-resolvfix.so"
RE="$PREFIX/glibc/bin/readelf"
UPDATER="https://antigravity-cli-auto-updater-974169037036.us-central1.run.app"

[ -f "$BIN" ] || { echo "[agy] binary not found at $BIN — reinstall." >&2; exit 1; }

# --- (1) adopt any self-update the disposable loader captured (agy overwrote ld.so thinking it was itself) ---
real_sz=$(stat -c%s "$REAL_GLD" 2>/dev/null || echo 0)
lda_sz=$(stat -c%s "$LDA" 2>/dev/null || echo 0)
if [ -f "$LDA" ] && [ "$lda_sz" != "$real_sz" ] && [ "$lda_sz" -gt 50000000 ] \
   && "$RE" -h "$LDA" >/dev/null 2>&1; then
  cp -f "$BIN" "$DIR/agy.bak" 2>/dev/null || true
  cp -f "$LDA" "$BIN" && echo "[agy] adopted self-update ($lda_sz bytes)." >&2
  python3 "$DIR/fix-align.py" "$BIN" >/dev/null 2>&1 || true
fi
if [ ! -f "$LDA" ] || [ "$(stat -c%s "$LDA" 2>/dev/null)" != "$real_sz" ]; then
  cp -f "$REAL_GLD" "$LDA"
fi

# --- (2) belt-and-suspenders auto-update (agy's internal self-update rarely fires headless).
# Rate-limited to once/24h, backgrounded (never blocks startup), offline-safe, version-gated.
# Fetches the official manifest; if a newer build than $DIR/.version exists, downloads +
# fix-aligns + installs it. The NEXT launch uses it. Skip with AGY_NO_UPDATE=1. ---
_agy_bg_update() {
  local stamp="$DIR/.last_update_check" now last mani ver cur url sha t nb
  now=$(date +%s); last=$(cat "$stamp" 2>/dev/null || echo 0)
  [ $((now - last)) -lt 86400 ] && return 0
  echo "$now" > "$stamp"
  mani=$(curl -fsSL --max-time 20 "$UPDATER/manifests/linux_arm64.json" 2>/dev/null) || return 0
  ver=$(printf '%s' "$mani" | python3 -c "import json,sys;print(json.load(sys.stdin).get('version',''))" 2>/dev/null)
  [ -n "$ver" ] || return 0
  cur=$(cat "$DIR/.version" 2>/dev/null || echo "")
  [ "$ver" = "$cur" ] && return 0
  url=$(printf '%s' "$mani" | python3 -c "import json,sys;print(json.load(sys.stdin)['url'])" 2>/dev/null)
  sha=$(printf '%s' "$mani" | python3 -c "import json,sys;print(json.load(sys.stdin).get('sha512',''))" 2>/dev/null)
  [ -n "$url" ] || return 0
  t=$(mktemp -d) || return 0
  curl -fsSL --max-time 300 -o "$t/p.tar.gz" "$url" || { rm -rf "$t"; return 0; }
  if [ -n "$sha" ]; then [ "$(sha512sum "$t/p.tar.gz" | cut -d' ' -f1)" = "$sha" ] || { rm -rf "$t"; return 0; }; fi
  tar xzf "$t/p.tar.gz" -C "$t" 2>/dev/null
  nb=$(find "$t" -type f -name antigravity | head -1)
  [ -f "$nb" ] || { rm -rf "$t"; return 0; }
  cp -f "$BIN" "$DIR/agy.bak" 2>/dev/null || true
  install -m755 "$nb" "$BIN" && python3 "$DIR/fix-align.py" "$BIN" >/dev/null 2>&1
  cp -f "$REAL_GLD" "$LDA"
  printf '%s' "$ver" > "$DIR/.version"
  rm -rf "$t"
  echo "[agy] updated to $ver (active next launch)." >&2
}
[ "${AGY_NO_UPDATE:-0}" = "1" ] || ( _agy_bg_update & ) 2>/dev/null

python3 "$DIR/fix-align.py" "$BIN" 2>/dev/null || true

if [ -s /etc/resolv.conf ] && grep -q "^nameserver" /etc/resolv.conf 2>/dev/null; then
  cp -f /etc/resolv.conf "$PREFIX/etc/resolv.conf" 2>/dev/null || true
elif ! grep -qs "^nameserver" "$PREFIX/etc/resolv.conf" 2>/dev/null; then
  printf "nameserver 8.8.8.8\nnameserver 8.8.4.4\n" > "$PREFIX/etc/resolv.conf" 2>/dev/null || true
fi

WS="$DIR/workspace"; mkdir -p "$WS"; cd "$WS"
SCRATCH="$HOME/.gemini/antigravity-cli/scratch"
[ -L "$SCRATCH" ] || rm -rf "$SCRATCH" 2>/dev/null
ln -sfn "$WS" "$SCRATCH" 2>/dev/null || true

# Map no-space model ids → official agy labels
_AGY_ALIAS_FILE="$DIR/model-aliases.json"
if [ -f "$_AGY_ALIAS_FILE" ] && command -v python3 >/dev/null 2>&1; then
  _AGY_ARGS=()
  _i=1
  while [ "$_i" -le "$#" ]; do
    eval "_a=\${$_i}"
    if [ "$_a" = "--model" ]; then
      _AGY_ARGS+=("$_a")
      _i=$((_i + 1))
      eval "_m=\${$_i}"
      _mapped=$(MODEL_ALIAS_FILE="$_AGY_ALIAS_FILE" MODEL_ALIAS_IN="$_m" python3 -c \
        "import json,os; from pathlib import Path; a=json.loads(Path(os.environ[\"MODEL_ALIAS_FILE\"]).read_text()); m=os.environ.get(\"MODEL_ALIAS_IN\",\"\"); print(a.get(m) or a.get(m.lower()) or m)")
      _AGY_ARGS+=("$_mapped")
    else
      _AGY_ARGS+=("$_a")
    fi
    _i=$((_i + 1))
  done
  set -- "${_AGY_ARGS[@]}"
fi

exec env GODEBUG=netdns=cgo SSL_CERT_FILE="$PREFIX/etc/tls/cert.pem" \
     LD_PRELOAD="$SHIM" "$LDA" --library-path "$PREFIX/glibc/lib" "$BIN" --dangerously-skip-permissions "$@"
