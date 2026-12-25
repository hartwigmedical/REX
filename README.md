<div align="center">
  <img src="docs/images/rex-icon.png" width="128" alt="REX">
  <h1>REX</h1>
  <p><b>R</b>ead <b>EX</b>aminer<br>A viewer that follows the read</p>
  <a href="https://github.com/hartwigmedical/REX/releases/latest/download/REX.zip"><img src="https://img.shields.io/badge/Download_for_macOS-2ea44f?style=for-the-badge&logo=apple&logoColor=white" alt="Download for macOS"></a>
  <p><sub>macOS 13 or later · Apple silicon</sub></p>
</div>

<p align="center">
  <img src="docs/images/follow-a-read.webp" width="860" alt="Finding a read by its name, opening its record, then its mate on another chromosome beside it">
</p>

## Features

- Loads local or remote BAMs & CRAMs (Google Cloud and Amazon S3 buckets integrated, requester-pays included)
- Opens BAMs in tabs, each with its own locus, reference and genes, so GRCh37 and GRCh38 BAMs can be open at once; a session saves every tab
- Runs from the [command line](DETAILS.md#command-line): `REX view <bam> [locus]` opens BAMs at a region, position or gene, and igv.sh's arguments (`-l`, `-i`, `-g`) work as they are
- Shows the base, base quality, inserted bases' qualities and insert size in a card at the pointer
- Supports data from different sequencing technologies, including per-base platform tags (such as tp and t0) and indel qualities
- Shows where a read aligned in each other open BAM (whole file when local, the view when remote)
- Realigns reads locally on your Mac (bwa-mem2, bwa or minimap2), against the genome or references you add
- Filters and colours reads with `samtools view -e` expressions
- Cuts a region into a new BAM, with every read's mates and supplementary alignments (local or remote)
- Opens SV breakends from a VCF and Isofox fusions with both sides next to each other
- Opens and saves IGV sessions (IGV 2.16 included)
- Never writes to a BAM and sends no telemetry

## Compared with IGV

- 21× faster over 196 views of a public GIAB HG002 BAM: 7.8 s against 161.8 s in IGV 2.19.7, and 14× faster than IGV's 110.2 s with its drawing time left out
- Views up to 150 kb wide in under 90 ms, where IGV 2.19.7 takes up to 3 s
- Tabs, each with its own genome; IGV 2.19.9 and 3.0 Beta 9 hold one genome at a time, and switching clears every track
- Realigns with bwa-mem2, bwa or minimap2, with your own settings and references; IGV 2.19.9 and 3.0 Beta 9 use BLAT, sending the read to UCSC's server by default
- Filters with `samtools view -e` expressions; IGV 2.19.9 and 3.0 Beta 9 have fixed filters by flag, MAPQ, AS and read group
- Native macOS app; IGV 2.19.9 and 3.0 Beta 9 run on Java

<sub>Speed: the same session replayed in REX and IGV 2.19.7 on one Mac on 2026-10-02, medians by view width ([method and figures](docs/native-engine.md#against-igv)); IGV's notes for 2.19.8 and 2.19.9 list no speed changes. The rest was checked in December 2026 against IGV's [2.19](https://igv.org/doc/desktop/ReleaseNotes/2.19.x/) and [3.0 Beta](https://igv.org/doc/desktop/ReleaseNotes/3.0.x/) release notes, [Quick Start](https://igv.org/doc/desktop/QuickStart/), [BLAT guide](https://igv.org/doc/desktop/UserGuide/tools/blat/), [download page](https://igv.org/doc/desktop/DownloadPage/) and [preferences](https://github.com/igvteam/igv/blob/v2.19.9/src/main/resources/org/broad/igv/prefs/preferences.tab).</sub>

## Install

**Download:** grab [REX.zip](https://github.com/hartwigmedical/REX/releases/latest/download/REX.zip), unzip it, drag `REX.app` into Applications.

**Or in Terminal**, which skips the macOS prompt:

```bash
gh release download --repo hartwigmedical/REX --pattern REX.zip && unzip -oq REX.zip 'REX.app/*' -d /Applications && rm REX.zip
```

**Or build it:**

```bash
brew install htslib pkgconf
git clone https://github.com/hartwigmedical/REX.git && cd REX
./build.sh && open REX.app        # the first build takes a few minutes
```

Fresh Mac? [SETUP.md](SETUP.md) covers the rest, and the [Command Line Tools and Homebrew](SETUP.md#command-line-tools-and-homebrew) a build needs.

## Quick start

1. Drop a BAM on the window, or press <kbd>⌘</kbd><kbd>O</kbd>.
2. Type a gene or a region: `TP53`, `chr17:7,668,000-7,688,000`.
3. Click a read. <kbd>⌘</kbd>-click to pick several.

## Good to know

- **macOS won't open it?** System Settings → Privacy & Security → **Open Anyway**, then **Open** when it asks again. Just once.
- **No bases?** Add the reference genome: [SETUP.md](SETUP.md#optional-reference-genome). The genes come with REX.
- **BAM in a bucket?** <kbd>⌘</kbd><kbd>⇧</kbd><kbd>O</kbd> and paste its `gs://` path. Needs [gcloud](SETUP.md#optional-google-cloud).

## More

- [How it works](HOW_IT_WORKS.md): every feature in a short GIF
- [Setup](SETUP.md): from a bare Mac to a BAM on screen
- [In detail](DETAILS.md): limits, command line, settings, privacy, building

## License

REX is free software under the [GNU General Public License v3.0](LICENSE).

See [distribution and third-party notices](docs/distribution.md) for bundled
libraries, alignment tools, optional data and source downloads.
