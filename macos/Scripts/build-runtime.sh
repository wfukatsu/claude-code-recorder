#!/usr/bin/env bash
set -euo pipefail

# Builds the minimal custom JRE (via jlink), extracts the macOS sqlite-jdbc native library out of
# ccrec-engine.jar (required for Apple Notarization), strips foreign native binaries from the JAR,
# and generates an AppCDS shared archive (ccrec.jsa) for fast startup.
#
# Usage:
#   macos/Scripts/build-runtime.sh --arch arm64|x86_64 --out <resources-dir> [--jmods <path>]

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
ARCH="$(uname -m)"
OUT_DIR=""
JMODS_DIR=""
JAR_SRC="$ROOT_DIR/lib/ccrec-engine.jar"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --arch) ARCH="$2"; shift 2 ;;
    --out) OUT_DIR="$2"; shift 2 ;;
    --jmods) JMODS_DIR="$2"; shift 2 ;;
    --jar) JAR_SRC="$2"; shift 2 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

if [[ -z "$OUT_DIR" ]]; then
  echo "Usage: $0 --arch arm64|x86_64 --out <resources-dir> [--jmods <path>]" >&2
  exit 2
fi

if [[ ! -f "$JAR_SRC" ]]; then
  echo "Error: engine JAR not found at $JAR_SRC (run 'npm run build' first)" >&2
  exit 1
fi

case "$ARCH" in
  arm64|aarch64) SQLITE_ARCH="aarch64" ;;
  x86_64)        SQLITE_ARCH="x86_64" ;;
  *) echo "Unsupported arch: $ARCH" >&2; exit 2 ;;
esac

RUNTIME_DIR="$OUT_DIR/runtime"
ENGINE_DIR="$OUT_DIR/engine"
NATIVE_DIR="$ENGINE_DIR/native"

rm -rf "$RUNTIME_DIR" "$ENGINE_DIR"
mkdir -p "$NATIVE_DIR"

# 1. Build minimal JRE via jlink
MODULES="java.base,java.sql,java.logging,java.naming,java.management,java.xml,java.instrument,java.security.jgss,jdk.httpserver,jdk.crypto.ec,jdk.unsupported"

JLINK_ARGS=(
  --add-modules "$MODULES"
  --strip-debug
  --no-man-pages
  --no-header-files
  --compress=2
  --output "$RUNTIME_DIR"
)
if [[ -n "$JMODS_DIR" ]]; then
  JLINK_ARGS=(--module-path "$JMODS_DIR" "${JLINK_ARGS[@]}")
fi

echo "==> Building custom JRE ($ARCH) with jlink..."
jlink "${JLINK_ARGS[@]}"

# 2. Extract target macOS libsqlitejdbc.dylib and strip all native libs from the bundled JAR
echo "==> Extracting Mac/$SQLITE_ARCH/libsqlitejdbc.dylib and stripping JAR natives..."
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

unzip -q -p "$JAR_SRC" "org/sqlite/native/Mac/$SQLITE_ARCH/libsqlitejdbc.dylib" > "$NATIVE_DIR/libsqlitejdbc.dylib"
chmod 755 "$NATIVE_DIR/libsqlitejdbc.dylib"

cp "$JAR_SRC" "$ENGINE_DIR/ccrec-engine.jar"
zip -q -d "$ENGINE_DIR/ccrec-engine.jar" "org/sqlite/native/*" || true

# 3. Generate AppCDS archive when host arch matches target arch
HOST_ARCH="$(uname -m)"
if [[ "$HOST_ARCH" == "$ARCH" ]]; then
  echo "==> Generating AppCDS archive (ccrec.jsa)..."
  CLASSLIST="$TMP_DIR/classes.lst"
  # Run a quick lightweight invocation to record core startup classes (ignore non-zero usage exit)
  "$RUNTIME_DIR/bin/java" \
    -Djava.awt.headless=true \
    -Dorg.sqlite.lib.path="$NATIVE_DIR" \
    -XX:DumpLoadedClassList="$CLASSLIST" \
    -cp "$ENGINE_DIR/ccrec-engine.jar" \
    dev.ccrec.cli.Main 2>/dev/null || true
  if [[ -s "$CLASSLIST" ]]; then
    "$RUNTIME_DIR/bin/java" \
      -Xshare:dump \
      -XX:SharedClassListFile="$CLASSLIST" \
      -XX:SharedArchiveFile="$ENGINE_DIR/ccrec.jsa" \
      -cp "$ENGINE_DIR/ccrec-engine.jar" >/dev/null 2>&1 || true
  fi
fi

echo "==> Runtime bundle ready:"
du -sh "$RUNTIME_DIR" "$ENGINE_DIR"
