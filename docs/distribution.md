# Distributing REX

REX uses the GNU General Public License version 3. Its source repository is
[hartwigmedical/REX](https://github.com/hartwigmedical/REX). For an app
build, see `Contents/Resources/Licenses/Source.txt` for the revision.
A build marked dirty includes changes beyond that revision.

Packaging reads notices and BWA sources from the native dependency cache.
Keep its `.work` directory. If it is incomplete, set `REX_DEPS` to a fresh
absolute directory and rerun `./build.sh` to rebuild the pinned dependencies.
Set `REX_STAGE_DIR` to an empty directory to build a separate copy of REX.app.

## What the build includes

- The REX license, Swift package pins and notices for SwiftTerm, Perception,
  Issue Reporting and Sparkle, including Sparkle's third-party notices.
- Native library notices for HTSlib, HTSCodecs, libdeflate and liblzma.
  The build pins are in `tools/native_versions.sh`.
- The separate alignment programs BWA, BWA-MEM2 and minimap2, with notices
  for their supporting code. The BWA source archive, sse2neon header and
  build scripts are under `Licenses/BWA-source`. To rebuild BWA on Apple
  silicon, unpack the archive beside the header and run
  `CPATH="$PWD" make -C bwa-0.7.19 CC=clang` from that directory.
- Optional files depend on the build machine. If present, TARS comes from
  [hmftools](https://github.com/hartwigmedical/hmftools), with a SHA-256
  digest in `Source.txt`. Its JAR contains additional notices in `META-INF`.
  The digest identifies the binary only.

When included, the VDJ tables come from CIDER's conversion of data from
[IMGT®, the international ImMunoGeneTics information system®](https://www.imgt.org/),
copyright © 1995–2026 IMGT®, under
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
See [IMGT's terms](https://www.imgt.org/about/termsofuse.php). REX copies
these converted tables from hmftools and renames them by genome build.

## Before publishing a binary

1. Use a clean revision. Make the matching source, build scripts, package
   pins and any local changes available alongside the binary. Give recipients
   clear download instructions and equivalent access at no extra charge.
   See [GPLv3 section 6](https://www.gnu.org/licenses/gpl-3.0.html#section6).
2. Check the actual bundle against the notices. If TARS is present, supply
   the exact hmftools source and build inputs for that JAR and check its
   transitive licenses. An unrelated checkout or a link to the latest branch
   cannot establish which sources built the JAR.
3. Check attribution and redistribution terms for the exact data supplied,
   including the Ensembl cache, MANE, driver panel and chromosome bands.
   Omit resources whose terms cannot be established.
4. Keep the notices with redistributed copies. Review any new dependency's
   license, including its transitive dependencies, before linking or bundling it.
