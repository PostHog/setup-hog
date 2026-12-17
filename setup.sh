#!/usr/bin/env bash
# `setup.sh resolve` picks the hog version and the archive for this runner.
# `setup.sh install` downloads that archive, checks it, and puts hog on PATH.
set -euo pipefail

releases="https://releases.posthog.com/hog"
# hog is released from PostHog/hog, where every release has a v<version> tag. Releases up to 1.2.1
# were cut from the monorepo before hog moved, so their GitHub releases stay there under hog/v tags.
hog_repo="https://github.com/PostHog/hog"
monorepo="https://github.com/PostHog/posthog"
# The version goes into URLs and paths, so it is checked against this wherever it comes from. curl
# resolves ../ in a URL, so a version such as 1.0.0/../.. could point the checksum at another repository.
exact_version='^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$'

# Writes to stdout when $2 is -. GitHub's download servers sometimes answer with a status curl doesn't
# count as transient, such as 618, so every error is retried.
fetch() {
    curl --proto '=https' --tlsv1.2 -fsSL --retry 3 --retry-all-errors --connect-timeout 10 -o "$2" "$1"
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
    latest=$(fetch "$releases/latest/manifest.json" - 2>/dev/null |
        sed -n 's/^ *"version": *"\([^"]*\)".*/\1/p' | head -n1 || true)
    if [[ "$latest" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && [[ "$latest" == "$prefix".* ]]; then
        echo "$latest"
        return
    fi
    if ! command -v git >/dev/null 2>&1; then
        echo "::error title=git not found::hog $latest is the latest release, so finding the newest $prefix.x needs git to list the release tags. Install git, or set the version input to an exact version." >&2
        exit 1
    fi
    # PostHog/hog carries the tags of the monorepo releases too, so its tags list every release.
    git ls-remote --tags --refs "$hog_repo" "v$prefix.*" |
        sed 's#.*refs/tags/v##' |
        grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' |
        sort -t. -k1,1n -k2,2n -k3,3n |
        tail -n1 || true
}

# Prints where the files of hog $1's GitHub release download from.
release_downloads() {
    local major minor patch
    IFS=. read -r major minor patch <<<"${1%%-*}"
    # 10# reads 08 as eight, where bash would take a leading zero for octal.
    if ((10#$major < 1 || (10#$major == 1 && (10#$minor < 2 || (10#$minor == 2 && 10#$patch <= 1))))); then
        echo "$monorepo/releases/download/hog%2Fv$1"
    else
        echo "$hog_repo/releases/download/v$1"
    fi
}

resolve() {
    local requested version target arch file
    requested="${INPUT_VERSION#v}"
    if [[ "$requested" =~ $exact_version ]]; then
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

    # RUNNER_ARCH is the runner's own architecture. uname -m can't be trusted on its own, because Git
    # Bash runs as x64 under emulation on Windows on Arm.
    case "${RUNNER_ARCH:-$(uname -m)}" in
        X64 | x86_64) arch=x64 ;;
        ARM64 | aarch64 | arm64) arch=arm64 ;;
        *)
            echo "::error title=Unsupported runner::hog runs on x64 and arm64. This runner is ${RUNNER_ARCH:-$(uname -m)}."
            exit 1
            ;;
    esac
    case "$(uname -s)" in
        Linux) target="linux-$arch" ;;
        Darwin) target="darwin-$arch" ;;
        MINGW* | MSYS* | CYGWIN*) target="windows-$arch" ;;
        *)
            echo "::error title=Unsupported runner::hog runs on Linux, macOS and Windows. This runner is $(uname -s)."
            exit 1
            ;;
    esac

    # musl systems such as Alpine have a loader named ld-musl-<arch>.so.1. A glibc system can have
    # one too, from a musl package, and the musl hog doesn't run there, so glibc wins whenever it's
    # present.
    if [ "${target%%-*}" = linux ] && ! getconf GNU_LIBC_VERSION >/dev/null 2>&1; then
        for loader in /lib/ld-musl-* /usr/lib/ld-musl-*; do
            if [ -e "$loader" ]; then
                target="$target-musl"
                break
            fi
        done
    fi
    if [ "${target%%-*}" = windows ]; then
        file="hog-$target.zip"
    else
        file="hog-$target.tar.gz"
    fi

    {
        echo "version=$version"
        echo "file=$file"
    } >>"$GITHUB_OUTPUT"
    echo "hog $version, $file"
}

install() {
    local version="$HOG_VERSION" file="$HOG_FILE" archive="$HOG_ARCHIVE_DIR/$HOG_FILE"
    local sums dir expected actual downloads exe=""
    if ! [[ "$version" =~ $exact_version ]]; then
        echo "::error title=Invalid version::'$version' is not a hog version."
        exit 1
    fi
    downloads=$(release_downloads "$version")
    dir="$RUNNER_TEMP/hog-$version"
    sums="$RUNNER_TEMP/hog-$version-SHA256SUMS"

    # The checksum always comes from the GitHub release, so the bucket, the GitHub release and the
    # cache would all have to hold the same wrong file for a bad archive to pass.
    if ! fetch "$downloads/SHA256SUMS" "$sums"; then
        echo "::error title=No hog release::Couldn't download the SHA256SUMS of hog $version from its GitHub release. Check the version input, then re-run the job in case GitHub failed."
        exit 1
    fi
    expected=$(awk -v file="$file" '$2 == file { print $1 }' "$sums")
    if [ -z "$expected" ]; then
        echo "::error title=No hog build::hog $version has no $file."
        exit 1
    fi

    mkdir -p "$HOG_ARCHIVE_DIR"
    actual=""
    if [ -f "$archive" ]; then
        actual=$(sha256 "$archive")
    fi
    if [ "$actual" = "$expected" ]; then
        echo "hog $version comes from the cache."
    else
        # One quick try at releases.posthog.com, because the GitHub release is the fallback.
        if ! curl --proto '=https' --tlsv1.2 -fsSL --retry 1 --connect-timeout 10 -o "$archive" "$releases/v$version/$file"; then
            echo "Couldn't download $file from releases.posthog.com, so it comes from the GitHub release."
            fetch "$downloads/$file" "$archive"
        fi
        actual=$(sha256 "$archive")
    fi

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
            # Windows' own tar reads zip archives. Newer Git for Windows releases ship no unzip, and
            # the tar Git for Windows puts first on PATH is GNU tar, which can't read zip.
            "$(cygpath -S)/tar.exe" -xf "$archive" -C "$dir"
            ;;
        *) tar -xzf "$archive" -C "$dir" ;;
    esac
    # GITHUB_PATH and the outputs need a Windows path, such as D:/a/_temp/hog-1.0.0.
    if [ -n "$exe" ]; then
        dir=$(cygpath -m "$dir")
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
