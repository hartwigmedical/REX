import type { GenesInView, GeneHit, GeneLine } from './genes.js';
import type { DrawnVariant, TableFeature, VariantFile, StructuralVariant, VariantHit, FeatureHit } from './variants.js';
import type { Fusion } from './fusions.js';
import type { TableState } from './tables.js';
import type { ChromosomeBar } from './coverage.js';
import type { Ghost, TraceSource, MultimapRow, HomologyResult, Aggregate } from './analysis.js';
/** Engine coordinates are zero-based and half-open; display labels use 1-based coordinates. */
export interface Locus { contig: string; start: number; end: number }
export interface Contig { name: string; length: number }
export type EngineMethod = 'capabilities' | 'open' | 'close' | 'window' | 'read' | 'mate' | 'trace' | 'nameindex' | 'coverage' | 'reference' | 'track' | 'genes' | 'align' | 'build-index' | 'tars' | 'slice' | 'export' | 'locus' | 'unmapped-mates' | 'coverage-view' | 'structural-variants' | 'fusions' | 'counts' | 'read-names' | 'gene' | 'gene-suggestions' | 'gene-card'
  | 'fusion-support' | 'close-track' | 'table' | 'feature-row' | 'export-preview' | 'export-tags' | 'realign' | 'realign-references' | 'exon-depths' | 'name-indexes'
  | 'delete-name-indexes' | 'configure' | 'reveal' | 'names' | 'realign-read' | 'tag-rules' | 'load-genome' | 'multimap' | 'homology' | 'aggregate' | 'credentials' | 'in-view' | 'pick-index' | 'aligner-indexes' | 'delete-aligner-index' | 'view-picks' | 'unaligned' | 'cover';
/** A BAM to open; `label` names its track in place of the file name, as a link's OLD and NEW do. */
export interface SourceSpec { path: string; index?: string; label?: string }
/** What the server says of itself: its release, and whether it checks for updates and lets Load Genome choose a FASTA. */
export interface ServerInfo { version: string | null; updates: boolean; customGenomes: boolean; hosted?: boolean }
export interface OpenResult { contigs: Contig[]; first?: Locus | null; header?: string; reference?: string | null; referenceIndex?: string | null; referenceProblem?: string | null; referenceMismatch?: string | null; build?: number | null; isCram?: boolean;
  /** Whether a read can be found anywhere in the BAM by name: its index is built, not yet, or the BAM is remote. */
  nameIndex?: 'ready' | 'none' | 'remote'; bytes?: number | null }
export interface Source extends Partial<SourceSpec> { id: string; kind: 'bam' | 'track'; label: string; demo?: boolean; meta: OpenResult }
/** UInt64 name hashes are 16 hexadecimal digits in JavaScript; a Number would lose bits. `cigarHash` as data.ts's RecordName has it. */
export interface ReadDescriptor { contig: string; position: number; end: number; flag: number; hash: string; cigarHash?: number }
export interface Placement { contig: string; position: number; strand: string; cigar: string; mapq?: number; nm?: number }
export interface ReadDetail extends ReadDescriptor {
  name: string; mapq: number; cigar: string; sequence: string; qualities?: number[]; fasta: string; fastq?: string | null; sam: string; tags: Record<string, string>; flags: string[];
  mateContig?: string | null; matePosition?: number; pairEnd?: string; insertSize?: number; leadingSoftClip?: number; trailingSoftClip?: number; words?: string[];
  sequenced?: string; reverse?: boolean; supplementary?: Placement[]; alternatives?: Placement[]; kinds?: string;
}
/** What a click on a read landed on. Positions 0-based; an insertion is after `position - 1`. */
export interface ReadPoint { kind: 'base' | 'clipped' | 'insertion' | 'deletion' | 'skip'; position: number; queryOffset?: number; length?: number }
export interface TraceEntry { contig: string; start: number; end: number; mapq: number; cigar: string; kind: string; pairEnd?: string }
export interface InspectedRead extends ReadDescriptor, Partial<Omit<ReadDetail, keyof ReadDescriptor>> {
  source: Source; point?: ReadPoint; mate?: ReadDetail | 'unmapped' | null; mateLoading?: boolean; others?: { label: string; entries: TraceEntry[] | null; problem?: string }[];
}
/** What the engine writes before a window's columns. */
export interface WindowHeader {
  version: number; locus: Locus; count: number; rows: number; rowFrom: number; omitted: number; downsampled: number;
  coverageBin: number; nativeMs: number; memoryBytes: number; bases: 'none' | 'mismatch' | 'all'; groups: string[]; profile?: unknown;
  reads: number; segments: number; marks: number; coverageLength: number; referenceLength: number;
  /** How many segment qualities follow the reference: every segment's when a read of the page is an Ultima read with an indel, else none. */
  indelQualities?: number;
  /** Why the BAM's reference has no bases here. */
  referenceProblem?: string;
  /** Columns split by their calls: position, then A, C, G and T counts, five numbers each. */
  alleles?: number[];
  /** Insertion sites where several reads insert: position and longest width, two numbers each. */
  insertions?: number[];
  /** Every other insertion site, the same way, for its faint mark: sent for a view narrow enough for the marks. */
  otherInsertions?: number[];
  /** Stretches downsampling thinned: start, end and reads hidden, three numbers each. */
  thinned?: number[];
  /** Each group's first display row, by group index, -1 for none. */
  groupRows?: number[]; layoutMs?: number; encodeMs?: number;
}
/**
 * A page of a window's rows, read in place from the engine's buffer. Read i's segments are
 * [segmentOffsets[i], segmentOffsets[i + 1]) and its marked bases [markOffsets[i], markOffsets[i + 1]).
 */
