#!/bin/bash
# ==============================================================================
# Script: publish_packages.sh
# Purpose: Collect custom APK packages and kernel modules into two signed APK
#          repositories for GitHub Pages using OpenWrt 25 ECDSA prime256v1 keys:
#          1. Unversioned userland feed:
#             releases/25.12-SNAPSHOT/targets/ipq53xx/<subtarget>/packages
#          2. Versioned kernel/kmod feed (by prepare_config.sh build date):
#             releases/25.12-<YYYYMMDD>/targets/ipq53xx/<subtarget>/packages
# ==============================================================================

set -euo pipefail

# 1. Parameter check
if [ $# -lt 1 ]; then
    echo "Usage: $0 <path_to_github_pages_repo> [subtarget] [build_date]"
    echo "Example: $0 /home/romikb/romikb.github.io ipq53xx_32"
    echo "Example: $0 /home/romikb/romikb.github.io ipq53xx_32 20261214"
    exit 1
fi

GHPAGES_ROOT="$1"
SUBTARGET="${2:-ipq53xx_32}"
BUILD_DATE_ARG="${3:-${BUILD_DATE:-}}"
TOPDIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

ARCH_NAME="arm_cortex-a7_neon-vfpv4"
TARGET_PKG_DIR="${TOPDIR}/bin/targets/ipq53xx/${SUBTARGET}/packages"
FEEDS_DIR="${TOPDIR}/bin/packages/${ARCH_NAME}"

# OpenWrt 25 APK keys (ECDSA prime256v1 PEM format)
KEY_APK_SEC="${BUILD_KEY_APK_SEC:-${TOPDIR}/private-key.pem}"
KEY_APK_PUB="${BUILD_KEY_APK_PUB:-${TOPDIR}/public-key.pem}"
APK_HOST_BIN="${TOPDIR}/staging_dir/host/bin/apk"
INDEX_JSON_SCRIPT="${TOPDIR}/scripts/make-index-json.py"

# Resolve version tag (25.12-<YYYYMMDD>) from explicit override, config.buildinfo, or .config
extract_config_version() {
    local cfg="$1"
    [ -f "${cfg}" ] || return 1
    sed -n 's/^CONFIG_VERSION_NUMBER="\([^"]*\)"$/\1/p' "${cfg}" | head -n 1
}

resolve_version_tag() {
    local raw_ver=""

    if [ -n "${BUILD_DATE_ARG}" ]; then
        case "${BUILD_DATE_ARG}" in
            25.12-*)
                echo "${BUILD_DATE_ARG}"
                ;;
            *)
                echo "25.12-${BUILD_DATE_ARG}"
                ;;
        esac
        return 0
    fi

    raw_ver="$(extract_config_version "${TOPDIR}/bin/targets/ipq53xx/${SUBTARGET}/config.buildinfo" || true)"
    if [ -z "${raw_ver}" ]; then
        raw_ver="$(extract_config_version "${TOPDIR}/.config" || true)"
    fi

    if [ -z "${raw_ver}" ] || [ "${raw_ver}" = "25.12-SNAPSHOT" ]; then
        echo "Error: Could not determine dated CONFIG_VERSION_NUMBER (got '${raw_ver:-empty}')." >&2
        echo "Run ./vendor_scripts/prepare_config.sh or pass build_date as 3rd argument / BUILD_DATE env var." >&2
        exit 1
    fi

    echo "${raw_ver}"
}

VERSION_TAG="$(resolve_version_tag)"
REL_BASE_PATH="releases/25.12-SNAPSHOT/targets/ipq53xx/${SUBTARGET}/packages"
REL_KMODS_PATH="releases/${VERSION_TAG}/targets/ipq53xx/${SUBTARGET}/packages"
DEST_BASE_DIR="${GHPAGES_ROOT}/${REL_BASE_PATH}"
DEST_KMODS_DIR="${GHPAGES_ROOT}/${REL_KMODS_PATH}"

