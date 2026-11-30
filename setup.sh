#!/usr/bin/env bash
# `setup.sh resolve` picks the hog version and the archive for this runner.
# `setup.sh install` downloads that archive, checks it, and puts hog on PATH.
set -euo pipefail

releases="https://releases.posthog.com/hog"
github="https://github.com/PostHog/posthog/releases/download"

fetch() {
    curl --proto '=https' --tlsv1.2 -fsSL --retry 3 --connect-timeout 10 -o "$2" "$1"
}

# Hashes stdin, because sha256sum prefixes its output with a backslash when the file name has one, as
# Windows paths such as D:\a\_temp do.
sha256() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum <"$1" | awk '{ print $1 }'
    else
        # macOS runners have shasum but not sha256sum.
        shasum -a 256 <"$1" | awk '{ print $1 }'
    fi
}

# Prints the newest stable hog whose version starts with $1, such as 1 or 1.2.
newest_matching() {
    local prefix="$1" latest
    # The latest manifest names the newest stable release, which matches the prefix unless a newer
    # major or minor came out since.
    latest=$(curl --proto '=https' --tlsv1.2 -fsSL --retry 3 --connect-timeout 10 "$releases/latest/manifest.json" 2>/dev/null |
        sed -n 's/^ *"version": *"\([^"]*\)".*/\1/p' | head -n1 || true)
    if [[ "$latest" == "$prefix".* ]]; then
        echo "$latest"
        return
    fi
    if ! command -v git >/dev/null 2>&1; then
        echo "::error title=git not found::hog $latest is the latest release, so finding the newest $prefix.x needs git to list the release tags. Install git, or set the version input to an exact version." >&2
        exit 1
    fi
    git ls-remote --tags --refs https://github.com/PostHog/posthog "hog/v$prefix.*" |
        sed 's#.*refs/tags/hog/v##' |
        grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' |
        sort -t. -k1,1n -k2,2n -k3,3n |
        tail -n1 || true
}

resolve() {
    local requested version target os arch file
    requested="${INPUT_VERSION#v}"
    if [[ "$requested" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]]; then
        version="$requested"
    elif [[ "$requested" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
        version=$(newest_matching "$requested")
        if [ -z "$version" ]; then
            echo "::error title=No hog release::No stable hog release matches $requested."
            exit 1
        fi
    else
        echo "::error title=Invalid version::The version input is '$INPUT_VERSION'. Use a major version such as 1, a minor version such as 1.2, or an exact version such as 1.2.3."
        exit 1
    fi

    case "$(uname -s)" in
        Linux) os=linux ;;
        Darwin) os=darwin ;;
        MINGW* | MSYS* | CYGWIN*) os=windows ;;
        *)
            echo "::error title=Unsupported runner::hog runs on Linux, macOS and Windows. This runner is $(uname -s)."
            exit 1
            ;;
    esac
    case "$os/$(uname -m)" in
        linux/x86_64 | windows/x86_64) arch=x64 ;;
        linux/aarch64 | linux/arm64) arch=arm64 ;;
        darwin/arm64) arch=arm64 ;;
        # A shell under Rosetta reports x86_64 on Apple silicon, where the native build is faster.
        darwin/x86_64)
            if [ "$(sysctl -n sysctl.proc_translated 2>/dev/null || true)" = 1 ]; then
                arch=arm64
            else
                arch=x64
            fi
            ;;
        *)
            echo "::error title=Unsupported runner::hog runs on x64 and arm64. This runner is $(uname -s) on $(uname -m)."
            exit 1
            ;;
    esac
    # Git Bash runs as x64 under emulation on Windows on Arm, so uname can't tell the two apart.
    if [ "$os" = windows ] && [ "${RUNNER_ARCH:-}" = ARM64 ]; then
        arch=arm64
    fi
    target="$os-$arch"
    # musl systems such as Alpine have a loader named ld-musl-<arch>.so.1. A glibc system can have
    # one too, from a musl package, and the musl hog doesn't run there, so glibc wins whenever it's
    # present.
    if [ "$os" = linux ] && ! getconf GNU_LIBC_VERSION >/dev/null 2>&1; then
        for loader in /lib/ld-musl-* /usr/lib/ld-musl-*; do
            if [ -e "$loader" ]; then
                target="$target-musl"
                break
            fi
        done
    fi
    if [ "$os" = windows ]; then
        file="hog-$target.zip"
    else
        file="hog-$target.tar.gz"
    fi

    {
        echo "version=$version"
        echo "target=$target"
        echo "file=$file"
    } >>"$GITHUB_OUTPUT"
    echo "hog $version, $file"
}

