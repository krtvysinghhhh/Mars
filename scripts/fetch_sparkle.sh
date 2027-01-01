#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

SPARKLE_VERSION="2.11.2"
SPARKLE_SHA256="5bf1bedbee125ed4de7fa2499969976ba5bd8e2a5bd0c2e3a6ad8757178ac528"
SPARKLE_URL="https://github.com/sparkle-project/Sparkle/releases/download/${SPARKLE_VERSION}/Sparkle-${SPARKLE_VERSION}.tar.xz"
SPARKLE_DIR="${MARS_SPARKLE_DIR:-$PWD/target/sparkle}"
ARCHIVE="${SPARKLE_DIR}/Sparkle-${SPARKLE_VERSION}.tar.xz"

if [ -d "${SPARKLE_DIR}/Sparkle.framework" ] && [ -x "${SPARKLE_DIR}/bin/sign_update" ]; then
    exit 0
fi

mkdir -p "${SPARKLE_DIR}"
if [ ! -f "${ARCHIVE}" ]; then
    curl -fsSL -o "${ARCHIVE}" "${SPARKLE_URL}"
fi

actual_sha="$(shasum -a 256 "${ARCHIVE}" | awk '{print $1}')"
if [ "${actual_sha}" != "${SPARKLE_SHA256}" ]; then
    rm -f "${ARCHIVE}"
    echo "Sparkle ${SPARKLE_VERSION} SHA-256 mismatch: expected ${SPARKLE_SHA256}, got ${actual_sha}" >&2
    exit 1
fi

tar -xJf "${ARCHIVE}" -C "${SPARKLE_DIR}"
test -d "${SPARKLE_DIR}/Sparkle.framework"
test -x "${SPARKLE_DIR}/bin/sign_update"
