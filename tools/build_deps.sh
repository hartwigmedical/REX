#!/usr/bin/env bash
# Builds the native libraries and aligners REX bundles, with the newest SDK
# installed but for the oldest macOS REX supports.
#
#   tools/build_deps.sh <prefix> <minimum macOS>
#
# Homebrew's builds target the macOS they were built on, so bundling them made
# a REX built on the newest macOS unable to run on anything older. Each source
# comes from its project's own release, is checked against the checksum pinned
# here, and is built into <prefix> once; a run with nothing new to build does
# nothing. To move to a newer release, change its version and checksum.
set -euo pipefail

PREFIX=$1
MIN_MACOS=$2

LIBDEFLATE=1.26 LIBDEFLATE_SHA=bba03fffc5538576213675ce6968fcff6ce2e67d82e4d5febea2d05f9f13cf85
XZ=5.8.4        XZ_SHA=0014c7886930454fe8bd4228665b51af55eeae560ea135c9c4cd33f55b2591d9
HTSLIB=1.24     HTSLIB_SHA=28a8de191381c7a97a35675ceac76fa1ea95e7b678d6a2e9d600a7874e4077de
BWA=0.7.19      BWA_SHA=cdff5db67652c5b805a3df08c4e813a822c65791913eccfb3cf7d528588f37bc
MINIMAP2=2.31   MINIMAP2_SHA=bff334a0e4512644e2f3e29944aeec408f49450f4f74dc39fe89e5273869255b
BWA_MEM2=2.3    BWA_MEM2_SHA=0c48a1ea800af499ae7264b4c8908c4ca35fbe5a7df2ad6106c79aa94bb49cbb
SSE2NEON=1.9.1  SSE2NEON_SHA=78632498a57bf7e080e84cb8d74c47ce93b204cece77eab79de2908eb8bc92ed

# The newest SDK, and a deployment target that clang and ld both read.
SDKROOT="$(xcrun --show-sdk-path)"
export SDKROOT
export MACOSX_DEPLOYMENT_TARGET="$MIN_MACOS"
JOBS="$(sysctl -n hw.ncpu)"

WORK="$PREFIX/.work"
mkdir -p "$PREFIX/bin" "$PREFIX/include" "$PREFIX/lib" "$WORK"

# fetch <url> <sha256> <file>: downloads once, and refuses a file that does not match.
fetch() {
    local file="$WORK/$3"
    if [ ! -f "$file" ]; then
        curl -fsSL -o "$file.part" "$1"
        mv "$file.part" "$file"
    fi
    if ! echo "$2  $file" | shasum -a 256 -c --status -; then
        rm -f "$file"
        echo "error: $3 does not match its pinned checksum" >&2
        exit 1
    fi
}

# unpack <archive> <directory>: a fresh copy of the source, so no earlier build leaks in.
unpack() {
    rm -rf "${WORK:?}/$2"
    tar -xf "$WORK/$1" -C "$WORK"
}

# quietly <log> <command...>: runs it with its output in a log, shown only when it fails.
quietly() {
    local log="$WORK/$1.log"
    shift
    if ! "$@" > "$log" 2>&1; then
        tail -25 "$log" >&2
        echo "error: $1 failed, the whole log is $log" >&2
        exit 1
    fi
}

# needs <name> <version>: true until this version is built for this target.
needs() { [ ! -f "$PREFIX/.built-$1-$2" ]; }
built() { touch "$PREFIX/.built-$1-$2"; }

if needs libdeflate "$LIBDEFLATE"; then
    echo "==> libdeflate $LIBDEFLATE"
    fetch "https://github.com/ebiggers/libdeflate/archive/refs/tags/v$LIBDEFLATE.tar.gz" \
        "$LIBDEFLATE_SHA" "libdeflate-$LIBDEFLATE.tar.gz"
    unpack "libdeflate-$LIBDEFLATE.tar.gz" "libdeflate-$LIBDEFLATE"
    # Its own build is CMake, which a plain Mac lacks. The library is a few C
    # files with nothing to configure, so they are compiled directly.
    (cd "$WORK/libdeflate-$LIBDEFLATE" \
        && quietly libdeflate clang -O2 -fPIC -fvisibility=hidden -dynamiclib lib/*.c lib/*/*.c \
            -install_name "$PREFIX/lib/libdeflate.0.dylib" -o "$PREFIX/lib/libdeflate.0.dylib" \
        && cp libdeflate.h "$PREFIX/include/")
    ln -sf libdeflate.0.dylib "$PREFIX/lib/libdeflate.dylib"
    built libdeflate "$LIBDEFLATE"
fi
# The pkg-config file its own build would install, through which REX's native
# engine links the same libdeflate htslib does.
if [ ! -f "$PREFIX/lib/pkgconfig/libdeflate.pc" ]; then
    mkdir -p "$PREFIX/lib/pkgconfig"
    printf '%s\n' "prefix=$PREFIX" 'libdir=${prefix}/lib' 'includedir=${prefix}/include' '' \
        'Name: libdeflate' 'Description: DEFLATE, zlib and gzip' "Version: $LIBDEFLATE" \
        'Libs: -L${libdir} -ldeflate' 'Cflags: -I${includedir}' > "$PREFIX/lib/pkgconfig/libdeflate.pc"