install() {
    local version="$HOG_VERSION" file="$HOG_FILE" archive="$HOG_ARCHIVE_DIR/$HOG_FILE"
    local sums dir expected actual exe=""
    dir="$RUNNER_TEMP/hog-$version"
    sums="$RUNNER_TEMP/hog-$version-SHA256SUMS"

    # The checksum always comes from the GitHub release, so the bucket, the GitHub release and the
    # cache would all have to hold the same wrong file for a bad archive to pass.
    if ! fetch "$github/hog%2Fv$version/SHA256SUMS" "$sums"; then
        echo "::error title=No hog release::There is no hog $version release on GitHub. Check the version input."
        exit 1
    fi
    expected=$(awk -v file="$file" '$2 == file { print $1 }' "$sums")
    if [ -z "$expected" ]; then
        echo "::error title=No hog build::hog $version has no $file."
        exit 1
    fi

    mkdir -p "$HOG_ARCHIVE_DIR"
    if [ -f "$archive" ] && [ "$(sha256 "$archive")" = "$expected" ]; then
        echo "hog $version comes from the cache."
    else
        rm -f "$archive"
        if ! fetch "$releases/v$version/$file" "$archive"; then
            echo "Couldn't download $file from releases.posthog.com, so it comes from the GitHub release."
            fetch "$github/hog%2Fv$version/$file" "$archive"
        fi
        echo "downloaded=true" >>"$GITHUB_OUTPUT"
    fi

    actual=$(sha256 "$archive")
    if [ "$actual" != "$expected" ]; then
        echo "::error title=hog checksum mismatch::$file doesn't match the checksum in the hog $version GitHub release."
        exit 1
    fi
    # The sha256 input lists one checksum per runner type the workflow uses, so a matrix can pin
    # all of them.
    if [ -n "${INPUT_SHA256:-}" ] && ! tr '[:upper:]' '[:lower:]' <<<"$INPUT_SHA256" | tr -s ' ,\r\n' '\n' | grep -qx "$actual"; then
        echo "::error title=hog checksum not pinned::$file of hog $version has the checksum $actual, which the sha256 input doesn't list."
        exit 1
    fi

    # The whole archive, because hog starts hog-worker for error tracking files only from its own
    # folder. It is unpacked on every run, so the binaries always come from the archive checked above.
    rm -rf "$dir"
    mkdir -p "$dir"
    case "$file" in
        *.zip)
            exe=.exe
            if command -v unzip >/dev/null 2>&1; then
                unzip -q -o "$archive" -d "$dir"
            else
                # shellcheck disable=SC2016 # PowerShell expands $env:, not bash.
                ARCHIVE="$archive" DEST="$dir" \
                    pwsh -NoProfile -Command 'Expand-Archive -Force -LiteralPath $env:ARCHIVE -DestinationPath $env:DEST'
            fi
            ;;
        *) tar -xzf "$archive" -C "$dir" ;;
    esac
    if [ -n "$exe" ] && command -v cygpath >/dev/null 2>&1; then
        dir=$(cygpath -w "$dir")
        dir="${dir//\\//}"
    fi

    # hog 0.1.0 archives hold no hog-worker, so that output stays empty for them.
    local worker=""
    if [ -f "$dir/hog-worker$exe" ]; then
        worker="$dir/hog-worker$exe"
    fi
    {
        echo "hog-path=$dir/hog$exe"
        echo "hog-worker-path=$worker"
    } >>"$GITHUB_OUTPUT"
    echo "$dir" >>"$GITHUB_PATH"
    # The workflow picks the version, so hog's own notice to upgrade is noise in the job log.
    echo "HOG_NO_UPDATE_CHECK=1" >>"$GITHUB_ENV"
    echo "Installed hog $version at $dir/hog$exe"
}

case "${1:-}" in
    resolve) resolve ;;
    install) install ;;
    *)
        echo "usage: setup.sh resolve|install" >&2
        exit 2
        ;;
esac