# Helper function to identify proprietary vendor packages
is_vendor_package() {
    local pkg_path="$1"
    local filename
    filename="$(basename "${pkg_path}")"

    # Match packages with -vendor in name (e.g. qca-firmware-vendor-rd15-*, libc-vendor-*)
    case "${filename}" in
        *-vendor*|*-vendor_*)
            return 0
            ;;
    esac

    # Match packages present in vendor_feed directory
    if [ -d "${TOPDIR}/vendor_feed" ]; then
        for vdir in "${TOPDIR}/vendor_feed"/*; do
            [ -d "${vdir}" ] || continue
            local vname
            vname="$(basename "${vdir}")"
            if [[ "${filename}" == "${vname}"-* ]] || [[ "${filename}" == "${vname}"_* ]]; then
                return 0
            fi
        done
    fi

    return 1
}

# Helper function to identify kernel and kmod packages tied to kernel vermagic
is_kernel_package() {
    local filename
    filename="$(basename "$1")"

    case "${filename}" in
        kernel-*.apk|kmod-*.apk)
            return 0
            ;;
    esac

    return 1
}

# Generate signed APK index, metadata, public key, and checksums for a target directory
publish_repo() {
    local repo_dir="$1"
    local label="$2"
    local pkg_count="$3"

    if [ "${pkg_count}" -eq 0 ]; then
        echo "Error: No packages found for ${label} repository (${repo_dir})! Run build first." >&2
        exit 1
    fi

    echo ""
    echo "--- Indexing ${label} repository (${pkg_count} packages) ---"
    (
        cd "${repo_dir}"

        echo "Generating signed APK repository index (packages.adb)..."
        "${APK}" mkndx \
            --root "${TOPDIR}" \
            --keys-dir "${TOPDIR}" \
            --allow-untrusted \
            --sign "${KEY_APK_SEC}" \
            --output packages.adb \
            *.apk

        echo "Verifying APK repository index signature..."
        if "${APK}" verify --keys-dir "${TOPDIR}" packages.adb >/dev/null 2>&1; then
            echo "==> Signature verification: SUCCESS (OK)"
        else
            echo "==> Signature verification: FAILED!" >&2
            exit 1
        fi

        # Generate index.json if helper script is available
        if [ -f "${INDEX_JSON_SCRIPT}" ] && command -v python3 >/dev/null 2>&1; then
            echo "Generating index.json..."
            "${APK}" adbdump --format json packages.adb | \
                python3 "${INDEX_JSON_SCRIPT}" -f apk -a "${ARCH_NAME}" - > index.json
        fi

        # Copy public key to repository root so clients can install it into /etc/apk/keys/
        echo "Publishing public key: public-key.pem"
        cp "${KEY_APK_PUB}" "${repo_dir}/public-key.pem"

        # Generate sha256 checksums
        echo "Generating sha256sums..."
        find . -maxdepth 1 -type f -not -name 'sha256sums' -printf "%P\n" | sort | \
            xargs -r sha256sum > sha256sums

        echo "Files created in ${repo_dir}:"
        ls -lh packages.adb public-key.pem index.json sha256sums
    )
}

# 2. Prerequisites validation
if [ ! -f "${KEY_APK_SEC}" ]; then
    echo "Error: APK private key '${KEY_APK_SEC}' not found!" >&2
    echo "Generate it or run a build first: openssl ecparam -name prime256v1 -genkey -noout -out ${KEY_APK_SEC}" >&2
    exit 1
fi

if [ ! -f "${KEY_APK_PUB}" ]; then
    echo "Error: APK public key '${KEY_APK_PUB}' not found!" >&2
    echo "Generate it via: openssl ec -in ${KEY_APK_SEC} -pubout > ${KEY_APK_PUB}" >&2
    exit 1
fi

if [ -x "${APK_HOST_BIN}" ]; then
    APK="${APK_HOST_BIN}"
elif command -v apk >/dev/null 2>&1; then
    APK="apk"
else
    echo "Error: 'apk' host utility not found in staging_dir/host/bin or PATH!" >&2
    exit 1
fi

echo "=== Preparing GitHub Pages package repositories ==="
echo "Subtarget:         ${SUBTARGET}"
echo "Version tag:       ${VERSION_TAG}"
echo "Source:            ${TOPDIR}"
echo "Userland dest:     ${DEST_BASE_DIR}"
echo "Kernel/kmod dest:  ${DEST_KMODS_DIR}"
echo "Keys:              ${KEY_APK_SEC} / ${KEY_APK_PUB}"

# 3. Clean old packages in both destination directories (only current version_tag for kmods)
echo "Cleaning old packages and indices in destinations..."
rm -rf "${DEST_BASE_DIR}" "${DEST_KMODS_DIR}"
mkdir -p "${DEST_BASE_DIR}" "${DEST_KMODS_DIR}"

# 4. Copy target-specific packages, splitting kernel/kmod from userland
base_count=0
kmods_count=0

if [ -d "${TARGET_PKG_DIR}" ]; then
    echo "Copying target packages from: ${TARGET_PKG_DIR}"
    for pkg in "${TARGET_PKG_DIR}"/*.apk; do
        [ -e "${pkg}" ] || continue
        if is_vendor_package "${pkg}"; then
            echo "Skipping nonshared vendor package: $(basename "${pkg}")"
            continue
        fi
        if is_kernel_package "${pkg}"; then
            cp "${pkg}" "${DEST_KMODS_DIR}/"
            kmods_count=$((kmods_count + 1))
        else
            cp "${pkg}" "${DEST_BASE_DIR}/"
            base_count=$((base_count + 1))
        fi
    done
else
    echo "Warning: Target packages directory '${TARGET_PKG_DIR}' does not exist!"
fi

# 5. Copy custom feeds, excluding standard upstream feeds and proprietary vendor_feed
if [ -d "${FEEDS_DIR}" ]; then
    for feed_path in "${FEEDS_DIR}"/*; do
        [ -d "${feed_path}" ] || continue
        feed_name="$(basename "${feed_path}")"

        # Exclude standard upstream feeds and proprietary vendor_feed
        case "${feed_name}" in
            base|luci|packages|routing|telephony|video|vendor_feed)
                echo "Skipping excluded feed: ${feed_name}"
                continue
                ;;
            *)
                echo "Copying custom feed packages from: ${feed_name}"
                for pkg in "${feed_path}"/*.apk; do
                    [ -e "${pkg}" ] || continue
                    if is_vendor_package "${pkg}"; then
                        echo "Skipping nonshared vendor package: $(basename "${pkg}")"
                        continue
                    fi
                    if is_kernel_package "${pkg}"; then
                        cp "${pkg}" "${DEST_KMODS_DIR}/"
                        kmods_count=$((kmods_count + 1))
                    else
                        cp "${pkg}" "${DEST_BASE_DIR}/"
                        base_count=$((base_count + 1))
                    fi
                done
                ;;
        esac
    done
fi

echo "Copied packages: userland=${base_count}, kernel/kmod=${kmods_count}"

# 6. Generate APK repository indices & sign with ECDSA key
publish_repo "${DEST_BASE_DIR}" "userland" "${base_count}"
publish_repo "${DEST_KMODS_DIR}" "kernel/kmod (${VERSION_TAG})" "${kmods_count}"

echo ""
echo "=== Repositories successfully published ==="
echo "Userland:     ${DEST_BASE_DIR}"
echo "Kernel/kmod:  ${DEST_KMODS_DIR}"
