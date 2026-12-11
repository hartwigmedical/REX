<div align="center">
  <img src="docs/images/rex-icon.png" width="128" alt="REX">
  <h1>REX</h1>
  <p><b>R</b>ead <b>EX</b>aminer<br>A viewer that follows the read</p>
  <a href="https://github.com/hartwigmedical/REX/releases/latest/download/REX.zip"><img src="https://img.shields.io/badge/Download_for_macOS-2ea44f?style=for-the-badge&logo=apple&logoColor=white" alt="Download for macOS"></a>
  <p><sub>macOS 13 or later · Apple silicon</sub></p>
</div>

<p align="center">
  <img src="docs/how-it-works/05-find-a-read.gif" width="860" alt="Finding a read and following it">
</p>

## Features

- **Follow the read.** Find it by name, then jump to its mate and everywhere else it landed.
- **Fast.** Local views in tens of milliseconds, even 150 kb wide.
- **Compare BAMs.** Stack several on one locus, local, `gs://` or https.
- **Both ends at once.** Fusions and SVs open across a split view.
- **Realign on the spot.** Ask where a read really belongs.
- **Colour by anything.** Any tag, any value, any rule.
- **Your own tracks.** VCF, BED, TSV or CSV.
- **Independent tracks.** Open a reference FASTA, variants, tables or fusions without a BAM, and save or split the view.
- **Export.** Reads as BAM or TSV, or a slice of a remote BAM.
- **One-click screenshots.** Names and paths blacked out. Check before sharing.
- **Read only.** Never changes your files. No tracking.

## Install

**Download:** grab [REX.zip](https://github.com/hartwigmedical/REX/releases/latest/download/REX.zip), unzip it, drag `REX.app` into Applications.

**Or in Terminal**, which skips the macOS prompt:

```bash
gh release download --repo hartwigmedical/REX --pattern REX.zip && unzip -oq REX.zip -d /Applications && rm REX.zip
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