fi

if needs xz "$XZ"; then
    echo "==> xz $XZ"
    fetch "https://github.com/tukaani-project/xz/releases/download/v$XZ/xz-$XZ.tar.gz" \
        "$XZ_SHA" "xz-$XZ.tar.gz"
    unpack "xz-$XZ.tar.gz" "xz-$XZ"
    # Only liblzma, which is all htslib uses.
    (cd "$WORK/xz-$XZ" \
        && quietly xz-configure ./configure --prefix="$PREFIX" --disable-static --disable-nls \
            --disable-doc --disable-scripts --disable-xz --disable-xzdec --disable-lzmadec \
            --disable-lzmainfo --disable-lzma-links \
        && quietly xz make -j"$JOBS" install)
    built xz "$XZ"
fi

if needs htslib "$HTSLIB"; then
    echo "==> htslib $HTSLIB"
    fetch "https://github.com/samtools/htslib/releases/download/$HTSLIB/htslib-$HTSLIB.tar.bz2" \
        "$HTSLIB_SHA" "htslib-$HTSLIB.tar.bz2"
    unpack "htslib-$HTSLIB.tar.bz2" "htslib-$HTSLIB"
    # As Homebrew configures it. libcurl, for http(s) and gs://, and libz and
    # libbz2 come with macOS.
    (cd "$WORK/htslib-$HTSLIB" \
        && quietly htslib-configure ./configure --prefix="$PREFIX" --enable-libcurl \
            --with-libdeflate CPPFLAGS="-I$PREFIX/include" LDFLAGS="-L$PREFIX/lib" \
        && quietly htslib make -j"$JOBS" install)
    built htslib "$HTSLIB"
fi

if needs bwa "$BWA"; then
    echo "==> bwa $BWA"
    fetch "https://raw.githubusercontent.com/DLTcollab/sse2neon/v$SSE2NEON/sse2neon.h" \
        "$SSE2NEON_SHA" sse2neon.h
    fetch "https://github.com/lh3/bwa/archive/refs/tags/v$BWA.tar.gz" "$BWA_SHA" "bwa-$BWA.tar.gz"
    unpack "bwa-$BWA.tar.gz" "bwa-$BWA"
    # On Apple silicon its SSE2 code builds through sse2neon, as Homebrew's does.
    (cd "$WORK/bwa-$BWA" && CPATH="$WORK" quietly bwa make -j"$JOBS" CC=clang)
    cp "$WORK/bwa-$BWA/bwa" "$PREFIX/bin/"
    built bwa "$BWA"
fi

if needs minimap2 "$MINIMAP2"; then
    echo "==> minimap2 $MINIMAP2"
    fetch "https://github.com/lh3/minimap2/archive/refs/tags/v$MINIMAP2.tar.gz" \
        "$MINIMAP2_SHA" "minimap2-$MINIMAP2.tar.gz"
    unpack "minimap2-$MINIMAP2.tar.gz" "minimap2-$MINIMAP2"
    (cd "$WORK/minimap2-$MINIMAP2" && quietly minimap2 make -j"$JOBS" arm_neon=1 aarch64=1)
    cp "$WORK/minimap2-$MINIMAP2/minimap2" "$PREFIX/bin/"
    built minimap2 "$MINIMAP2"
fi

if needs bwa-mem2 "$BWA_MEM2"; then
    echo "==> bwa-mem2 $BWA_MEM2 (Intel, runs under Rosetta, takes a few minutes)"
    fetch "https://github.com/bwa-mem2/bwa-mem2/releases/download/v$BWA_MEM2/Source_code_including_submodules.tar.gz" \
        "$BWA_MEM2_SHA" "bwa-mem2-$BWA_MEM2.tar.gz"
    unpack "bwa-mem2-$BWA_MEM2.tar.gz" "bwa-mem2-$BWA_MEM2"
    # Its kernels are x86 only. Annex K is turned off, so the SDK's memset_s
    # does not clash with the vendored safestringlib's, which also forgets a
    # couple of includes. Only safestringlib's archive is built: its bundled
    # unit tests do not compile.
    flags="-D__STDC_WANT_LIB_EXT1__=0 -include stdlib.h -include string.h"
    flags+=" -Wno-implicit-function-declaration -Wno-int-conversion"
    (cd "$WORK/bwa-mem2-$BWA_MEM2" \
        && quietly safestringlib make -C ext/safestringlib CC="clang -arch x86_64 $flags" \
            directories libsafestring.a \
        && quietly bwa-mem2 make -j"$JOBS" arch=sse42 CC="clang -arch x86_64 $flags" \
            CXX="clang++ -arch x86_64 $flags")
    cp "$WORK/bwa-mem2-$BWA_MEM2/bwa-mem2" "$PREFIX/bin/"
    built bwa-mem2 "$BWA_MEM2"
fi
