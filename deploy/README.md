# REX Web beside another app on its VM

REX Web can share a VM with another app that people reach through an IAP tunnel, bound to 127.0.0.1 as that app is. The
tunnel that opens one can then carry both, and the other app's links (Links, in `WebUI/README.md`) open REX Web in the
same browser, reading the BAMs from the same region. These commands are run by you; nothing in REX creates or changes a
VM.

## Sites

Each VM is a site, and its names and IDs are in a site file this repository never holds. The site files are kept in a
private Cloud Storage folder whose address the team keeps; `deploy/site.sh` fetches the one asked for into
`deploy/sites/<site>.env`, which git ignores, the first time a script needs it:

```bash
export REX_WEB_SITE=gs://<private folder>/      # from the team's notes
```

A site file sets the VM's Google Cloud `PROJECT`, `ZONE` and `VM` name; `HOST`, the name browsers reach REX Web by
through the tunnel, a `*.localhost` one; and `LOCAL_PORT`, the port the tunnel gives REX Web on a person's computer, one
of its own for each site so that two can be open at once:

```bash
PROJECT=<project>
ZONE=<zone>
VM=<vm>
HOST=<name>.localhost
LOCAL_PORT=5173
```

REX Web answers on 5173 on every VM. It runs as a shared server (`--hosted`): each browser tab is a session of its own,
and gs:// files are read only with the Google token each person gives, in Settings, Google Cloud, or in the box the
first link shows. The VM's own service account, which the other app may read with, is kept from REX's engines. The
tunnel carries the tokens, so no https front is needed. `build-image.sh` and `create-vm.sh`, here too, put REX Web on a
VM of its own behind https.

## Package and copy

From this repo on your Mac, with no merge half done:

```bash
./deploy/ship.sh <site>
```

It packs the engine's sources, the page, the server and `deploy/`, its site files left out, copies the package to the
site's VM through the tunnel and prints the commands to run there.

## Install on the VM

Docker once, and the genes desktop REX carries, the folders `37` and `38` of REX.app's `Contents/Resources/Genes` (66 MB:
genes, canonical transcripts, MANE and the driver panels), in `/opt/rex-resources/genes`. `REX_ENSEMBL_DIR` names one of
the two, and a BAM of the other build gets its genes from the one beside it. The GRCh38 reference needs no copy: REX Web
streams HMF's from oncoanalyser's public address, in blocks it keeps, as it does anywhere `REX_WEB_REFERENCE` is unset.

```bash
# On your Mac, with the site's values from its site file
set -a; . deploy/sites/<site>.env; set +a
COPYFILE_DISABLE=1 tar -czf /tmp/rex-genes.tar.gz -C "/Applications/REX.app/Contents/Resources/Genes" 37 38
gcloud compute scp /tmp/rex-genes.tar.gz "$VM:/tmp/" --project "$PROJECT" --zone "$ZONE" --tunnel-through-iap

# On the VM
sudo apt-get update
sudo apt-get install -y docker.io
sudo install -d /opt/rex-resources/genes
sudo tar -xzf /tmp/rex-genes.tar.gz -C /opt/rex-resources/genes

mkdir -p /tmp/rex-web-package
tar -xzf /tmp/rex-web.tar.gz -C /tmp/rex-web-package
cd /tmp/rex-web-package
sudo ./deploy/install.sh <the site's HOST>
```

The installer builds the image on the VM, its first build taking several minutes, writes the settings to
`/etc/rex-web/rex-web.env` once, its name with them, and runs `rex-web.service`, which publishes the container on
127.0.0.1:5173 alone. The server answers that name only.

```bash
sudo systemctl status rex-web
sudo journalctl -u rex-web -n 50 --no-pager
```

REX Web gives a BAM its locked reference, `REX_WEB_REFERENCE` (HMF's GRCh38 unless told otherwise), when the BAM's
contigs are that one's, and otherwise HMF's reference of the BAM's own build, GRCh37 or GRCh38, streamed from the same
public host, as desktop REX keeps one for each build. So one server opens GRCh37 and GRCh38 BAMs alike. A server whose
BAMs are mostly GRCh37 can still lock GRCh37 in `/etc/rex-web/rex-web.env`; then `sudo systemctl restart rex-web`:

```bash
REX_WEB_REFERENCE=https://data.oncoanalyser.com/r2/reference/dist/v1/genomes/GRCh37_hmf/26.1/Homo_sapiens.GRCh37.GATK.illumina.fasta
REX_WEB_REFERENCE_INDEX=https://data.oncoanalyser.com/r2/reference/dist/v1/genomes/GRCh37_hmf/26.1/samtools_index-1.16/Homo_sapiens.GRCh37.GATK.illumina.fasta.fai
REX_ENSEMBL_DIR=/data/resources/genes/37
REX_DRIVER_PANEL=/data/resources/genes/37/DriverGenePanel.37.tsv
```

## Access

A script that opens the other app's tunnel carries REX Web with one more forward, from each site's `LOCAL_PORT`:

```bash
-L 127.0.0.1:<LOCAL_PORT>:127.0.0.1:5173
```

Without one, `./deploy/connect.sh <site>` opens a tunnel to REX Web alone. Everyone needs a tunnel of their own and
access to the VM.

## The other app's links

The other app writes its links to `http://<HOST>:<LOCAL_PORT>/`, by the site's `HOST` and `LOCAL_PORT`. The first link in
a REX tab lists the BAMs and asks for the person's Google token; later ones open at once, and move the view without
reopening when the BAMs are the same.

A tunnel script's Share step gives REX Web the token instead: it posts what `gcloud auth print-access-token` prints to
`/api/token-claim`, which keeps it under a one-time code for two minutes, and opens REX at `#claim=` with that code.
The page trades the code, and the server holds the token for that browser for 55 minutes, by an HttpOnly cookie that
carries a random id alone, so every REX tab the browser opens, links' included, reads with it without a paste. Forget,
in Settings, Google Cloud, lets it go. It is kept in memory alone, and never logged.

A Google token lasts an hour, so a script that posts `"renews": true` with it gets a secret back as well, and while its
window is open it posts a fresh token with that secret to `/api/token-renew` every 45 minutes. The server swaps it in
for the browser and the REX tabs it has open, for as long as the renewals come, and lets the token go a day after the
last one. After that, after Forget or after a restart, it answers 410 and the script stops. The secret stays in the
script's memory, out of every command line, file and URL.

## Update

`./deploy/ship.sh <site>` again, then on the VM extract the new package into a new directory and run
`sudo ./deploy/install.sh` there. It rebuilds the image and restarts REX Web, keeping its settings. Sessions open at
the time end.
