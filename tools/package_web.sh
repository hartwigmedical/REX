#!/usr/bin/env bash
# Packs REX Web for a Mac that has Node and nothing else: the engine built
# here, the libraries and aligners it uses beside it, the page and its server,
# and start.sh, zipped as REX-Web.zip in <output folder>.
#
#   tools/package_web.sh <version> <output folder>
#
# The person who gets it needs Node 22 or later, and no Swift, htslib or
# Homebrew: it runs on Apple silicon with macOS 13 or later, as desktop REX
# does. It is built from a commit alone, so a tree with changes is refused.
set -euo pipefail

(( $# == 2 )) || { echo "usage: tools/package_web.sh <version> <output folder>" >&2; exit 2; }
VERSION=$1
OUT=$2

cd "$(dirname "$0")/.."
MIN_MACOS="13.0"
if [ -n "$(git status --porcelain)" ]; then
    echo "error: the tree has changes not committed; a package is built from a commit alone" >&2
    exit 1
fi
COMMIT="$(git rev-parse --short HEAD)"

mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
STAGE="$OUT/REX-Web"
ZIP="$OUT/REX-Web.zip"
for path in "$STAGE" "$ZIP"; do
    [ ! -e "$path" ] || { echo "error: $path exists; give a fresh output folder" >&2; exit 1; }
done

# The engine is linked against htslib built for macOS 13, as REX.app is:
# Homebrew's targets the macOS it was built on.
DEPS="${REX_DEPS:-$HOME/Library/Caches/REX/deps/macos-$MIN_MACOS}"
tools/build_deps.sh "$DEPS" "$MIN_MACOS"
export PKG_CONFIG_PATH="$DEPS/lib/pkgconfig"

# A library or tool the package has to carry: one of ours, or one from Homebrew.
is_vendored() {
    case "$1" in
        "$DEPS"/*|/opt/homebrew/*|/usr/local/*) return 0 ;;
        *) return 1 ;;
    esac
}

echo "==> swift build -c release --product rex"
swift build -c release --product rex
BIN_DIR="$(swift build -c release --show-bin-path)"

echo "==> the page"
(cd WebUI && npm ci --no-audit --no-fund && npm run build)

echo "==> assembling $STAGE"
ENGINE="$STAGE/engine"
mkdir -p "$ENGINE/lib" "$ENGINE/bin" "$STAGE/WebUI"
cp WebUI/server.mjs "$STAGE/WebUI/"
cp -R WebUI/public WebUI/build "$STAGE/WebUI/"
cp "$BIN_DIR/rex" "$ENGINE/rex"
# The aligners Realign and Align Sequence run, which start.sh puts on PATH.
for tool in bwa-mem2 bwa minimap2; do
    cp "$DEPS/bin/$tool" "$ENGINE/bin/$tool"
done

# The engine's libraries beside it, each reference rewritten to point there.
while read -r dep; do
    if is_vendored "$dep"; then
        real="$(readlink -f "$dep" 2>/dev/null || python3 -c "import os,sys;print(os.path.realpath(sys.argv[1]))" "$dep")"
        cp -f "$real" "$ENGINE/lib/$(basename "$dep")"
        chmod u+w "$ENGINE/lib/$(basename "$dep")"
    fi
done < <({ otool -L "$ENGINE/rex"; otool -L "$(pkg-config --variable=libdir htslib)/libhts.3.dylib"; } | grep -v ':$' | awk '{print $1}' | sort -u)
for lib in "$ENGINE"/lib/*.dylib; do
    install_name_tool -id "@rpath/$(basename "$lib")" "$lib" 2>/dev/null
    while read -r dep; do
        if is_vendored "$dep"; then install_name_tool -change "$dep" "@rpath/$(basename "$dep")" "$lib" 2>/dev/null; fi
    done < <(otool -L "$lib" | tail -n +2 | awk '{print $1}')
done
while read -r dep; do
    if is_vendored "$dep"; then install_name_tool -change "$dep" "@rpath/$(basename "$dep")" "$ENGINE/rex" 2>/dev/null; fi
done < <(otool -L "$ENGINE/rex" | tail -n +2 | awk '{print $1}')
install_name_tool -add_rpath "@executable_path/lib" "$ENGINE/rex"

# Ad-hoc signatures, as REX.app's: last, because install_name_tool undoes them.
for file in "$ENGINE/rex" "$ENGINE"/lib/*.dylib "$ENGINE"/bin/*; do
    codesign --force --sign - "$file" >/dev/null
done

# Nothing in the package may reach outside it, or need a newer macOS than 13.
for file in "$ENGINE/rex" "$ENGINE"/lib/*.dylib "$ENGINE"/bin/*; do
    while read -r dep; do
        if is_vendored "$dep"; then
            echo "error: ${file#"$STAGE"/} still loads $dep" >&2
            exit 1
        fi
    done < <(otool -L "$file" | tail -n +2 | awk '{print $1}')
    minos="$(otool -l "$file" | awk '/LC_BUILD_VERSION/ { found = 1 } found && /minos/ { print $2; exit }')"
    if [ "$(printf '%s\n%s\n' "$minos" "$MIN_MACOS" | sort -V | tail -1)" != "$MIN_MACOS" ]; then
        echo "error: ${file#"$STAGE"/} needs macOS $minos, newer than $MIN_MACOS" >&2
        exit 1
    fi
done
# With no arguments it says what it does, and exits 1: it says so only once every library it needs has loaded.
banner="$("$ENGINE/rex" 2>&1 || true)"
[[ $banner == *"Read EXaminer"* ]] || { echo "error: the packed engine does not start: ${banner%%$'\n'*}" >&2; exit 1; }
echo "==> self contained, and runs on macOS $MIN_MACOS and later"

cat > "$STAGE/start.sh" <<EOF
#!/usr/bin/env bash
# Starts REX Web $VERSION on this Mac. Open the address it prints; Control-C stops it.
# Arguments go to the server, as --port 5180.
set -euo pipefail
here="\$(cd "\$(dirname "\$0")" && pwd)"
node="\$(command -v node || true)"
for candidate in /opt/homebrew/bin/node /usr/local/bin/node; do
    if [ -z "\$node" ] && [ -x "\$candidate" ]; then node="\$candidate"; fi
done
if [ -z "\$node" ]; then
    echo "REX Web needs Node 22 or later: brew install node" >&2
    exit 1
fi
if [ "\$("\$node" -p 'process.versions.node.split(".")[0]')" -lt 22 ]; then
    echo "REX Web needs Node 22 or later, and this is \$("\$node" --version): brew upgrade node" >&2
    exit 1
fi
export REX_VERSION="$VERSION" PATH="\$here/engine/bin:\$PATH"
# Another port where 5173 is taken, as the wrapper does; the address printed says which.
exec "\$node" "\$here/WebUI/server.mjs" --engine "\$here/engine/rex" --any-port-if-busy "\$@"
EOF
chmod +x "$STAGE/start.sh"

cat > "$STAGE/README.txt" <<EOF
REX Web $VERSION, from $COMMIT. Apple silicon, macOS 13 or later.

REX in a browser, on this Mac: the page draws what REX's own engine reads,
as desktop REX does. BAMs are read here and never leave the Mac.

Needs Node 22 or later (brew install node), and for gs:// BAMs, gcloud
signed in as you (gcloud auth login).

Start it:

    ./start.sh

and open the address it prints, as http://127.0.0.1:5173/?token=..., in
Safari or Chrome. Control-C in that Terminal stops it.

The GRCh38 reference is read from data.oncoanalyser.com as the view needs
it. For a copy on this Mac, start it as
REX_WEB_REFERENCE=/path/to/GRCh38.fasta ./start.sh, its .fai beside it.
EOF

echo "==> zipping"
# Without extended attributes, which the files need none of: kept, they came out of
# unzip as a __MACOSX folder beside REX-Web. Permissions, start.sh's x among them, stay.
ditto -c -k --norsrc --noextattr --keepParent "$STAGE" "$ZIP"
echo "==> $ZIP, $(stat -f %z "$ZIP") bytes, REX Web $VERSION from $COMMIT"
