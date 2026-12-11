# Examples

Synthetic tables to try REX's Tracks panel with. Nothing in them comes from a
sample: every count and read name is made up.

- `synthetic.esvee.prep.junction.tsv`: junctions in Esvee's prep format, at
  the ends of a few structural variants the public GIAB HG002 sample carries,
  with weaker ones near them. Open it beside an HG002 BAM; its guessed layout
  is Chromosome and Position, labelled by Orientation.
- `synthetic.fusions.tsv`: well-known fusions as ranges, one row for each
  partner, on GRCh38 and approximate. Its guessed layout is Chromosome, Start
  and End, labelled by Gene; pick FusionName to label by the fusion instead.
