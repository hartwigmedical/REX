#!/usr/bin/env bash
# Builds REX.app and the rex CLI.
#
# Prerequisites:
#   brew install htslib pkgconf
#   Xcode Command Line Tools (xcode-select --install)
#
# Homebrew's htslib is only for `swift test` and the rex CLI. The app is linked
# against, and bundles, htslib and the aligners as tools/build_deps.sh builds
# them, which the first build takes a few minutes over. SwiftPM supplies
# Swift Testing on Command Line Tools installations.
set -euo pipefail

cd "$(dirname "$0")"

CONFIG="${CONFIG:-release}"
# The commit a build came from, so any copy can be traced back to its source.
# A dirty tree is marked, because then the commit alone does not describe it.
COMMIT="$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
if [ -n "$(git status --porcelain 2>/dev/null)" ]; then COMMIT="$COMMIT-dirty"; fi
# Keeps test data out of commits: tools/git-hooks/pre-commit refuses alignments,
# their indexes and sample IDs. A checkout with hooks of its own is left alone.
if git rev-parse --git-dir >/dev/null 2>&1 && ! git config core.hooksPath >/dev/null; then
    git config core.hooksPath tools/git-hooks
fi

# VARIANT=prod builds a second, separately named copy with PROD on its icon,
# for working in while a development build is being quit and relaunched. Its
# own name and bundle identifier keep the two from being mistaken for each
# other by the Dock, by `open`, or by quitting "REX".
VARIANT="${VARIANT:-dev}"
# Both read BAMs with REX's own engine; REX Native, which tried it out
# beside them, is now just REX.
if [ "$VARIANT" = "prod" ]; then
    APP="REX PROD.app"
    NAME="REX PROD"
    BUNDLE_ID="nl.hartwigmedicalfoundation.REX.prod"
    BADGE="PROD"
elif [ "$VARIANT" = "native" ]; then
    echo "error: REX Native is REX now: run ./build.sh, or VARIANT=prod ./build.sh" >&2
    exit 1
else
    APP="REX.app"
    NAME="REX"
    BUNDLE_ID="nl.hartwigmedicalfoundation.REX"
    BADGE=""
fi

# The oldest macOS REX runs on. It is built with the newest SDK installed, for
# this one, and so is everything it bundles.
MIN_MACOS="13.0"
if ! grep -q "\.macOS(\.v${MIN_MACOS%%.*})" Package.swift; then
    echo "error: Package.swift's platforms do not say macOS ${MIN_MACOS%%.*}, as MIN_MACOS does" >&2
    exit 1
fi

# Built outside the checkout, so the PROD tree shares them.
# macOS 13 has no Observation: a view sees its models change only through
# Perception's WithPerceptionTracking, so every body goes through it. On 14
# and later it hands straight over to Apple's own.
untracked="$(grep -rlE '^[[:space:]]*var body: some View \{$' Sources/REXApp || true)"
if [ -n "$untracked" ]; then
    echo "error: a view's body is not wrapped in WithPerceptionTracking, which macOS 13 needs:" >&2
    echo "$untracked" >&2
    exit 1
fi

DEPS="${REX_DEPS:-$HOME/Library/Caches/REX/deps/macos-$MIN_MACOS}"
tools/build_deps.sh "$DEPS" "$MIN_MACOS"
export PKG_CONFIG_PATH="$DEPS/lib/pkgconfig"
if ! pkg-config --exists htslib; then
    echo "error: pkg-config cannot find htslib in $DEPS. Run: brew install pkgconf" >&2
    exit 1
fi

