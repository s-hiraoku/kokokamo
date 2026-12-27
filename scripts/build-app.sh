#!/usr/bin/env bash
set -euo pipefail

# Bash 5.2+ expands '&' in ${var//pattern/replacement} to the matched text, which
# breaks xml_escape. Older Bash (including macOS /bin/bash) has no such option.
shopt -u patsub_replacement 2>/dev/null || true

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

CONFIGURATION="release"
OUTPUT_APP="${REPO_ROOT}/dist/kokokamo.app"
BUNDLE_ID="com.kokokamo.app"
APP_VERSION="0.1.0"
BUILD_NUMBER="1"
SIGN_IDENTITY="${KOKOKAMO_SIGN_IDENTITY:--}"
DO_SIGN=1
BINARY_PATH=""
DISABLE_SANDBOX=0

EXECUTABLE_NAME="KokokamoApp"
APP_NAME="kokokamo"
MIN_MACOS_VERSION="14.0"
CAMERA_USAGE_DESCRIPTION="視線推定のために顔と頭の向きを取得します。カメラ映像はメモリ上でのみ処理し、保存や外部送信は行いません。"
COPYRIGHT_TEXT="Copyright © 2026 Hiraoku Shinichi. Licensed under the MIT License."

usage() {
  cat <<'EOF'
Usage: scripts/build-app.sh [options]

Build KokokamoApp with SwiftPM and package it as a macOS .app bundle.

Options:
  -c, --configuration <debug|release>  SwiftPM build configuration (default: release)
  -o, --output <path/to/kokokamo.app>  Output .app bundle path (default: dist/kokokamo.app)
      --bundle-id <id>                 CFBundleIdentifier (default: com.kokokamo.app)
      --version <version>              CFBundleShortVersionString (default: 0.1.0)
      --build-number <number>          CFBundleVersion (default: 1)
      --sign-identity <identity>       codesign identity (default: $KOKOKAMO_SIGN_IDENTITY or "-")
      --no-sign                        Skip codesign
      --binary <path>                  Package an existing executable instead of running swift build
      --disable-sandbox                Pass --disable-sandbox to swift build
  -h, --help                           Show this help message

Examples:
  ./scripts/build-app.sh
  ./scripts/build-app.sh --sign-identity "kokokamo-local-dev"
  KOKOKAMO_SIGN_IDENTITY="kokokamo-local-dev" ./scripts/build-app.sh -c debug
EOF
}

die() {
  echo "Error: $*" >&2
  exit 1
}

require_value() {
  local flag="$1"
  # A lone "-" is valid (ad-hoc --sign-identity); anything else starting with "-" is an option.
  if [[ $# -lt 2 || -z "$2" || "$2" == -?* ]]; then
    die "Option ${flag} requires a non-empty value that is not another option."
  fi
}

xml_escape() {
  local s="$1"
  s="${s//&/&amp;}"
  s="${s//</&lt;}"
  s="${s//>/&gt;}"
  s="${s//\"/&quot;}"
  s="${s//\'/&apos;}"
  printf '%s' "$s"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -c|--configuration)
      require_value "$1" "${2:-}"
      CONFIGURATION="$2"
      shift 2
      ;;
    -o|--output)
      require_value "$1" "${2:-}"
      OUTPUT_APP="$2"
      shift 2
      ;;
    --bundle-id)
      require_value "$1" "${2:-}"
      BUNDLE_ID="$2"
      shift 2
      ;;
    --version)
      require_value "$1" "${2:-}"
      APP_VERSION="$2"
      shift 2
      ;;
    --build-number)
      require_value "$1" "${2:-}"
      BUILD_NUMBER="$2"
      shift 2
      ;;
    --sign-identity)
      require_value "$1" "${2:-}"
      SIGN_IDENTITY="$2"
      DO_SIGN=1
      shift 2
      ;;
    --no-sign)
      DO_SIGN=0
      shift
      ;;
    --binary)
      require_value "$1" "${2:-}"
      BINARY_PATH="$2"
      shift 2
      ;;
    --disable-sandbox)
      DISABLE_SANDBOX=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "Unknown option: $1 (run with --help for usage)"
      ;;
  esac
done

case "${CONFIGURATION}" in
  debug|release) ;;
  *) die "Invalid configuration '${CONFIGURATION}'. Expected 'debug' or 'release'." ;;
esac

while [[ "${OUTPUT_APP}" != "/" && "${OUTPUT_APP}" == */ ]]; do
  OUTPUT_APP="${OUTPUT_APP%/}"
done

case "${OUTPUT_APP}" in
  *.app) ;;
  *) die "Output path must end with '.app': ${OUTPUT_APP}" ;;
esac

OUTPUT_BASENAME="$(basename "${OUTPUT_APP}")"
if [[ "${OUTPUT_BASENAME}" == ".app" ]]; then
  die "Output path must include an application name before '.app': ${OUTPUT_APP}"
fi

if [[ -n "${BINARY_PATH}" ]]; then
  if [[ ! -f "${BINARY_PATH}" ]]; then
    die "Specified binary does not exist: ${BINARY_PATH}"
  fi
