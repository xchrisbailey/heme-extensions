#!/bin/sh
set -eu

REPO="xchrisbailey/heme-extensions"
REF="${HEME_EXTENSIONS_REF:-main}"
CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
EXT_DIR="$CONFIG_HOME/heme/extensions"
TARBALL_URL="https://github.com/$REPO/archive/refs/heads/$REF.tar.gz"

usage() {
  cat <<EOF
Install community extensions for Heme into $EXT_DIR

Usage:
  install.sh <extension-id> [extension-id ...]
  install.sh --all
  install.sh --list

Examples:
  curl -fsSL https://raw.githubusercontent.com/$REPO/main/install.sh | sh -s -- emoji
  curl -fsSL https://raw.githubusercontent.com/$REPO/main/install.sh | sh -s -- file-search jwt json-tools
  curl -fsSL https://raw.githubusercontent.com/$REPO/main/install.sh | sh -s -- --all
EOF
}

if [ "$#" -eq 0 ]; then
  usage >&2
  exit 1
fi

MODE="selected"
REQUESTED=""
for arg in "$@"; do
  case "$arg" in
    -h|--help)
      usage
      exit 0
      ;;
    --list)
      MODE="list"
      ;;
    --all)
      MODE="all"
      ;;
    -*)
      echo "Unknown option: $arg" >&2
      usage >&2
      exit 1
      ;;
    *)
      case "$arg" in
        *[!a-z0-9-]*|"")
          echo "Invalid extension id: $arg" >&2
          exit 1
          ;;
      esac
      REQUESTED="$REQUESTED $arg"
      ;;
  esac
done

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/heme-ext.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT INT TERM

curl -fsSL --retry 3 "$TARBALL_URL" | tar -xz -C "$TMP_DIR"
SRC_ROOT="$(find "$TMP_DIR" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
SRC_EXT_DIR="$SRC_ROOT/extensions"

if [ ! -d "$SRC_EXT_DIR" ]; then
  echo "Failed to locate extensions/ in downloaded archive." >&2
  exit 1
fi

if [ "$MODE" = "list" ]; then
  echo "Available Heme extensions:"
  for dir in "$SRC_EXT_DIR"/*; do
    [ -d "$dir" ] || continue
    [ -f "$dir/extension.toml" ] || continue
    id="$(basename "$dir")"
    runtime="$(sed -n 's/^runtime *= *"\(.*\)"$/\1/p' "$dir/extension.toml" | head -n 1)"
    if [ "$runtime" = "exec" ] && [ -f "$dir/package.blood" ]; then
      runtime="blood"
    fi
    desc="$(sed -n 's/^description *= *"\(.*\)"$/\1/p' "$dir/extension.toml" | head -n 1)"
    printf "  %-14s [%-5s] %s\n" "$id" "$runtime" "$desc"
  done
  exit 0
fi

if [ "$MODE" = "all" ]; then
  REQUESTED=""
  for dir in "$SRC_EXT_DIR"/*; do
    [ -d "$dir" ] || continue
    [ -f "$dir/extension.toml" ] || continue
    REQUESTED="$REQUESTED $(basename "$dir")"
  done
fi

mkdir -p "$EXT_DIR"

# Include ~/.blood/bin so Blood extensions build cleanly even in non-login shells.
if [ -d "$HOME/.blood/bin" ]; then
  PATH="$HOME/.blood/bin:$PATH"
  export PATH
fi

INSTALLED=""
NEEDS_BUILD=""
for id in $REQUESTED; do
  src="$SRC_EXT_DIR/$id"
  if [ ! -f "$src/extension.toml" ]; then
    echo "Extension not found: $id" >&2
    echo "Run with --list to see available extensions." >&2
    exit 1
  fi
  dest="$EXT_DIR/$id"
  stage="$EXT_DIR/.${id}.tmp.$$"
  rm -rf "$stage"
  cp -R "$src" "$stage"
  rm -rf "$dest"
  mv "$stage" "$dest"
  ext_ver="$(awk -v id="$id" '
    $0 ~ "\"id\"[[:space:]]*:[[:space:]]*\"" id "\"" { found=1; next }
    found && /"version"[[:space:]]*:/ {
      sub(/^.*"version"[[:space:]]*:[[:space:]]*"/, "")
      sub(/".*$/, "")
      print
      exit
    }
    found && /\}/ { exit }
  ' "$SRC_ROOT/extensions.json" 2>/dev/null || true)"
  [ -n "$ext_ver" ] || ext_ver="0.1.0"
  printf '{"id":"%s","version":"%s","repo":"%s"}\n' "$id" "$ext_ver" "$REPO" > "$dest/.heme-store.json"
  INSTALLED="$INSTALLED $id"
  echo "Installed $id -> $dest"

  build_cmd="$(sed -n 's/^build *= *"\(.*\)"$/\1/p' "$dest/extension.toml" | head -n 1)"
  if [ -n "$build_cmd" ]; then
    if [ -f "$dest/package.blood" ] && ! command -v blood >/dev/null 2>&1; then
      echo "  Note: $id is written in Blood and needs to be built locally."
      echo "  Install Blood (https://blood-lang.org) and run:"
      echo "    cd \"$dest\" && mkdir -p bin && $build_cmd"
      NEEDS_BUILD="$NEEDS_BUILD $id"
    else
      echo "  Building $id locally..."
      if (cd "$dest" && mkdir -p bin && sh -c "$build_cmd"); then
        echo "  Built $id."
      else
        echo "  Warning: build failed for $id. You can retry manually:" >&2
        echo "    cd \"$dest\" && mkdir -p bin && $build_cmd" >&2
        NEEDS_BUILD="$NEEDS_BUILD $id"
      fi
    fi
  fi
done

cat <<EOF

Done! Next step:
  Open Heme Settings (⌘,) -> Extensions, click Reload if Heme is open,
  and toggle on:${INSTALLED}
EOF