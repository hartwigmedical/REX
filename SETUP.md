# Setting up REX

For a Mac with nothing on it. REX runs on macOS 13 or later.

## 1. Get REX

The repository is private, so ask for access to `hartwigmedical/REX` first.

**The app:** download `REX.zip` from the
[latest release](https://github.com/hartwigmedical/REX/releases/latest), unzip
it and move `REX.app` to Applications. Open it; macOS stops it once, since it
is not notarised, so go to **System Settings → Privacy & Security** and click
**Open Anyway**. Then skip to 2.

**Or build it**, after the [Command Line Tools and Homebrew](#command-line-tools-and-homebrew):

```bash
brew install htslib pkgconf
git clone https://github.com/hartwigmedical/REX.git
cd REX
./build.sh        # the first build takes a few minutes
open REX.app
```

## 2. Open a BAM

Drag a BAM onto the window, or press ⌘O. Its `.bai` has to sit beside it. For
a `gs://` path or a signed `https://` URL, press ⌘⇧O.

That is all REX needs. The rest is optional. REX searches for references only
in configured locations or folders you choose; it does not search Documents
at startup. Opening a file or choosing a folder there may require permission.

## Optional: Google Cloud

For `gs://` BAMs, after the [Command Line Tools and Homebrew](#command-line-tools-and-homebrew).

```bash
brew install gcloud-cli
gcloud auth login
```

An existing Google Cloud SDK installation also works. REX checks PATH,
`~/google-cloud-sdk`, `~/Programs/google-cloud-sdk`,
`~/Applications/google-cloud-sdk`, user bin folders and Homebrew locations.
For another location, choose `gcloud` in Settings → Google Cloud.

## Optional: reference genome

REX carries its own genes and driver panel. The reference genome shows read
bases and mismatches, and REX's empty window says whether it has one: Choose
Folder there finds it in the folder picked, or in any folder below, and lists
the genomes there when it finds several. REX keeps one for each build, GRCh37
and GRCh38, and gives a BAM the one whose chromosomes match its own by length,
named chr1 or 1. Its Copy Commands copies these, which download GRCh38:

```bash
mkdir -p ~/hmf-resources/ref_genome/38 && cd ~/hmf-resources/ref_genome/38
curl -O https://data.oncoanalyser.com/r2/reference/dist/v1/genomes/GRCh38_hmf/26.1/GRCh38_masked_exclusions_alts_hlas.fasta
curl -O https://data.oncoanalyser.com/r2/reference/dist/v1/genomes/GRCh38_hmf/26.1/samtools_index-1.16/GRCh38_masked_exclusions_alts_hlas.fasta.fai
```

The FASTA is 3.2 GB. Once both files are there, use Choose Folder to select
`~/hmf-resources`. REX remembers the reference for later launches.

## Command Line Tools and Homebrew

Building REX and installing gcloud need both. Apple's Command Line Tools are
not Xcode: they give git, and Homebrew needs them. Without them, Terminal says
"xcode-select: note: No developer tools were found".

```bash
xcode-select --install
```

Click Install, and wait until it says the software was installed: the steps
after it fail until then. `xcode-select -p` then prints
`/Library/Developer/CommandLineTools`.

If the dialog fails, or `xcode-select -p` says "Unable to get active developer
directory", install them through Software Update instead:

```bash
touch /tmp/.com.apple.dt.CommandLineTools.installondemand.in-progress
softwareupdate --list | grep -i "command line"
sudo softwareupdate --install "Command Line Tools for Xcode-<version>"
rm /tmp/.com.apple.dt.CommandLineTools.installondemand.in-progress
```

`<version>` is the one on the `Label:` line the second command prints. Both
ways need an admin account; on a managed Mac without one, IT installs them.

Then Homebrew, and Homebrew on the PATH, which its installer does not do:

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
echo 'eval "$(/opt/homebrew/bin/brew shellenv)"' >> ~/.zprofile
eval "$(/opt/homebrew/bin/brew shellenv)"
```