export interface Columns {
  start: Int32Array; end: Int32Array; row: Int32Array; drawnFrom: Int32Array; drawnTo: Int32Array; mateAhead: Int32Array; insertSize: Int32Array;
  hash: string[]; cigarHash: Uint32Array; segmentOffsets: Int32Array; markOffsets: Int32Array;
  segmentStart: Int32Array; segmentEnd: Int32Array; segmentQuery: Int32Array; segmentLength: Int32Array; segmentOperation: Uint8Array;
  markPosition: Int32Array; markBase: Uint8Array; markKind: Uint8Array; markQuality: Uint8Array;
  /** How sure an Ultima read is of each insertion and deletion, by segment, 255 for none: empty when no read of the page has one. */
  segmentQuality?: Uint8Array;
  colours: Uint8Array; flag: Uint16Array; mapq: Uint8Array; facing: Uint8Array; mateChromosome: Uint8Array; group: Uint8Array; hardClips: Uint8Array;
}
export interface RenderWindow extends WindowHeader { columns: Columns; coverage: Int32Array; reference: string; pageRows: number; demo?: boolean }
export interface Feature { start: number; end: number; label: string; kind?: string; mate?: string | null }
export interface Settings {
  rowHeight: number; bases: 'none' | 'mismatch' | 'all'; clips: boolean; clipBases: 'band' | 'mismatches' | 'all'; mismatchStyle: 'both' | 'letter' | 'colour';
  showsUnmappedMates: boolean; pairs: boolean; shadeBy: string; mapqShade: { low: number; high: number; top: number }; dark: boolean; cursorLine: boolean; scrollZooms: boolean;
  colourBy: string; insertSmall: number; insertLarge: number;
  minimumMappingQuality: number; hideDuplicates: boolean; hideSecondary: boolean; hideSupplementary: boolean; requireSoftClip: boolean;
  downsample: boolean; downsampleDepth: number; minimumInsertSize: number; sortKey: string; sortDescending: boolean; groupBy: string;
  colours: Record<string, string>; geneDirectory: string; tagRules: unknown[];
  [key: string]: any;
}
/** What a view asked the engine for, kept to tell whether it still holds what the view needs. */
export interface Request { locus: Locus; rowFrom: number; pageRows: number; coverageBin: number; version: number; seq: number; insertedBases?: boolean; insertionMarks?: boolean }
export interface TrackView {
  source: Source; pane: string; element: HTMLElement; coverage: HTMLCanvasElement; canvas: HTMLCanvasElement; scroll: HTMLElement; space: HTMLElement;
  data?: RenderWindow; held?: Request; pending?: Request; failed?: { request: Request; at: number }; seq: number; adopted: number;
  /** Aborts the pending request, when a newer read of the view replaces it or the person stops it. */
  stop?: AbortController;
  observer?: ResizeObserver;
}
export interface PaneView {
  pane: string; element: HTMLElement; ruler: HTMLCanvasElement; centre: HTMLCanvasElement; referenceCanvas: HTMLCanvasElement; genesCanvas: HTMLCanvasElement; featureCanvases: HTMLCanvasElement[];
  /** Each track's variants or features over `featureLocus`, in the order of `state.tracks`, and what was asked for last. */
  trackItems?: (DrawnVariant[] | TableFeature[])[]; featureLocus?: Locus; featuresAsked?: Locus; trackHits?: (VariantHit[] | FeatureHit[])[];
  genes?: GenesInView & { locus: Locus }; genesAsked?: Locus; geneHits?: GeneHit[]; shownGenes?: GeneLine[]; genesProblem?: string;
}
export interface MateRow extends ReadDetail { offset: number; reversed?: boolean }
/** Which of a table's columns place its rows and label them, as a column picker chooses. Columns by index. */
export interface FeatureLayout { contig: number; start: number; end: number | null; label: number | null; zeroBased: boolean }
/** A track below the reads: a VCF's variants, or a table laid out on the genome. */
export interface TrackSpec { path: string; kind?: 'variants' | 'features'; layout?: FeatureLayout; name?: string; labelHeading?: string; count?: number; columns?: string[] }
/** One realigned piece, as the engine's batch reports it. */
export interface RealignOutcome { hash: string; name: string; mate: string; piece: string; reference: string; contig: string; position: number; mapq: number; cigar: string; nm: number | null; matched: number; query: number; reverse: boolean; verdict: string }
/** A reference the Realign panel lists, with what keeps the chosen aligner from it. */
export interface RealignReference { path: string; label: string; added: boolean; problem: string | null; canBuild: boolean; direct: boolean }
export interface AppState {
  sources: Source[]; tracks: TrackSpec[]; locus: Locus; compare: Locus | null; settings: Settings;
  panel: string; selected: Map<string, InspectedRead>; read: InspectedRead | null; readLoading: boolean;
  history: Locus[]; cursor: number; profile: boolean; mates: MateRow[]; version: number;
  /** Lines pinned on a base, one to a half; `epoch` counts sorts asked for again, which start the rows afresh. */
  markers: { contig: string; position: number }[]; epoch: number;
  /** Reads focused by a search, by name hash, pinned to the top of the pile, and how the rest are drawn beside them. */
  pinned: string[]; focusMode: 'normal' | 'highlight' | 'isolate'; focusName: string | null;
  /** VCFs opened, an SV caller's listing its events; the one shown, and the variant clicked in a track. */
  variantFiles: VariantFile[]; activeVariant: StructuralVariant | null; selectedVariant: string | null; svSearch: string; svPass: boolean; svTable: TableState;
  fusions: Fusion[]; fusionsFile: string | null; activeFusion: Fusion | null; fusionSupport: Record<string, number> | null; fusionPending: boolean; fusionOnlyCounts: boolean;
  fusionSearch: string; fusionPass: boolean; fusionTable: TableState; making: boolean; madeFusions: number;
  /** The Coverage panel's chart, a BAM's bars by its source's id, and the base last under the pointer. */
  coverage: Record<string, ChromosomeBar[]>; coverageWorking: boolean; pointed: { contig: string; position: number } | null;
  realign: { outcomes: RealignOutcome[]; verdicts: Record<string, string>; status: string; running: boolean; references: RealignReference[]; building: string[] };
  /** The feature clicked in a table track: its track and row. */
  selectedFeature: { track: number; row: number } | null;
  /** A table opened and waiting on its column picker. */
  stagedTable: { path: string; name: string; columns: string[]; rows: number; preview: string[][]; layout: FeatureLayout } | null;
  /** The parked panels': a candidate placement drawn over the pileup, everywhere a read was traced to, every alignment of the reads listed
   * in each BAM, the microhomology at a read's junctions, and what the reads in hand have in common. */
  ghost: Ghost | null;
  trace: { name: string; sources: Record<string, TraceSource>; working: boolean } | null;
  multimap: { rows: MultimapRow[]; names: string[]; working: boolean; expanded: string[]; differences: boolean; alternatives: boolean };
  homology: { window: number; results: HomologyResult[]; junctions: number | null; message: string; working: boolean };
  aggregate: Aggregate | null; aggregateWorking: boolean;
}
export interface Capabilities { reference?: { path: string; index: string | null }; customGenomes?: boolean; threads?: number; protocol: number; engine: string; methods: EngineMethod[]; aligners: {name: string; available: boolean}[]; executables?: Record<string, string | null> }
export interface Reply<T> { result: T; engineMs: number; serverMs: number }
declare global { interface Window { rex: { openPath(path: string): void; timings(): { name: string; ts: number; dur: number }[] } } }