# A library the bundle has to carry: one of ours, or one from Homebrew.
is_vendored() {
    case "$1" in
        "$DEPS"/*|/opt/homebrew/*|/usr/local/*) return 0 ;;
        *) return 1 ;;
    esac
}

echo "==> swift build -c $CONFIG"
swift build -c "$CONFIG"

BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

# An isolated verification build must leave the developer's app in place.
if [ -n "${REX_STAGE_DIR:-}" ]; then
    APP="$REX_STAGE_DIR/$APP"
    if [ -e "$APP" ] || [ -L "$APP" ]; then
        echo "error: staging destination already exists: $APP" >&2
        exit 1
    fi
else
    rm -rf "$APP"
fi
echo "==> assembling $APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/REXApp" "$APP/Contents/MacOS/REX"

# App icon, regenerated from source so it tracks any change to the script.
if [ -f tools/make_icon.swift ]; then
    ICONSET="$(mktemp -d)/REX.iconset"
    if swift tools/make_icon.swift "$ICONSET" "$BADGE" >/dev/null 2>&1 \
        && iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/REX.icns" 2>/dev/null; then
        :
    elif [ -f Resources/REX.icns ]; then
        cp Resources/REX.icns "$APP/Contents/Resources/REX.icns"
    fi
    rm -rf "$(dirname "$ICONSET")"
elif [ -f Resources/REX.icns ]; then
    cp Resources/REX.icns "$APP/Contents/Resources/REX.icns"
fi

# The release a build is of: PROD_TAG, or the version tag on a clean
# checkout's commit, as a GitHub release's REX.app is built. Its version is the
# tag's number, v0.2.0 as 0.2.0, which tools/release_prod.sh raises at every
# release. A development build shows the latest release it descends from,
# with its commit for the bundle version, which never updates.
RELEASE="${PROD_TAG:-}"
if [ -z "$RELEASE" ] && [[ "$COMMIT" != *-dirty ]]; then
    RELEASE="$(git describe --tags --exact-match --match 'v[0-9]*' HEAD 2>/dev/null || true)"
fi
VERSION="dev"
BUNDLE_VERSION="$COMMIT"
if [ -n "$RELEASE" ]; then
    VERSION="${RELEASE#v}"
    BUNDLE_VERSION="$VERSION"
else
    BASE_RELEASE="$(git describe --tags --abbrev=0 --match 'v[0-9]*' HEAD 2>/dev/null || true)"
    if [ -n "$BASE_RELEASE" ]; then VERSION="${BASE_RELEASE#v}"; fi
fi
# The day it was built, so About says how old a copy is.
BUILT="$(date +%Y-%m-%d)"

# Where updates are published and the key they are signed with, set only for
# a build meant to update itself: REX_UPDATE_FEED and REX_UPDATE_KEY.
UPDATE_KEYS=""
if [ -n "${REX_UPDATE_FEED:-}" ] && [ -n "${REX_UPDATE_KEY:-}" ]; then
    UPDATE_KEYS="
    <key>SUFeedURL</key>                     <string>$REX_UPDATE_FEED</string>
    <key>SUPublicEDKey</key>                 <string>$REX_UPDATE_KEY</string>"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>                  <string>$NAME</string>
    <key>CFBundleDisplayName</key>           <string>$NAME</string>
    <key>CFBundleExecutable</key>            <string>REX</string>
    <key>CFBundleIdentifier</key>            <string>$BUNDLE_ID</string>
    <key>CFBundleVersion</key>               <string>$BUNDLE_VERSION</string>
    <key>CFBundleShortVersionString</key>    <string>$VERSION</string>
    <key>REXRelease</key>                    <string>$RELEASE</string>
    <key>REXCommit</key>                     <string>$COMMIT</string>
    <key>REXBuilt</key>                      <string>$BUILT</string>
    <key>CFBundlePackageType</key>           <string>APPL</string>
    <key>CFBundleIconFile</key>              <string>REX</string>
    <key>LSMinimumSystemVersion</key>        <string>$MIN_MACOS</string>
    <key>NSHighResolutionCapable</key>       <true/>
    <key>NSPrincipalClass</key>              <string>NSApplication</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>      <string>REX Session</string>
            <key>CFBundleTypeRole</key>      <string>Editor</string>
            <key>LSHandlerRank</key>         <string>Owner</string>
            <key>LSItemContentTypes</key>    <array><string>nl.hartwigmedicalfoundation.REX.session</string></array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key>      <string>REX or IGV Session</string>
            <key>CFBundleTypeRole</key>      <string>Editor</string>
            <key>LSHandlerRank</key>         <string>Alternate</string>
            <key>LSItemContentTypes</key>    <array><string>public.xml</string><string>public.json</string></array>
        </dict>
    </array>
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key>      <string>nl.hartwigmedicalfoundation.REX.session</string>
            <key>UTTypeDescription</key>     <string>REX Session</string>
            <key>UTTypeConformsTo</key>      <array><string>public.json</string></array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key> <array><string>rexsession</string></array>
            </dict>
        </dict>
    </array>${UPDATE_KEYS}
</dict>
</plist>
PLIST

# Bundle the aligners so realignment works without the user installing anything.
# All three link only system libraries, so they need no fixing up. bwa-mem2 is
# x86_64 and runs under Rosetta; bwa and minimap2 are native.
echo "==> bundling aligners"
HELPERS="$APP/Contents/Helpers"
mkdir -p "$HELPERS"
for tool in bwa-mem2 bwa minimap2; do
    cp -f "$DEPS/bin/$tool" "$HELPERS/$tool"
    echo "    $tool ($(file -b "$DEPS/bin/$tool" | cut -d, -f1))"
done

# Pack TARS, which lifts bwa-mem2's placements on transcripts back to the
# genome, from the newest jar built in hmftools, for the read pane's bwa + TARS.
HMFTOOLS="${HMFTOOLS:-$HOME/Documents/hartwig/hmftools}"
TARS_JAR="$(ls -t "$HMFTOOLS"/tars/target/*-jar-with-dependencies.jar 2>/dev/null | head -1 || true)"
if [ -n "$TARS_JAR" ]; then
    cp -f "$TARS_JAR" "$APP/Contents/Resources/tars.jar"
    echo "==> packed $(basename "$TARS_JAR" -jar-with-dependencies.jar)"
else
    echo "==> no TARS jar built in hmftools, so bwa + TARS is unavailable"
fi

COMMON_RESOURCES="${COMMON_RESOURCES:-$HOME/Documents/hartwig/common-resources-public}"
GENES="${REX_GENES:-$HOME/Library/Caches/REX/genes}"
for build in 37 38; do
    # The bands the chromosome bar draws, from hmftools' table, genes or not.
    cytobands="$HMFTOOLS/hmf-common/src/main/resources/refgenome/cytoBands.$build.tsv"
    if [ -f "$cytobands" ]; then
        mkdir -p "$APP/Contents/Resources/Genes/$build"
        cp -f "$cytobands" "$APP/Contents/Resources/Genes/$build/cytobands.tsv"
        echo "==> packed the $build chromosome bands from hmftools"
    else
        echo "==> no cytoBands.$build.tsv in hmftools, so the chromosome bar draws no bands"
    fi
    cache="$COMMON_RESOURCES/ensembl_data_cache/$build"
    panel="$COMMON_RESOURCES/gene_panel/$build/DriverGenePanel.$build.tsv"
    if [ ! -f "$cache/ensembl_gene_data.csv" ] || [ ! -f "$cache/ensembl_trans_exon_data.csv" ] || [ ! -f "$panel" ]; then
        echo "==> no $build genes in $COMMON_RESOURCES, so REX carries none"
        continue
    fi
    mane=$(ls Resources/MANE.GRCh$build.*.tsv 2>/dev/null | sort -V | tail -n 1 || true)
    canonical="$GENES/$build/ensembl_trans_exon_data.csv"
    if [ "$cache/ensembl_trans_exon_data.csv" -nt "$canonical" ] || { [ -n "$mane" ] && [ "$mane" -nt "$canonical" ]; }; then
        mkdir -p "$GENES/$build"
        awk -F, -v mane="$mane" '
            BEGIN { if (mane != "") while ((getline line < mane) > 0) { split(line, f, "\t"); listed[f[1]] = 1 } }
            function flush(  i) {
                for (i = 1; i <= n; i++) if (!any || canonical[i] || (name[i] in listed)) print rows[i]
                n = 0; any = 0
            }
            NR == 1 { print; next }
            $1 != gene { flush(); gene = $1 }
            { rows[++n] = $0; name[n] = $5; canonical[n] = ($2 == $4); if ($2 == $4) any = 1 }
            END { flush() }' "$cache/ensembl_trans_exon_data.csv" > "$canonical.part"
        mv "$canonical.part" "$canonical"
    fi
    mkdir -p "$APP/Contents/Resources/Genes/$build"
    cp -f "$cache/ensembl_gene_data.csv" "$panel" "$canonical" "$APP/Contents/Resources/Genes/$build/"
    if [ -n "$mane" ]; then
        cp -f "$mane" "$APP/Contents/Resources/Genes/$build/mane.tsv"
        echo "==> packed the $build genes, each with its canonical and MANE transcripts, and the driver panel"
    else
        echo "==> packed the $build genes, each with its canonical transcript, and the driver panel"
    fi
    # IMGT's IG and TR genes, as CIDER reads them, for the gene track's Expand VDJ Genes.
    igtcr="$HMFTOOLS/hmf-common/src/main/resources/refgenome/igtcr_gene.$build.tsv"
    if [ -f "$igtcr" ]; then
        cp -f "$igtcr" "$APP/Contents/Resources/Genes/$build/igtcr_gene.tsv"
        echo "==> packed the $build VDJ genes from CIDER's IMGT table"
    else
        echo "==> no igtcr_gene.$build.tsv in hmftools, so the gene track has no VDJ genes to expand"
    fi
done

# Sparkle, which REX updates itself through, inside the bundle beside the
# libraries. It only checks when the build names its feed and key above.
if [ -d "$BIN_DIR/Sparkle.framework" ]; then
    mkdir -p "$APP/Contents/Frameworks"
    rm -rf "$APP/Contents/Frameworks/Sparkle.framework"
    cp -R "$BIN_DIR/Sparkle.framework" "$APP/Contents/Frameworks/"
fi

# SwiftTerm looks for its Metal shaders in the app's Resources directory.
cp -R "$BIN_DIR/SwiftTerm_SwiftTerm.bundle" "$APP/Contents/Resources/"

bash tools/bundle_notices.sh "$DEPS" "$APP/Contents/Resources" "$HMFTOOLS" "$COMMIT"

# Bundle the non system libraries so the app runs on a Mac without Homebrew.
# Everything else htslib needs (libz, libbz2, libcurl) ships with macOS.
echo "==> bundling libraries"
FRAMEWORKS="$APP/Contents/Frameworks"
mkdir -p "$FRAMEWORKS"

HTS_LIB="$(pkg-config --variable=libdir htslib)/libhts.3.dylib"
VENDORED=("$HTS_LIB")
while read -r dep; do
    if is_vendored "$dep"; then VENDORED+=("$dep"); fi
done < <(otool -L "$HTS_LIB" | tail -n +2 | awk '{print $1}' | grep -v 'libhts')

while read -r dep; do
    if is_vendored "$dep"; then VENDORED+=("$dep"); fi
done < <(otool -L "$BIN_DIR/REXApp" | tail -n +2 | awk '{print $1}')

for lib in "${VENDORED[@]}"; do
    # Follow the symlink so the real file lands in the bundle.
    real="$(readlink -f "$lib" 2>/dev/null || python3 -c "import os,sys;print(os.path.realpath(sys.argv[1]))" "$lib")"
    destination="$FRAMEWORKS/$(basename "$lib")"
    # REX and htslib both link libdeflate. A second copy with the same
    # install name is safe to skip only if its contents agree.
    if [ -f "$destination" ]; then
        cmp -s "$real" "$destination" || { echo "error: conflicting libraries for $destination" >&2; exit 1; }
        continue
    fi
    cp "$real" "$destination"
    chmod u+w "$destination"
done

# Rewrite every reference to point inside the bundle.
for lib in "$FRAMEWORKS"/*.dylib; do
    install_name_tool -id "@rpath/$(basename "$lib")" "$lib" 2>/dev/null
    while read -r dep; do
        if is_vendored "$dep"; then
            install_name_tool -change "$dep" "@rpath/$(basename "$dep")" "$lib" 2>/dev/null
        fi
    done < <(otool -L "$lib" | tail -n +2 | awk '{print $1}')
done

BINARY="$APP/Contents/MacOS/REX"
while read -r dep; do
    if is_vendored "$dep"; then
        install_name_tool -change "$dep" "@rpath/$(basename "$dep")" "$BINARY" 2>/dev/null
    fi
done < <(otool -L "$BINARY" | tail -n +2 | awk '{print $1}')
install_name_tool -add_rpath "@executable_path/../Frameworks" "$BINARY" 2>/dev/null || true

# Ad-hoc signature. Internal tool with no Developer ID, so no notarisation.
# Signing comes last because install_name_tool invalidates any earlier signature.
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || \
    echo "warning: ad-hoc codesign failed; the app will still run locally"

# Nothing in the bundle may reach outside it, or need a newer macOS than the
# one the bundle says it runs on.
for file in "$BINARY" "$FRAMEWORKS"/*.dylib "$HELPERS"/*; do
    while read -r dep; do
        if is_vendored "$dep"; then
            echo "error: ${file#"$APP"/} still loads $dep" >&2
            exit 1
        fi
    done < <(otool -L "$file" | tail -n +2 | awk '{print $1}')
    minos="$(otool -l "$file" | awk '/LC_BUILD_VERSION/ { found = 1 } found && /minos/ { print $2; exit }')"
    if [ "$(printf '%s\n%s\n' "$minos" "$MIN_MACOS" | sort -V | tail -1)" != "$MIN_MACOS" ]; then
        echo "error: ${file#"$APP"/} needs macOS $minos, newer than $MIN_MACOS" >&2
        exit 1
    fi
done
echo "==> self contained, and runs on macOS $MIN_MACOS and later"

echo "==> built $APP and $BIN_DIR/rex"