else
  SWIFT_ARGS=(-c "${CONFIGURATION}")
  if [[ "${DISABLE_SANDBOX}" -eq 1 ]]; then
    SWIFT_ARGS+=(--disable-sandbox)
  fi

  echo "Building ${EXECUTABLE_NAME} (${CONFIGURATION})..."
  swift build --package-path "${REPO_ROOT}" "${SWIFT_ARGS[@]}" --product "${EXECUTABLE_NAME}"
  BIN_DIR="$(swift build --package-path "${REPO_ROOT}" "${SWIFT_ARGS[@]}" --show-bin-path)"
  BINARY_PATH="${BIN_DIR}/${EXECUTABLE_NAME}"

  if [[ ! -f "${BINARY_PATH}" ]]; then
    die "Built executable not found at expected path: ${BINARY_PATH}"
  fi
fi

OUTPUT_PARENT="$(dirname "${OUTPUT_APP}")"
mkdir -p "${OUTPUT_PARENT}"

STAGING_DIR="$(mktemp -d "${OUTPUT_PARENT}/.kokokamo-bundle.XXXXXX")"
BACKUP_DIR=""
cleanup() {
  # Restore the previous bundle if the new one never reached OUTPUT_APP.
  # BACKUP_DIR is only removed once empty, so a failed restore loses nothing.
  if [[ -n "${BACKUP_DIR}" ]]; then
    local backup_app="${BACKUP_DIR}/${OUTPUT_BASENAME}"
    if [[ -e "${backup_app}" || -L "${backup_app}" ]]; then
      if [[ ! -e "${OUTPUT_APP}" && ! -L "${OUTPUT_APP}" ]] && mv "${backup_app}" "${OUTPUT_APP}"; then
        echo "Restored previous app bundle: ${OUTPUT_APP}" >&2
      else
        echo "Warning: previous app bundle kept at: ${backup_app}" >&2
      fi
    fi
    rmdir "${BACKUP_DIR}" 2>/dev/null || true
  fi
  rm -rf "${STAGING_DIR}"
}
trap cleanup EXIT

STAGED_APP="${STAGING_DIR}/${OUTPUT_BASENAME}"
CONTENTS_DIR="${STAGED_APP}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp "${BINARY_PATH}" "${MACOS_DIR}/${EXECUTABLE_NAME}"
chmod 755 "${MACOS_DIR}/${EXECUTABLE_NAME}"

printf 'APPL????' > "${CONTENTS_DIR}/PkgInfo"

ESCAPED_BUNDLE_ID="$(xml_escape "${BUNDLE_ID}")"
ESCAPED_VERSION="$(xml_escape "${APP_VERSION}")"
ESCAPED_BUILD_NUMBER="$(xml_escape "${BUILD_NUMBER}")"
ESCAPED_EXECUTABLE="$(xml_escape "${EXECUTABLE_NAME}")"
ESCAPED_APP_NAME="$(xml_escape "${APP_NAME}")"
ESCAPED_MIN_MACOS="$(xml_escape "${MIN_MACOS_VERSION}")"
ESCAPED_CAMERA_DESC="$(xml_escape "${CAMERA_USAGE_DESCRIPTION}")"
ESCAPED_COPYRIGHT="$(xml_escape "${COPYRIGHT_TEXT}")"

cat > "${CONTENTS_DIR}/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>ja</string>
	<key>CFBundleDisplayName</key>
	<string>${ESCAPED_APP_NAME}</string>
	<key>CFBundleExecutable</key>
	<string>${ESCAPED_EXECUTABLE}</string>
	<key>CFBundleIdentifier</key>
	<string>${ESCAPED_BUNDLE_ID}</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>${ESCAPED_APP_NAME}</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>${ESCAPED_VERSION}</string>
	<key>CFBundleVersion</key>
	<string>${ESCAPED_BUILD_NUMBER}</string>
	<key>LSMinimumSystemVersion</key>
	<string>${ESCAPED_MIN_MACOS}</string>
	<key>LSUIElement</key>
	<true/>
	<key>NSCameraUsageDescription</key>
	<string>${ESCAPED_CAMERA_DESC}</string>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>NSHumanReadableCopyright</key>
	<string>${ESCAPED_COPYRIGHT}</string>
	<key>NSPrincipalClass</key>
	<string>NSApplication</string>
</dict>
</plist>
EOF

if command -v plutil >/dev/null 2>&1; then
  plutil -lint "${CONTENTS_DIR}/Info.plist" >/dev/null
fi

if [[ "${DO_SIGN}" -eq 1 ]]; then
  if ! command -v codesign >/dev/null 2>&1; then
    die "codesign command not found. Pass --no-sign to skip signing."
  fi
  echo "Signing ${OUTPUT_BASENAME} with identity '${SIGN_IDENTITY}'..."
  codesign --force --sign "${SIGN_IDENTITY}" "${STAGED_APP}"
  codesign --verify --strict "${STAGED_APP}"
  if [[ "${SIGN_IDENTITY}" == "-" ]]; then
    echo "Note: Signed with ad-hoc identity ('-'). Rebuilding changes CDHash and may reset macOS Camera/Accessibility permissions. See README.md for fixed local signing."
  fi
fi

if [[ -e "${OUTPUT_APP}" || -L "${OUTPUT_APP}" ]]; then
  BACKUP_DIR="$(mktemp -d "${OUTPUT_PARENT}/.kokokamo-backup.XXXXXX")"
  mv "${OUTPUT_APP}" "${BACKUP_DIR}/${OUTPUT_BASENAME}"
fi
mv "${STAGED_APP}" "${OUTPUT_APP}"

if [[ -n "${BACKUP_DIR}" ]]; then
  rm -rf "${BACKUP_DIR}" || echo "Warning: could not remove old app bundle backup: ${BACKUP_DIR}" >&2
  BACKUP_DIR=""
fi

echo "Created app bundle: ${OUTPUT_APP}"
