import type { AppState, Settings, TrackView, PaneView, RenderWindow, Source, SourceSpec, InspectedRead, ReadDescriptor, ReadDetail, ReadPoint, Locus, Capabilities, EngineMethod, Reply, Request, TrackSpec, FeatureLayout, RealignOutcome, RealignReference, ServerInfo, TraceEntry } from './types.js';
import { parseLocus, formatLocus, displayLocus, decodeWindow, syntheticWindow, hitRead, safeSession, alignmentIndexNames, cursorPositionAt, zoomTo, panLocus, clampLocus, fetchInterval, covers, WheelGesture, wheelZoomFactor, ZoomGesture, setViewShift, isAligned, operations, Scale, ZoomScale, READ_SPAN_LIMIT, TRACK_SPAN_LIMIT, MINIMUM_SPAN, INSERTION_SPAN_LIMIT, isProjectID, placeName, recordAt, recordKey, sameRecord, indexOfRecord, type InsertionColumn, type RecordName } from './data.js';
import { drawRuler, drawCentre, drawReference, drawCoverage, drawReads, insertionMarks, insertionMarkAt, markStrip, COVERAGE_HEIGHT, FAR_MISMATCH_READS, defaultColours, theme, themeMode, themes, setRulerBase, patterns, textureTile, forgetTexture, surface, wordsOn, fonts, TOP_INSET, SHADE_CHOICES, shadedAt, type InkTexture, type Word } from './render.js';
import { drawVariants, drawTableFeatures, svColumns, svMatches, svDetails, variantCard, variantSummary, isPass, eventKey, eventKept, byQuality, qualitySaid, breakendPlace, type DrawnVariant, type TableFeature, type StructuralVariant, type VariantHit, type FeatureHit } from './variants.js';
import { fusionColumns, fusionMatches, fusionTitle, fusionEnd, fabricated, typedPlace, isPassing, FABRICATED, type Fusion } from './fusions.js';
import { tableState, tableHTML, attachTables, filtered, sorted, sortBy, orderSaid, commonest, type Column, type TableState } from './tables.js';
import { countRows, fieldRows, depthRows, exonRows, drawSashimi, sashimiList, junctionReads, chromosomeChart, chartReadout, type BaseCounts, type Depth, type ExonDepth, type Junction, type ChromosomeBar, type SashimiStrand } from './coverage.js';
import { drawGenes, packGenes, geneAt, geneCard, GENE_ROW, type GenesInView, type GeneInfo, type GenePlaceInfo, type GeneLine, type TranscriptInfo } from './genes.js';
import { readPanel as readPaneHTML, readPointAt, drawQualityStrip } from './readpane.js';
import { readCardHTML, readCardBase } from './readcard.js';
import { whenOf, ruleSummary, rulesHelp, type TagRule } from './rules.js';
import { Runner } from './runner.js';
import { escape, icon, grouped, counted, bytes, card, field, shown, shownNumber, shown as shownPosition, placeShown, setCoordinateBase, locationOf, copyPathHelp } from './ui.js';
import { nameHash, namesIn, ranked, tally, isDisagreement, verdictColour, primaryIn, supplementaryCount, distinctPlaces, placesOf, placeMark, referenceSpan, homologyBlock, aggregateCards,
  traceRows, contigsTouched, traceLocus, type MultimapRow, type MultimapEntry, type Ghost, type HomologyResult, type Aggregate } from './analysis.js';
import { readViewLink, type ViewLink, type ComparRow } from './link.js';
import { comparCardHTML } from './compar.js';
import { cigarHTML, cigarOperations, defaultCigar } from './cigar.js';

const $ = (selector: string): any => document.querySelector(selector);
const uid = () => crypto.randomUUID();

// Settings, as desktop REX's defaults. Saved ones are taken key by key, so a stale or edited one cannot break the rest.
const defaults: Settings = { rowHeight: 13, bases: 'mismatch', clips: true, clipBases: 'mismatches', mismatchStyle: 'both', pairs: false, shadeBy: 'Mapping quality', mapqShade: { low: 0, high: 60, top: 60 },
  dark: false, cursorLine: true, scrollZooms: false, colourBy: 'Strand', insertSmall: 150, insertLarge: 1000, minimumMappingQuality: 0, hideDuplicates: true,
  hideSecondary: false, hideSupplementary: false, requireSoftClip: false, downsample: false, downsampleDepth: 1000, minimumInsertSize: 0, sortKey: 'Start position',
  sortDescending: false, groupBy: 'None', colours: { ...defaultColours }, geneDirectory: '', tagRules: [], expandVdj: false,
  // Off as REX starts: a key of its own, so settings saved while it was on from the start do not keep it on.
  showsUnmappedMates: false,
  sortTag: 'HP', shadeQuality: false, hoverCounts: true, hoverInspect: false, readCard: false, referenceMinus: false, themeMode: 'light', expandInsertions: false, displayShowsMore: false,
  // Where reads insert enough for a mark at the foot of the depth histogram and, opened out, a column.
  insertionReads: 2, insertionPercent: 5,
  // The share of a column's call quality another base needs to colour the depth, 20% as IGV's.
  allelePercent: 20,
  // Selection, Coverage and the pileup's realignment colouring.
  selectionGrabsMates: false, onlyInteresting: false, coverageDepths: [1, 10, 20, 30], exonDepth: 20, sashimiMinimum: 1, sashimiStrand: 'Both',
  svHidden: [], fusionHidden: [],
  // Colours: base sets and tint, textures, highlights.
  // CIGAR colours picked under Display, More, by operation, M for M and =, H for H and P; none, the theme's own.
  cigarColours: {},
  baseTint: 0.45, baseSets: [], texture: 'None', customTextures: [], selectedBase: false, clipHighlight: false, clipColour: '#ff1493',
  // Settings: paths, programs, the interface, coordinates, the region box and base quality.
  // Where an index REX builds goes, REX's own until one is chosen, and the indexes picked by their files.
  alignerIndexFolder: '', pickedIndexes: [],
  // A gs:// genome loaded by URL, by its build, offered again for that build's BAMs; a signed URL never is.
  rememberedGenomes: {},
  // The project a requester-pays bucket's reads are billed to, empty for gcloud's own.
  billingProject: '',
  resourceRoot: '', driverPanel: '', executables: {}, interfaceSize: '100%', coordinateBase: '1-based', pasteReplaces: true, lowQuality: 20, parkedPanels: false, panelWidth: 360,
  // Realign: the aligner and what it is given, the references ticked, what is sent.
  alignerTool: 'bwa-mem2', alignerProfiles: [], alignerProfile: '', alignerArguments: {}, reporting: { allAlignments: false, xaHitLimit: 50, xaHitLimitLowScore: 200, maxSeedOccurrence: 500, minimumScore: 30, expandTags: true },
  realignReferences: [], realignEnabled: [], realignSources: ['Left clip', 'Right clip'], realignMinimum: 20, batchScope: 'view',
  realignReference: '', realignPiece: 'Full read', realignStyle: 'rows',
  // The Read pane's Realign card, with bwa: its own Min score, -T with -k to seed a match that short, and Use mate.
  realignMinScore: 20, realignWithMate: false,
  // Export: what, how, the table's columns and tags, and where.
  exportFormat: 'bam', exportScope: 'view', exportNames: '', includeSupplementary: true, includeSecondary: true,
  exportColumns: ['read_name', 'source', 'contig', 'position', 'strand', 'mapq', 'cigar', 'alignment_type'], exportTags: [], exportName: '', exportWhere: '~/Downloads', exportSuffix: '.tsv', showSamtools: false, exportFrom: '',
  keybindings: {} };
/** Settings that change what the engine sends, so a change fetches again; the rest only redraw. */
const fetched = new Set(['minimumMappingQuality', 'hideDuplicates', 'hideSecondary', 'hideSupplementary', 'requireSoftClip', 'downsample', 'downsampleDepth',
  'minimumInsertSize', 'sortKey', 'sortTag', 'sortDescending', 'groupBy', 'tagRules', 'pairs', 'showsUnmappedMates', 'bases', 'clipBases', 'clips', 'insertionReads', 'insertionPercent', 'allelePercent']);
function loadSettings(saved: Record<string, any>): Settings {
  const settings = structuredClone(defaults);
  for (const [key, value] of Object.entries(saved ?? {})) {
    if (!(key in defaults) || key === 'colours') continue;
    if (Array.isArray(defaults[key]) ? Array.isArray(value) : typeof value === typeof defaults[key] && value !== null) settings[key] = value;
  }
  for (const [key, value] of Object.entries(saved?.colours ?? {})) if (key in defaultColours && /^#[0-9a-f]{6}$/i.test(String(value))) settings.colours[key] = String(value);
  settings.cigarColours = Object.fromEntries(Object.entries(settings.cigarColours ?? {}).filter(([key, value]) => 'MXIDNSH'.includes(key) && key.length === 1 && /^#[0-9a-f]{6}$/i.test(String(value))));
  settings.rowHeight = Math.max(4, Math.min(40, Math.round(settings.rowHeight) || 13));
  settings.insertionReads = Math.max(1, Math.round(settings.insertionReads) || 2); settings.insertionPercent = Math.max(0, Math.min(100, Math.round(settings.insertionPercent)));
  settings.allelePercent = Math.max(1, Math.min(100, Math.round(settings.allelePercent) || 20));
  // Past the slider's 60, typed, to 255 for STAR's unique reads.
  settings.minimumMappingQuality = Math.max(0, Math.min(255, Math.round(settings.minimumMappingQuality) || 0));
  const bound = (value: unknown, fallback: number) => Number.isFinite(Number(value)) ? Math.max(0, Math.min(255, Math.round(Number(value)))) : fallback;
  // The strip's end, 60 unless raised to 255 for STAR's, and the range within it; a range kept before the strip had an
  // end of its own keeps its ends.
  const shade = settings.mapqShade, high = bound(shade?.high, 60), top = Math.max(1, bound(shade?.top, Math.max(60, high)));
  settings.mapqShade = { low: Math.min(bound(shade?.low, 0), Math.max(0, Math.min(high, top) - 1)), high: Math.min(high, top), top };
  // Shading was a switch, on from the start since v0.3.8: one saved off after then stays off, and settings saved before
  // then, which held it off by default, take it as it now starts. Mapping quality was a Colour by until Shade by took it
  // over: the strand colours, shaded, as it drew.
  if (saved && !('shadeBy' in saved) && saved.shadeMapq === false && 'mapqShade' in saved) settings.shadeBy = 'None';
  if (!SHADE_CHOICES.includes(settings.shadeBy)) settings.shadeBy = defaults.shadeBy;
  if (settings.colourBy === 'Mapping quality') { settings.colourBy = 'Strand'; if (!('shadeBy' in (saved ?? {}))) settings.shadeBy = defaults.shadeBy; }
  return settings;
}
let stored: Record<string, any> = {};
try { stored = JSON.parse(localStorage.getItem('rex-web-settings') ?? '{}'); } catch {}
const state: AppState = { sources: [], tracks: [], locus: { contig: 'chr17', start: 7668000, end: 7670000 }, compare: null, settings: loadSettings(stored),
  panel: 'read', selected: new Map(), read: null, readLoading: false, history: [], cursor: -1, profile: false, mates: [], version: 0, markers: [], epoch: 0, pinned: [],
  focusMode: 'normal', focusName: null, variantFiles: [], activeVariant: null, selectedVariant: null, svSearch: '', svPass: false, svTable: tableState('QUAL', true),
  fusions: [], fusionsFile: null, activeFusion: null, fusionSupport: null, fusionPending: false, fusionOnlyCounts: false, fusionSearch: '', fusionPass: false,
  fusionTable: tableState('TOTAL', true), making: false, madeFusions: 0, coverage: {}, coverageWorking: false, pointed: null,
  realign: { outcomes: [], verdicts: {}, status: '', running: false, references: [], building: [] }, selectedFeature: null, stagedTable: null,
  ghost: null, trace: null, multimap: { rows: [], names: [], working: false, expanded: [], differences: false, alternatives: true },
  homology: { window: 40, results: [], junctions: null, message: '', working: false }, aggregate: null, aggregateWorking: false };
state.svTable.hidden = [...state.settings.svHidden]; state.fusionTable.hidden = [...state.settings.fusionHidden];
setCoordinateBase(state.settings.coordinateBase); setRulerBase(state.settings.coordinateBase);
/**
 * Group and Realignment verdict colour by what one tab alone holds, its groups and its Realign run's verdicts, so they stay
 * in it, as the desktop's do: the Colour by every tab shares waits beneath them and comes back when they go. Where setting
 * them set them in every tab, and turning them off set None.
 */
const staysInItsTab = (colour: string) => colour === 'Group' || colour === 'Realignment verdict';
if (staysInItsTab(state.settings.colourBy)) state.settings.colourBy = defaults.colourBy;
let colourBeneath = state.settings.colourBy;
/** What every tab colours by, whatever this one colours by of its own. */
const sharedColourBy = () => staysInItsTab(state.settings.colourBy) ? colourBeneath : state.settings.colourBy;
/** This tab's Colour by: one of its own keeps what every tab shares beneath it. */
function colourBy(colour: string) {
  if (staysInItsTab(colour) && !staysInItsTab(state.settings.colourBy)) colourBeneath = state.settings.colourBy;
  state.settings.colourBy = colour;
}
function saveSettings() { try { localStorage.setItem('rex-web-settings', JSON.stringify({ ...state.settings, colourBy: sharedColourBy() })); } catch {} }
const trackViews = new Map<string, TrackView>(), paneViews = new Map<string, PaneView>(), cursorOverlays = new Map<string, HTMLElement[]>();
const openingPaths = new Set<string>();
let capabilities: Capabilities | undefined;
/** The macOS wrapper, when the page is in it: its terminal, docked under its tabs as desktop REX's is, which the page
 * asks for and never tells what to run, and the theme it draws that pane in. */
const wrapper = (window as any).webkit?.messageHandlers?.rex as { postMessage(message: unknown): void } | undefined;
let themeTold = '';
/** The engine's token, from the address the server printed, kept for this tab and origin, port included, only. */
let token = (() => {
  const given = new URLSearchParams(location.search).get('token');
  // The token leaves the address; a #view= link beside it stays for the page to read.
  if (given) history.replaceState(null, '', location.pathname + location.hash);
  try { if (given) sessionStorage.setItem('rex-token', given); return sessionStorage.getItem('rex-token') ?? given ?? ''; } catch { return given ?? ''; }
})();
/** The one-time code a tunnel script's Share step opens REX with, traded once the session is up for the person's Google
 *  token. It leaves the address at once. */
const claimCode = (() => {
  const code = /^#claim=([A-Za-z0-9_-]{16,128})$/.exec(location.hash)?.[1] ?? '';
  if (code) history.replaceState(null, '', location.pathname + location.search);
  return code;
})();
/** A shared server prints no address: the page asks it for a session of its own, kept for this tab. A server on one
 *  person's Mac has no sessions, and the page waits for its printed address as before. */
const sessionReady: Promise<void> = token ? Promise.resolve() : fetch('/api/session', { method: 'POST' }).then(async response => {
  if (!response.ok) return;
  token = String((await response.json()).token ?? '');
  try { sessionStorage.setItem('rex-token', token); } catch {}
}).catch(() => {});
/** A session a shared server ended, idle too long: its token is let go, so a reload starts another. */
function sessionEnded(reply: { ended?: boolean }) { if (reply.ended) try { sessionStorage.removeItem('rex-token'); } catch {} }

// Engine requests and the log.
type Level = 'detail' | 'info' | 'warning' | 'error';
let logs: { level: Level; method: string; message: string; time: string; problem?: string }[] = [];
/** What went wrong, as the Problems panel lists it, in full. */
const problems = () => logs.filter(item => item.level === 'error' || item.problem);
const browserTrace: { name: string; cat: string; ph: string; ts: number; dur: number; pid: number; tid: number }[] = [];
function measured(name: string, start: number, thread = 1) { browserTrace.push({ name, cat: 'REX Web', ph: 'X', ts: start * 1000, dur: (performance.now() - start) * 1000, pid: 1, tid: thread }); if (browserTrace.length > 5000) browserTrace.shift(); }
/**
 * A line of the log: what was done, with counts and times, and never a file, a read or a place, as the log is there to be
 * copied and shared. `problem` is what went wrong in full, which the Problems panel alone has.
 */
function log(level: Level, method: string, message: string, problem?: string) {
  logs.push({ level, method, message, time: new Date().toLocaleTimeString(), ...(problem ? { problem } : {}) }); logs = logs.slice(-300);
  $('#log-latest').textContent = message; $('#log-latest').className = level;
  const errors = problems().length;
  $('#log-errors').hidden = !errors; $('#log-errors').textContent = errors; $('#problem-badge').hidden = !errors; $('#problem-badge').textContent = errors;
  $('#health').classList.toggle('failing', errors > 0);
  if (!$('#log').hidden) renderLog();
  if (state.panel === 'problems' && !$('#inspector').hidden) renderPanel();
}
/** The log from the least level chosen up, as the desktop's drawer shows it. */
const levels: Level[] = ['detail', 'info', 'warning', 'error'];
const shownLogs = () => logs.filter(item => levels.indexOf(item.level) >= levels.indexOf(($('#log-level')?.value ?? 'info') as Level));
function renderLog() { $('#log').innerHTML = shownLogs().map(item => `<div class="log-entry ${item.level}">${escape(item.time)} <b>${escape(item.method)}</b> ${escape(item.message)}</div>`).join(''); $('#log').scrollTop = 1e9; }
let busyCount = 0, runnerView: Runner | undefined;
/** The runner in the status bar, as the desktop's: made when first asked for, once the page is there. */
const statusRunner = () => runnerView ??= new Runner($('#runner-canvas'), $('#elapsed'), $('#runner'));
function busy(change: number) {
  busyCount = Math.max(0, busyCount + change);
  const working = busyCount > 0;
  $('#runner').classList.toggle('busy', working); $('#health').classList.toggle('busy', working && !$('#health').classList.contains('failing'));
  statusRunner().set(working, busyCount);
  showWaits();
}
/**
 * Each request under way, by the name its engine's steps come back under, so every wait says what REX is doing at that
 * moment, as the desktop's do: over a track's reads, in the dialog waited on, and in the health square's hover.
 */
const waits = new Map<string, { method: EngineMethod; input: Record<string, any>; started: number; line: string }>();
const waitPrefix = Math.random().toString(36).slice(2, 12);
let waitCount = 0, waitPoll: ReturnType<typeof setTimeout> | undefined;
/** Asks for the steps of the requests that have taken long enough to notice, as often as the desktop's wait text redraws. */
function pollWaits() {
  if (waitPoll || !waits.size) return;
  waitPoll = setTimeout(async () => {
    const now = performance.now(), keys = [...waits].filter(([, wait]) => now - wait.started > 300).map(([key]) => key);
    try {
      if (keys.length) {
        const lines = await server<Record<string, string>>('/api/waits', { keys });
        for (const [key, line] of Object.entries(lines)) { const wait = waits.get(key); if (wait) wait.line = line; }
        showWaits();
      }
    } catch { /* What a wait says is a courtesy: the request itself says if it fails. */ }
    finally { waitPoll = undefined; pollWaits(); }
  }, 250);
}
function showWaits() {
  const said = [...waits.values()].filter(wait => wait.line), step = (...methods: EngineMethod[]) => said.find(wait => methods.includes(wait.method))?.line;
  for (const view of trackViews.values()) {
    const line = said.find(wait => wait.method === 'window' && wait.input.sourceID === view.source.id && wait.input.pane === view.pane)?.line;
    setText(view.element.querySelector('.loading-text'), line || 'Loading reads…');
  }
  const opening = step('open'), aligning = step('tars', 'align', 'build-index'), genome = step('load-genome');
  if (opening && $('#open-dialog').open) { $('#upload-status').hidden = false; setText($('#upload-status'), opening); }
  if (aligning && $('#align-dialog').open) setText($('#align-status'), aligning);
  if (genome) { $('#genome-status').hidden = false; setText($('#genome-status'), genome); }
  $('#health').title = said[0] && !$('#health').classList.contains('failing') ? said[0].line : 'Problems';
}
/**
 * What this page has open, said to the server each time it changes, under the page's own name: no page knows another's, so
 * the server keeps Export and Slice off a file open in any tab, and lets go the files of a tab that is closed.
 */
let holdsSaid = '', holdsTurn = 0;
function sayHolds(left = false) {
  if (!token) return;
  const files = [...state.sources.filter(source => source.path && !source.demo).map(source => ({ path: source.path!, index: source.index, id: source.id })),
    ...[...openingPaths, ...state.tracks.map(track => track.path), ...(state.fusionsFile ? [state.fusionsFile] : [])].map(path => ({ path }))];
  const holds = JSON.stringify(left ? { left } : { files, names: protectedNames() });
  if (holds === holdsSaid) return;
  holdsSaid = holds;
  // Kept alive past the page's end: its last word is what lets its files go.
  fetch('/api/holds', { method: 'POST', keepalive: left, headers: { 'Content-Type': 'application/json', 'X-REX-Token': token }, body: `{"page":"${waitPrefix}","turn":${++holdsTurn},${holds.slice(1)}` })
    .then(response => { if (!response.ok) throw new Error(); }).catch(() => { if (holdsSaid === holds) holdsSaid = ''; });
}
window.addEventListener('pagehide', () => sayHolds(true));
// A page the browser kept, gone back to, has its files open again.
window.addEventListener('pageshow', event => { if (event.persisted) sayHolds(); });
/** A failure, its own words kept for the Problems panel. */
const failed = (method: string, error: any) => log('error', method, 'A failure, in the Problems panel', error?.message ?? String(error));
/** A request a newer one replaced, or one stopped, which says nothing: what replaced it, or the person, speaks for it. */
const unwanted = (error: any) => error?.name === 'AbortError' || /Superseded|^Stopped$/.test(error?.message ?? '');
/** `signal` aborts the request, as a newer read of the view replacing it does: the server stops it too. */
async function rpc<T = any>(method: EngineMethod, input: Record<string, any> = {}, signal?: AbortSignal): Promise<Reply<T>> {
  busy(1); const started = performance.now(), wait = `${waitPrefix}-${++waitCount}`;
  waits.set(wait, { method, input, started, line: '' }); pollWaits();
  try {
    await sessionReady;
    const response = await fetch('/api/rpc', { method: 'POST', headers: { 'Content-Type': 'application/json', 'X-REX-Token': token }, body: JSON.stringify({ ...input, method, wait }), signal });
    if (!response.ok) { const reply = await response.json().catch(() => ({})); sessionEnded(reply); throw new Error(reply.error ?? `The engine did not answer (${response.status})`); }
    const binary = response.headers.get('Content-Type')?.startsWith('application/octet-stream');
    const result = binary ? await response.arrayBuffer() : await response.json();
    return { result, engineMs: Number(response.headers.get('X-REX-Engine-Ms')), serverMs: Number(response.headers.get('X-REX-Server-Ms')) };
  } catch (error) { if (!unwanted(error)) failed(method, error); throw error; }
  finally { waits.delete(wait); measured(`HTTP ${method}`, started, 2); busy(-1); }
}
function toast(message: string) { $('#toast').textContent = message; $('#toast').hidden = false; clearTimeout(toastTimer); toastTimer = setTimeout(() => $('#toast').hidden = true, 6000); }
let toastTimer: ReturnType<typeof setTimeout>;
const attempt = (operation: () => any) => Promise.resolve().then(operation).catch(error => { if (!unwanted(error)) toast(error.message); });
// Copying starts within the click that asks for it: Safari and the wrapper's web view refuse a clipboard write made
// after the click returns, as one made through attempt is. Resolves whether it copied; a failure is shown as attempt shows it.
function copyToClipboard(text: () => string | Promise<string>): Promise<boolean> {
  let writing: Promise<void>;
  try { writing = writeClipboard(text()); } catch (error) { writing = Promise.reject(error); }
  return writing.then(() => true, error => { toast(error.message); return false; });
}
// The wrapper copies natively; a page served over plain http, other than from this Mac, has no clipboard API and copies
// as a selection does; a value still being worked out goes as a ClipboardItem, which keeps the click's permission.
function writeClipboard(text: string | Promise<string>): Promise<void> {
  if (wrapper) return Promise.resolve(text).then(value => wrapper.postMessage({ copy: value }));
  const clipboard = window.isSecureContext ? navigator.clipboard : undefined;
  if (!clipboard) return Promise.resolve(text).then(copyBySelection);
  if (typeof text === 'string') return clipboard.writeText(text);
  if (typeof ClipboardItem === 'undefined') return text.then(value => clipboard.writeText(value));
  return clipboard.write([new ClipboardItem({ 'text/plain': text.then(value => new Blob([value], { type: 'text/plain' })) })])
    .catch(() => text.then(value => clipboard.writeText(value)));
}
function copyBySelection(text: string) {
  const area = document.createElement('textarea'), focused = document.activeElement as HTMLElement | null;
  area.value = text; area.readOnly = true; area.style.cssText = 'position:fixed;top:0;left:0;opacity:0';
  document.body.append(area); area.select();
  const copied = document.execCommand('copy'); area.remove(); focused?.focus();
  if (!copied) throw new Error('The browser did not allow copying');
}

function sourceInput(source: Source): SourceSpec { if (!source.path) throw new Error('Open a BAM first'); return { path: source.path, ...(source.index ? { index: source.index } : {}) }; }
const activeSource = () => state.read?.source ?? state.sources.find(source => source.kind === 'bam' && !source.demo) ?? state.sources[0];
function readInput(source: Source, read: ReadDescriptor) { return { ...sourceInput(source), contig: read.contig, position: read.position, hash: read.hash, flag: read.flag, cigarHash: read.cigarHash ?? 0 }; }
function rules() {
  const s = state.settings;
  return { filter: { minimumMappingQuality: +s.minimumMappingQuality, hideDuplicates: s.hideDuplicates, hideSecondary: s.hideSecondary, hideSupplementary: s.hideSupplementary,
    requireSoftClip: s.requireSoftClip, downsample: s.downsample, downsampleDepth: +s.downsampleDepth, minimumInsertSize: +s.minimumInsertSize || 0 },
    sortKey: s.sortKey, sortTag: s.sortTag, sortDescending: !!s.sortDescending, groupBy: s.groupBy, tagRules: s.tagRules };
}
function setting(key: string, value: any) {
  if (key === 'colourBy') colourBy(value); else state.settings[key] = value;
  saveSettings();
  if (key === 'allelePercent') retitleCoverage();
  if (fetched.has(key)) state.version++;
  updateChrome(); scheduleDraw(true);
}

// Views: a pane holds a ruler, each BAM's coverage and reads, and the reference and tracks rows.
const region = (pane: string) => pane === 'main' ? state.locus : state.compare ?? state.locus;
const contigLength = (locus: Locus) => (state.sources.find(s => s.kind === 'bam') ?? state.sources[0])?.meta?.contigs.find(c => c.name === locus.contig)?.length ?? Number.MAX_SAFE_INTEGER;
/** The last view of each half drawn with every read in it, which a read stopped by hand goes back to. */
const wholeViews = new Map<string, Locus>();
/** A half's view whose read was stopped with no view to go back to: not read again until it moves. */
const stoppedViews = new Map<string, string>();
const regionKey = (locus: Locus) => `${locus.contig}:${locus.start}:${locus.end}`;
function setRegion(pane: string, next: Locus) {
  const current = region(pane);
  if (next.contig === current.contig && next.start === current.start && next.end === current.end) return;
  if (pane === 'main') state.locus = next; else state.compare = next;
  stoppedViews.delete(pane);
  scheduleDraw(); updateRegionChrome();
}
/** Panning and zooming do not push history; only jumps do, as on the desktop. */
function jump(target: Locus, pane = 'main', history = true) {
  const next = clampLocus(target, contigLength(target));
  if (pane === 'main' && history) { state.history = state.history.slice(0, state.cursor + 1); state.history.push(next); state.cursor = state.history.length - 1; }
  if (next.contig !== region(pane).contig) for (const view of trackViews.values()) if (view.pane === pane) view.scroll.scrollTop = 0;
  setRegion(pane, next);
}
const pan = (pane: string, bases: number) => setRegion(pane, panLocus(region(pane), bases, contigLength(region(pane))));
/** The span each half's zoom has reached, fraction and all, so many gentle steps add up as one large one does. */
const exactSpans = new Map<string, number>();
function zoom(pane: string, factor: number, anchor?: number) {
  const view = region(pane), span = view.end - view.start, held = exactSpans.get(pane);
  const exact = Math.max(MINIMUM_SPAN, (held !== undefined && Math.trunc(held) === span ? held : span) * factor);
  const next = zoomTo(view, Math.trunc(exact), anchor, contigLength(view));
  exactSpans.set(pane, next.end - next.start === Math.trunc(exact) ? exact : next.end - next.start);
  setRegion(pane, next);
}
/** The base under the pointer while it is on a half's coverage or reads, as the desktop's PointedBase. */
let pointedTrack: { pane: string; contig: string; position: number } | null = null;
/**
 * Zoom In and Zoom Out from the keys, a menu or a button, as the desktop's zoomInPlace: the base under the pointer stays
 * where it is while the pointer is on the tracks, as a pinch keeps it; else a line pinned in view does; else the view
 * zooms about its centre. In a split, the keys zoom the half under the pointer, and the toolbar's buttons the first.
 */
function zoomInPlace(factor: number) {
  const pane = pointedTrack && (pointedTrack.pane === 'main' || state.compare) ? pointedTrack.pane : 'main', view = region(pane);
  const inView = (place: { contig: string; position: number }) => place.contig === view.contig && view.start <= place.position && place.position < view.end;
  const anchor = pointedTrack?.pane === pane && inView(pointedTrack) ? pointedTrack.position : state.markers.find(inView)?.position;
  zoom(pane, factor, anchor);
  readNow(pane);
}
/**
 * The zoom slider's: the first half `width` wide, zoomed from `from`, where its drag began, about a line pinned in it or
 * else its centre, as the desktop's zoom(toWidth:from:).
 */
function zoomToWidth(width: number, from = state.locus) {
  if (width === state.locus.end - state.locus.start) return;
  const anchor = state.markers.find(place => place.contig === from.contig && from.start <= place.position && place.position < from.end)?.position;
  exactSpans.delete('main');
  setRegion('main', zoomTo(from, width, anchor, contigLength(from)));
}

// Reading a zoomed view: zoomed out past the reads already read, those show at once at the new scale, blank beyond them,
// and the view is read once: once a pinch, the wheel or a drag along the zoom rests, or its fingers lift; for a button
// or a key, at once. Read at every step, each step's read ran to its end, and the last waited behind them all.
/** A pinch's, the wheel's or the zoom slider's view of each half, waiting for it to rest before it is read. */
const restingZooms = new Map<string, ReturnType<typeof setTimeout>>();
/** How long a zoom rests before its view is read, as the desktop's: Safari says when a pinch's fingers lift, a wheel never. */
const ZOOM_REST = 150;
function readOnceRested(pane: string) {
  clearTimeout(restingZooms.get(pane));
  restingZooms.set(pane, setTimeout(() => { restingZooms.delete(pane); scheduleDraw(); }, ZOOM_REST));
}
/** The view read at once, not after a rest: a pinch's fingers lifted, the slider let go, a button or a key. */
function readNow(pane: string) {
  if (!restingZooms.has(pane)) return;
  clearTimeout(restingZooms.get(pane)); restingZooms.delete(pane); scheduleDraw();
}
/** Whether a BAM's reads are being read for a view they do not yet cover, which its loading card says. */
const readingView = (view: TrackView) => !!view.pending && region(view.pane).end - region(view.pane).start <= READ_SPAN_LIMIT
  && !(view.data && covers(view.data.locus, region(view.pane)));
/**
 * Stops the read of a half's view under way, from the Stop on its card or Escape, as the desktop's stopReading: the half
 * goes back to the last view it showed with every read in it. Whether there was a read to stop.
 */
function stopReading(pane: string) {
  const views = [...trackViews.values()].filter(view => view.pane === pane);
  if (!views.some(readingView)) return false;
  clearTimeout(restingZooms.get(pane)); restingZooms.delete(pane);
  for (const view of views) { view.stop?.abort(); view.stop = undefined; view.pending = undefined; }
  const back = wholeViews.get(pane), now = region(pane);
  if (back && back.contig === now.contig) setRegion(pane, back); else stoppedViews.set(pane, regionKey(now));
  log('info', 'fetch', 'stopped by hand'); scheduleDraw(true);
  return true;
}

// Insertion columns: Expand insertions opens each site within 2 kb where reads insert enough, as wide as its longest
// insertion, and a site can be opened or closed on its own, from its mark or a read's menu.
const insertionChoices = new Map<string, Map<number, number | 'longest' | 'closed'>>();
function columnsFor(pane: string): InsertionColumn[] {
  const view = region(pane);
  if (view.end - view.start > INSERTION_SPAN_LIMIT) return [];
  const chosen = insertionChoices.get(view.contig);
  if (!state.settings.expandInsertions && !chosen?.size) return [];
  // The sites where reads insert enough, with their longest insertion, from every BAM's window in this half, and every
  // other site's longest, where a faint mark opens one.
  const recurring = new Map<number, number>(), widths = new Map<number, number>();
  for (const view_ of trackViews.values()) {
    if (view_.pane !== pane || view_.data?.locus.contig !== view.contig) continue;
    const sites = view_.data.insertions ?? [], others = view_.data.otherInsertions ?? [];
    for (let at = 0; at + 1 < sites.length; at += 2) recurring.set(sites[at], Math.max(recurring.get(sites[at]) ?? 0, sites[at + 1]));
    for (const list of [sites, others]) for (let at = 0; at + 1 < list.length; at += 2) widths.set(list[at], Math.max(widths.get(list[at]) ?? 0, list[at + 1]));
  }
  const columns: InsertionColumn[] = [];
  for (const [site] of recurring) if (!chosen?.has(site) && state.settings.expandInsertions) columns.push({ position: site, width: widths.get(site)! });
  for (const [site, choice] of chosen ?? []) {
    if (choice === 'closed') continue;
    const width = choice === 'longest' ? widths.get(site) : choice;
    if (width) columns.push({ position: site, width });
  }
  return columns.filter(column => view.start < column.position && column.position < view.end).sort((a, b) => a.position - b.position);
}
/** Whether a view's window needs every insertion site, for the faint marks in the depth track's strip. */
const marksWanted = (view: Locus) => markStrip(COVERAGE_HEIGHT, view.end - view.start) > 0;
/** Whether a view's window needs each read's inserted bases, for a column to draw them in. */
const needsInserted = (view: Locus) => state.settings.bases !== 'none' && view.end - view.start <= INSERTION_SPAN_LIMIT
  && (state.settings.expandInsertions || !!insertionChoices.get(view.contig)?.size);
/** A site's column opened or closed, as its mark is clicked: once chosen, the setting no longer speaks for it. */
function toggleInsertion(pane: string, site: number, width?: number) {
  const contig = region(pane).contig, choices = insertionChoices.get(contig) ?? new Map();
  const open = columnsFor(pane).some(column => column.position === site);
  choices.set(site, open ? 'closed' : width ?? 'longest'); insertionChoices.set(contig, choices);
  log('info', 'insertions', `${open ? 'closed' : 'opened'} an insertion`);
  scheduleDraw(true);
}

/** The cut-off a coverage column takes its bases' colours from, said where they show, on its track's name. */
const coverageTip = (name: string) => `${name}\n\nA column takes its bases' colours where ${state.settings.allelePercent}% or more of its calls' quality is not the reference's`;
function retitleCoverage() { document.querySelectorAll<HTMLElement>('[data-coverage-name]').forEach(name => { name.title = coverageTip(name.dataset.coverageName!); }); }
/** A BAM's own file name, as its path names it, and its title: a link's OLD or NEW with the file name beside it. */
const fileOf = (source: Source) => source.path ? shownName(source.path) : '';
const trackTitle = (source: Source, name = source.label) => { const file = fileOf(source); return file && file !== source.label ? `${name} · ${file}` : name; };
/** What a pane knew of its genes, kept across a layout so a rebuilt pane does not ask again. */
const keptGenes = new Map<string, Pick<PaneView, 'genes' | 'genesAsked' | 'genesProblem'>>();
function layout() {
  for (const view of paneViews.values()) keptGenes.set(view.pane, { genes: view.genes, genesAsked: view.genes ? view.genesAsked : undefined, genesProblem: view.genesProblem });
  for (const view of trackViews.values()) view.observer?.disconnect();
  cursorOverlays.clear(); trackViews.clear(); paneViews.clear(); $('#panes').replaceChildren();
  const bams = state.sources.filter(source => source.kind === 'bam');
  for (const pane of state.sources.length ? state.compare ? ['main', 'compare'] : ['main'] : []) {
    const container = document.createElement('section'); container.className = 'pane'; container.dataset.pane = pane;
    if (state.compare) {
      const form = document.createElement('form'); form.className = 'split-header';
      form.innerHTML = `<input aria-label="Region of this half" spellcheck="false" autocomplete="off" value="${escape(displayLocus(region(pane), baseOffset()))}">`;
      form.onsubmit = event => { event.preventDefault(); attempt(async () => jump(await resolveRegion(form.querySelector('input')!.value), pane)); };
      pasteReplacing(form.querySelector('input')!, pane);
      container.append(form);
    }
    container.insertAdjacentHTML('beforeend', '<div class="row centre-row"><div class="spacer-gutter"></div><div class="track-body"><canvas class="centre-canvas"></canvas></div></div>'
      + '<div class="row ruler-row"><div class="spacer-gutter"></div><div class="track-body"><canvas class="ruler-canvas"></canvas></div></div>');
    for (const source of bams) {
      const controls = `<div class="track-controls"><button title="Move up" data-move="${source.id}" data-direction="-1">${icon('up')}</button><button title="Move down" data-move="${source.id}" data-direction="1">${icon('down')}</button><button class="close" title="Close this BAM" data-remove="${source.id}">${icon('xmark')}</button></div>`;
      // A track a link names, OLD or NEW, still says which BAM it is, by its own file name under the name.
      const file = fileOf(source), named = file && file !== source.label ? `<small class="track-file" data-sensitive title="${escape(source.path ?? file)}">${escape(file)}</small>` : '';
      // Beside the name, a copy button for where the BAM is. A file chosen in the browser has none: the page never learns
      // where it sits, only the server's copy, which goes when the server stops.
      const help = source.path && !source.demo && !uploads.has(source.path) ? copyPathHelp(source.path) : '';
      const copy = help ? `<button type="button" class="copy-path" data-copy-path="${source.id}" title="${escape(help)}" aria-label="${escape(help)}">${icon('copy')}</button>` : '';
      container.insertAdjacentHTML('beforeend', `<div class="track coverage-track"><div class="gutter"><div class="track-name"><strong data-sensitive data-coverage-name="${escape(trackTitle(source))}" title="${escape(coverageTip(trackTitle(source)))}">${escape(source.label)}</strong>${copy}</div>${named}<small class="coverage-stat">[0, 0]</small>${controls}</div><div class="track-body"><canvas class="coverage-canvas"></canvas></div></div>`
        + `<div class="track reads-track" data-source="${source.id}"><div class="gutter"><div class="track-name"><strong data-sensitive title="${escape(trackTitle(source))}">${escape(source.label)}</strong>${copy}</div>${named}<small class="track-stat">loading</small>${controls}</div><div class="track-body"><div class="read-scroll"><div class="virtual-space"><canvas class="reads-canvas"></canvas></div></div><div class="scroll-thumb"></div><div class="selected-base" hidden></div>`
        + `<div class="loading-card" hidden><span class="loading-text">Loading reads…</span><button type="button" class="chip" data-stop-reading="${pane}" title="Stop reading, and go back to the last view shown whole. Escape on the reads does too.">Stop</button></div></div></div>`);
      const coverage = container.lastElementChild!.previousElementSibling as HTMLElement, track = container.lastElementChild as HTMLElement;
      const view: TrackView = { source, pane, element: track, coverage: coverage.querySelector('canvas')!, canvas: track.querySelector('canvas')!, scroll: track.querySelector<HTMLElement>('.read-scroll')!,
        space: track.querySelector<HTMLElement>('.virtual-space')!, seq: 0, adopted: 0 };
      trackViews.set(`${source.id}:${pane}`, view);
      let thumbTimer: ReturnType<typeof setTimeout>;
      view.scroll.onscroll = () => { scheduleDraw(); const thumb = track.querySelector<HTMLElement>('.scroll-thumb')!; thumb.classList.add('shown'); clearTimeout(thumbTimer); thumbTimer = setTimeout(() => thumb.classList.remove('shown'), 900); };
      view.canvas.addEventListener('click', event => attempt(() => inspect(view, event)));
      attachSweep(view); attachPicking(view);
      // Read pane follows the pointer: a read the pointer rests on opens as a click opens it.
      let restTimer: ReturnType<typeof setTimeout>;
      view.canvas.addEventListener('mousemove', event => {
        if (!state.settings.hoverInspect || event.buttons) return;
        clearTimeout(restTimer);
        restTimer = setTimeout(() => attempt(async () => {
          if (!view.data) return;
          const index = pointerRead(view, event); if (index < 0) return;
          const record = recordAt(view.data, index); if (state.read && sameRecord(state.read, record)) return;
          const box = view.canvas.getBoundingClientRect(), shown = region(view.pane), columns = columnsFor(view.pane), position = cursorPositionAt(shown, event.clientX - box.left, box.width, columns) ?? record.position;
          await inspectDescriptor({ source: view.source, ...record }, false, readPointAt(view.data, index, position, event.clientX - box.left, shown, box.width, columns));
        }), 150);
      });
      view.canvas.addEventListener('mouseleave', () => { clearTimeout(restTimer); view.element.querySelector<HTMLElement>('.selected-base')!.hidden = true; });
      view.canvas.addEventListener('mousemove', event => markSelectedBase(view, event));
      // Hover: a card beside the pointer for the read it rests on, gone as the pointer leaves the reads or they scroll.
      view.canvas.addEventListener('mousemove', event => readCardAfterDwell(view, event));
      view.canvas.addEventListener('mouseleave', hideReadCard);
      view.scroll.addEventListener('wheel', hideReadCard, { passive: true });
      // Depth counts on hover: the reads' calls at the base under the pointer, in a card under the depth track.
      const coverageBody = coverage.querySelector<HTMLElement>('.track-body')!;
      let countsTimer: ReturnType<typeof setTimeout>, countsSerial = 0;
      coverageBody.addEventListener('pointermove', event => {
        if (!state.settings.hoverCounts || event.buttons || view.source.demo) return;
        clearTimeout(countsTimer);
        const serial = ++countsSerial;
        countsTimer = setTimeout(() => attempt(async () => {
          const box = coverageBody.getBoundingClientRect(), shown = region(view.pane), position = cursorPositionAt(shown, event.clientX - box.left, box.width, columnsFor(view.pane));
          if (position === null || shown.end - shown.start > READ_SPAN_LIMIT) return;
          const { result } = await rpc<{ forward: number[]; reverse: number[]; reference: string | null } | null>('counts', { ...sourceInput(view.source), sourceID: view.source.id, pane: view.pane, position });
          if (serial !== countsSerial || !result) return;
          showCounts(`${shown.contig}:${shownPosition(position)}`, result, event.clientX, box.bottom);
        }), 80);
      });
      coverageBody.addEventListener('pointerleave', () => { clearTimeout(countsTimer); countsSerial++; document.querySelector('.counts-card')?.remove(); });
      coverageBody.addEventListener('click', event => {
        if (suppressClick || !view.data) return;
        const box = coverageBody.getBoundingClientRect(), x = event.clientX - box.left, y = event.clientY - box.top;
        const site = insertionMarkAt(x, y, insertionMarks(view.data, region(view.pane), new Scale(region(view.pane), box.width, columnsFor(view.pane))));
        if (site !== null) toggleInsertion(view.pane, site);
      });
      view.observer = new ResizeObserver(() => scheduleDraw()); view.observer.observe(track.querySelector<HTMLElement>('.track-body')!);
    }
    const reference = bams[0]?.meta;
    const minus = !!state.settings.referenceMinus;
    container.insertAdjacentHTML('beforeend', `<div class="track reference-track"><div class="gutter"><div class="inline"><button class="strand${minus ? ' minus' : ''}" data-action="flip-strand" title="The strand the reference reads: ${minus ? 'minus, complemented' : 'plus'}. Click to flip it">${icon(minus ? 'arrow-left' : 'arrow-right')}</button><strong>Reference</strong><small class="reference-stat${minus ? ' minus' : ''}">${reference?.reference ? `${reference.build ? `V${reference.build}` : 'loaded'}${minus ? ', minus' : ''}` : 'not loaded'}</small></div></div><div class="track-body"><canvas class="reference-canvas" aria-label="Reference sequence"></canvas></div></div>`
      + `<div class="track genes-track"><div class="gutter"><strong>Genes</strong><small class="genes-stat"></small></div><div class="track-body genes-body"><canvas class="genes-canvas"></canvas></div></div>`
      + state.tracks.map((track, index) => `<div class="track feature-track" data-track="${index}"><div class="gutter"><strong data-sensitive title="${escape(track.path)}">${escape(trackName(track))}</strong><small class="feature-stat"></small><div class="track-controls">`
        + `<button title="Move up" data-move-track="${index}" data-direction="-1"${index ? '' : ' disabled'}>${icon('up')}</button><button title="Move down" data-move-track="${index}" data-direction="1"${index < state.tracks.length - 1 ? '' : ' disabled'}>${icon('down')}</button>`
        + `<button class="close" title="Remove the track" data-remove-track="${index}">${icon('xmark')}</button></div></div><div class="track-body"><canvas class="feature-canvas"></canvas></div></div>`).join(''));
    const paneView: PaneView = { pane, element: container, ruler: container.querySelector('.ruler-canvas')!, centre: container.querySelector('.centre-canvas')!, referenceCanvas: container.querySelector('.reference-canvas')!,
      genesCanvas: container.querySelector('.genes-canvas')!, featureCanvases: [...container.querySelectorAll<HTMLCanvasElement>('.feature-canvas')], ...keptGenes.get(pane) };
    paneViews.set(pane, paneView);
    container.querySelectorAll<HTMLElement>('.feature-track').forEach(track => {
      const index = Number(track.dataset.track), body = track.querySelector<HTMLElement>('.track-body')!;
      body.addEventListener('click', event => attempt(() => clickTrack(pane, index, event)));
    });
    const genesBody = container.querySelector<HTMLElement>('.genes-body')!;
    genesBody.addEventListener('click', event => attempt(() => showGeneCard(pane, event)));
    genesBody.addEventListener('contextmenu', event => { event.preventDefault(); geneMenu(pane, event); });
    $('#panes').append(container);
    for (const body of container.querySelectorAll<HTMLElement>('.track-body')) {
      const labelled = !!body.closest('.ruler-row');
      if (!body.closest('.centre-row')) attachCursor(body, pane, labelled);
      attachNavigation(body, pane);
    }
    attachPinch(container, pane);
  }
  updateChrome(); scheduleDraw();
}

// Drawing: every view once a frame at most, and only what changed fetched.
let frame = 0, drawnFrames = 0;
/** Bumped whenever what is drawn changes other than by moving: data landing, settings, selection, theme. */
let paint = 0;
function scheduleDraw(changed = false) { if (changed) paint++; if (!frame) frame = requestAnimationFrame(() => { frame = 0; drawAll(); }); }
/** Written only when different, so a frame does not dirty the page's layout for nothing. */
function setText(element: Element | null, text: string) { if (element && element.textContent !== text) element.textContent = text; }
const painted = new WeakMap<object, string>();
/** Whether a canvas needs drawing again, by a key of everything it is drawn from. */
function stale(canvas: object, key: string) { if (painted.get(canvas) === key) return false; painted.set(canvas, key); return true; }
const bodyWidth = (element: Element | null) => Math.max(1, (element as HTMLElement | null)?.clientWidth ?? 1);
function drawAll() {
  const started = performance.now(), palette = theme(state.settings);
  for (const pane of paneViews.values()) drawPane(pane, palette);
  for (const view of trackViews.values()) { drawView(view, palette); ensure(view); }
  for (const pane of paneViews.values()) { ensureFeatures(pane); ensureGenes(pane); }
  // Each half's view while every BAM's reads cover it, which a read stopped goes back to.
  for (const pane of paneViews.keys()) {
    const view = region(pane), bams = [...trackViews.values()].filter(track => track.pane === pane && track.source.kind === 'bam');
    if (bams.length && view.end - view.start <= READ_SPAN_LIMIT && bams.every(track => covers(track.data?.locus, view))) wholeViews.set(pane, { ...view });
  }
  updateSummary(); panelFollowsView();
  if (trackViews.size) { drawnFrames++; measured('frame', started); }
}
function drawPane(pane: PaneView, palette = theme(state.settings)) {
  const view = region(pane.pane), width = bodyWidth(pane.ruler.parentElement);
  // Scrolling the reads leaves these as they are.
  const columns = columnsFor(pane.pane);
  if (!stale(pane, `${view.contig}:${view.start}:${view.end}:${width}:${paint}:${devicePixelRatio}:${JSON.stringify(columns)}`)) return;
  drawCentre(pane.centre, view, width, palette, columns); drawRuler(pane.ruler, view, width, palette, columns); drawMarkers(pane); replaceStrips();
  const held = [...trackViews.values()].filter(v => v.pane === pane.pane && v.data?.referenceLength && v.data.locus.contig === view.contig).map(v => v.data!);
  const best = held.find(data => covers(data.locus, view)) ?? held[0];
  const meta = state.sources.find(s => s.kind === 'bam')?.meta;
  const unread = [...trackViews.values()].find(v => v.pane === pane.pane && v.data?.referenceProblem && covers(v.data.locus, view))?.data!.referenceProblem;
  drawReference(pane.referenceCanvas, view, best ? { start: best.locus.start, bases: best.reference } : null, width, palette,
    !meta?.reference ? (meta?.referenceProblem ?? meta?.referenceMismatch ?? 'Reference not loaded') : view.end - view.start > READ_SPAN_LIMIT ? 'Zoom in to read bases' : unread ?? 'Reading the reference…', state.settings.referenceMinus, columns,
    !!meta && !meta.reference || !!unread);
  const genes = pane.genes?.locus.contig === view.contig ? pane.genes : undefined, lines = genes ? packGenes(genes.lines, view) : [];
  pane.shownGenes = lines;
  const rows = lines.length ? Math.max(...lines.map(line => line.row)) + 1 : 0, bam = state.sources.find(s => s.kind === 'bam');
  pane.geneHits = drawGenes(pane.genesCanvas, lines, view, width, Math.max(96, rows * GENE_ROW + 8), palette, state.settings.dark,
    pane.genesProblem ? 'No gene data: set an Ensembl folder in Settings' : !genes && bam && !bam.demo ? 'Loading genes…' : undefined, columns);
  const shown = new Set(lines.map(line => line.gene.id)).size;
  setText(pane.genesCanvas.closest('.track')!.querySelector('.genes-stat'), pane.genesProblem ? 'no data, set Ensembl' : !genes ? (bam && !bam.demo ? 'loading' : '') : shown ? `${grouped(shown)} in view` : 'none here');
  // Past what the engine reads a track over, none is drawn, as with reads; none is said to be here before it has been read here.
  const span = view.end - view.start, wide = span > TRACK_SPAN_LIMIT, landed = !wide && covers(pane.featureLocus, view);
  const tracks = !wide && pane.featureLocus?.contig === view.contig ? pane.trackItems ?? [] : [];
  pane.trackHits = [];
  pane.featureCanvases.forEach((canvas, index) => {
    const spec = state.tracks[index], items = (tracks[index] ?? []) as { start: number; end: number }[], what = spec && isVariantTrack(spec) ? 'variants' : 'features';
    const none = wide ? `Zoom in to see ${what}: this view is ${grouped(span)} bp, ${what} show below ${grouped(TRACK_SPAN_LIMIT)} bp` : landed ? undefined : `Loading ${what}…`;
    const inView = items.filter(item => item.start < view.end && item.end > view.start);
    pane.trackHits![index] = spec && isVariantTrack(spec)
      ? drawVariants(canvas, inView as DrawnVariant[], view, width, 46, palette, themeMode(state.settings), state.selectedVariant, columns, none)
      : drawTableFeatures(canvas, inView as TableFeature[], view, width, 46, palette, { feature: palette.feature, highlight: palette.highlight },
        state.selectedFeature?.track === index ? state.selectedFeature.row : null, columns, none);
    if (landed || !inView.length) setText(canvas.closest('.track')!.querySelector('.feature-stat'), landed ? `${grouped(inView.length)} in view` : '');
  });
}
function drawView(view: TrackView, palette = theme(state.settings)) {
  if (!view.element.isConnected) return;
  const view_ = region(view.pane), width = bodyWidth(view.scroll), height = Math.max(1, view.scroll.clientHeight), rowHeight = state.settings.rowHeight;
  // Too wide to fetch, a view shows no reads and no coverage, as on the desktop, rather than what was last held.
  const tooWide = view_.end - view_.start > READ_SPAN_LIMIT, data = tooWide ? undefined : view.data, columns = columnsFor(view.pane), opened = JSON.stringify(columns);
  if (stale(view.coverage, `${view_.contig}:${view_.start}:${view_.end}:${width}:${paint}:${devicePixelRatio}:${opened}`)) {
    const peak = drawCoverage(view.coverage, data, view_, width, palette, { ...defaultColours, ...state.settings.colours }, columns);
    setText(view.coverage.closest('.track')!.querySelector('.coverage-stat'), `[0, ${grouped(peak)}]`);
  }
  const top = readsTop(view), rows = data?.rows ?? 0, content = rows * rowHeight + top + 6, space = Math.max(height, content) + 'px';
  if (view.space.style.height !== space) view.space.style.height = space;
  if (stale(view.canvas, `${view_.contig}:${view_.start}:${view_.end}:${width}:${height}:${view.scroll.scrollTop}:${paint}:${devicePixelRatio}:${opened}:${top}`)) {
    const mine = [...state.selected.values()].filter(read => read.source.id === view.source.id), byRecord = !state.settings.selectionGrabsMates;
    const selected = new Set(mine.map(read => byRecord ? recordKey(read) : read.hash));
    const judged = Object.keys(state.realign.verdicts).length > 0;
    drawReads(view.canvas, data, { region: view_, width, height, scrollTop: view.scroll.scrollTop, settings: state.settings, selected, byRecord, columns,
      focused: new Set(state.pinned), focusMode: state.focusMode, verdicts: judged ? state.realign.verdicts : undefined, onlyInteresting: judged && state.settings.onlyInteresting,
      top, ghost: ghostFor(view) });
    if (data) drawPicks(view, data, view_, width, columns);
  }
  const thumb = view.element.querySelector<HTMLElement>('.scroll-thumb')!;
  thumb.hidden = content <= height;
  if (content > height) { const size = Math.max(24, height * height / content); thumb.style.height = size + 'px'; thumb.style.top = (view.scroll.scrollTop / (content - height)) * (height - size) + 'px'; }
  const reading = readingView(view), card = view.element.querySelector<HTMLElement>('.loading-card')!;
  view.element.querySelector('.track-body')!.classList.toggle('loading', reading);
  if (card.hidden === reading) card.hidden = !reading;
  if (!view.failed) setText(view.element.querySelector('.track-stat'), tooWide ? '' : !data ? (view.pending ? 'loading' : '') : `${grouped(data.count)} reads, ${grouped(data.rows)} rows${data.omitted ? `, ${grouped(data.omitted)} not shown` : ''}${data.bases !== 'none' && data.count > FAR_MISMATCH_READS ? ', mismatches zoomed in only' : ''}`);
}
function updateSummary() {
  const views = [...trackViews.values()].filter(view => view.pane === 'main' && view.data?.locus.contig === state.locus.contig), bams = state.sources.filter(source => source.kind === 'bam');
  if (!bams.length) { setText($('#summary'), ''); return; }
  if (state.locus.end - state.locus.start > READ_SPAN_LIMIT) { setText($('#summary'), 'Zoom in to see reads'); return; }
  const parts = [`${counted(views.reduce((sum, view) => sum + view.data!.count, 0), 'read')} across ${counted(bams.length, 'BAM')}`];
  const hidden = views.reduce((sum, view) => sum + view.data!.downsampled, 0);
  if (hidden) parts.push(`${grouped(hidden)} hidden by downsampling`);
  if (state.settings.bases === 'none') parts.push('bases off');
  if (!bams[0].meta.reference) parts.push('no reference');
  parts.push(bytes(views.reduce((sum, view) => sum + view.data!.memoryBytes, 0)));
  setText($('#summary'), parts.join(', '));
}
setInterval(() => { $('#fps').textContent = drawnFrames ? `${drawnFrames} fps` : '– fps'; drawnFrames = 0; }, 1000);
(function watchScale() { matchMedia(`(resolution: ${devicePixelRatio}dppx)`).addEventListener('change', () => { scheduleDraw(true); watchScale(); }, { once: true }); })();

// Fetching: the view and a margin either side, as desktop REX fetches, so panning inside it draws without asking.
function wants(view: TrackView) {
  // Held under the engine's 2,000 rows a page, so a page can always hold the rows in view.
  const rowHeight = state.settings.rowHeight, visible = Math.min(1900, Math.ceil(view.scroll.clientHeight / rowHeight) + 1);
  const top = Math.max(0, Math.floor((view.scroll.scrollTop - readsTop(view)) / rowHeight));
  return { region: region(view.pane), top, bottom: top + visible, visible, width: bodyWidth(view.scroll) };
}
/** Whether what was asked for covers the view: its interval, its rows, and coverage fine enough for this zoom. */
function serves(request: Request | undefined, rows: number | undefined, want: ReturnType<typeof wants>) {
  if (!request || request.version !== state.version || !covers(request.locus, want.region)) return false;
  if (needsInserted(want.region) && !request.insertedBases) return false;
  if (marksWanted(want.region) && !request.insertionMarks) return false;
  if (request.coverageBin > Math.max(1, 2 * (want.region.end - want.region.start) / want.width)) return false;
  const last = request.rowFrom + request.pageRows;
  return request.rowFrom <= want.top && (want.bottom <= last || rows !== undefined && last >= rows);
}
function ensure(view: TrackView) {
  if (!view.element.isConnected || view.source.kind !== 'bam') return;
  const want = wants(view);
  // Zoomed out past where reads show, a read under way is for a view no longer shown, and stops.
  if (want.region.end - want.region.start > READ_SPAN_LIMIT) { if (view.pending) { view.stop?.abort(); view.stop = undefined; view.pending = undefined; } return; }
  if (serves(view.held, view.data?.rows, want) || serves(view.pending, undefined, want)) return;
  // A pinch, the wheel or the zoom's slider reads the view once it rests; a view whose read was stopped, once it moves.
  if (restingZooms.has(view.pane) || stoppedViews.get(view.pane) === regionKey(want.region)) return;
  // A request that failed is not made again at once, every frame, but after a pause or for somewhere else.
  if (view.failed && performance.now() - view.failed.at < 3000 && serves(view.failed.request, undefined, want)) return;
  attempt(() => fetchWindow(view, want));
}
async function fetchWindow(view: TrackView, want: ReturnType<typeof wants>) {
  const interval = fetchInterval(want.region, contigLength(want.region)), s = state.settings;
  // Coverage four bins a pixel, so zooming in within the window stays sharp.
  const width = Math.round(4 * want.width * (interval.end - interval.start) / (want.region.end - want.region.start));
  const pageRows = Math.min(2000, want.visible * 3 + 20);
  const request: Request = { locus: interval, rowFrom: Math.max(0, want.top - Math.floor((pageRows - want.visible) / 2)), pageRows,
    coverageBin: Math.max(1, Math.floor((interval.end - interval.start) / width)), version: state.version, seq: ++view.seq, insertedBases: needsInserted(want.region),
    insertionMarks: marksWanted(want.region) };
  // A newer read of the view replaces the one under way, which stops rather than running to its end beside it; one of
  // the same stretch, for other rows, is left to finish, as the engine keeps what it read for the next ask.
  const before = view.pending, older = view.stop;
  if (before && older && (regionKey(before.locus) !== regionKey(interval) || before.version !== request.version)) older.abort();
  const stop = view.stop = new AbortController();
  // One left to finish stops with this one, as Stop asks.
  if (older && !older.signal.aborted) stop.signal.addEventListener('abort', () => older.abort(), { once: true });
  view.pending = request; scheduleDraw();
  const started = performance.now();
  try {
    let data: RenderWindow;
    if (view.source.demo) data = syntheticWindow(interval, request.rowFrom, request.pageRows);
    else {
      const reply = await rpc<ArrayBuffer>('window', { ...sourceInput(view.source), ...interval, sortAt: sortLine(want.region), junctions: linesIn(want.region), epoch: state.epoch, pinned: state.pinned,
        junction: junctionContext(), lowQuality: s.lowQuality, insertionReads: s.insertionReads, insertionPercent: s.insertionPercent, allelePercent: s.allelePercent,
        rules: rules(), sourceID: view.source.id, pane: view.pane, rowFrom: request.rowFrom, rows: request.pageRows, width, pairs: s.pairs, unmapped: s.showsUnmappedMates,
        bases: s.bases, softClips: s.clips, clipBases: s.clips ? s.clipBases : 'band', insertedBases: request.insertedBases, insertionMarks: request.insertionMarks, profile: state.profile }, stop.signal);
      data = decodeWindow(reply.result, request.pageRows);
      if (data.profile) { download('rex-request.speedscope.json', JSON.stringify(data.profile), 'application/json'); state.profile = false; }
      log('detail', 'fetch', `${counted(data.count, 'read')} in ${Math.round(performance.now() - started)} ms`);
    }
    if (view.pending?.seq === request.seq) { view.pending = undefined; view.stop = undefined; }
    // An answer to an older request, or for settings since changed, or for a place the view has left, is not drawn.
    const now = wants(view);
    if (request.seq < view.adopted || request.version !== state.version || !covers(data.locus, now.region)
      || !serves(request, data.rows, now) && serves(view.held, view.data?.rows, now)) { scheduleDraw(); return; }
    view.data = data; view.held = request; view.adopted = request.seq; view.failed = undefined;
    scheduleDraw(true);
    if (state.fusionPending) attempt(checkFusionSupport);
  } catch (error) {
    if (view.pending?.seq === request.seq) { view.pending = undefined; view.stop = undefined; }
    if (unwanted(error)) { scheduleDraw(); return; }
    view.failed = { request, at: performance.now() }; setTimeout(() => scheduleDraw(), 3100);
    setText(view.element.querySelector('.track-stat'), error.message); throw error;
  }
}
let featuresFailedAt = -Infinity;
/** The tracks of every half asked for anew, as a track came, went or moved. */
const askTracksAgain = () => { for (const pane of paneViews.values()) pane.featuresAsked = pane.featureLocus = undefined; };
async function ensureFeatures(pane: PaneView) {
  const view = region(pane.pane);
  if (!state.tracks.length || view.end - view.start > TRACK_SPAN_LIMIT || covers(pane.featuresAsked, view)) return;
  if (performance.now() - featuresFailedAt < 3000) return;
  // With its margins no wider than the engine reads a track at once.
  const margined = fetchInterval(view, contigLength(view)), interval = { ...(margined.end - margined.start <= TRACK_SPAN_LIMIT ? margined : view) };
  pane.featuresAsked = interval;
  try {
    const items: (DrawnVariant[] | TableFeature[])[] = [];
    for (const track of state.tracks) {
      const { result } = await rpc<DrawnVariant[] | TableFeature[]>('track', { path: track.path, ...interval, ...(track.layout ? { layout: track.layout } : {}) });
      for (const item of result) if ('structural' in item) item.file = track.path;
      items.push(result);
    }
    if (pane.featuresAsked === interval) { pane.trackItems = items; pane.featureLocus = interval; scheduleDraw(true); }
  } catch (error) { if (pane.featuresAsked === interval) pane.featuresAsked = undefined; featuresFailedAt = performance.now(); setTimeout(() => scheduleDraw(), 3100); }
}

// Tracks below the genes: a VCF's variants, or a table's features, each clicked for a card.
const isVariantTrack = (track: TrackSpec) => track.kind === 'variants' || /\.(vcf|vcf\.gz|bcf)$/i.test(track.path.split('?')[0]);
const trackName = (track: TrackSpec) => track.name || track.path.split('?')[0].split('/').pop() || 'Track';
function trackHit(pane: string, index: number, event: MouseEvent): VariantHit | FeatureHit | null {
  const view = paneViews.get(pane), canvas = view?.featureCanvases[index], hits = view?.trackHits?.[index];
  if (!canvas || !hits) return null;
  const box = canvas.getBoundingClientRect(), x = event.clientX - box.left, y = event.clientY - box.top;
  // The last drawn is on top where lanes are shared.
  for (let at = hits.length - 1; at >= 0; at--) { const hit = hits[at]; if (x >= hit.x0 && x <= hit.x1 && y >= hit.y0 && y <= hit.y1) return hit; }
  return null;
}
const structuralOf = (variant: DrawnVariant) => variant.structural === null ? undefined : state.variantFiles.find(file => file.path === variant.file)?.variants[variant.structural];
/** A click selects a variant or feature and says what it is in a card beside it, moving nothing. */
async function clickTrack(pane: string, index: number, event: MouseEvent) {
  if (suppressClick) return;
  const hit = trackHit(pane, index, event), above = (event.currentTarget as HTMLElement).getBoundingClientRect().top;
  if (!hit) { closeCard(); return; }
  if ('variant' in hit) {
    const variant = hit.variant, structural = structuralOf(variant);
    state.selectedVariant = variant.id; if (structural) state.activeVariant = structural; scheduleDraw(true);
    const card = openCard(event.clientX, above, variantCard(variant, structural));
    card.onclick = click => {
      const action = (click.target as HTMLElement).closest<HTMLElement>('[data-variant-action]')?.dataset.variantAction;
      if (action === 'open') { closeCard(); openVariant(variant); }
      if (action === 'panel') { closeCard(); showVariantInPanel(variant); }
      if (action === 'copy') copyToClipboard(() => variantSummary(variant));
    };
    return;
  }
  const feature = hit.feature, track = state.tracks[index];
  state.selectedFeature = { track: index, row: feature.row }; scheduleDraw(true);
  const place = feature.point ? `${region(pane).contig}:${shown(feature.start)}` : `${region(pane).contig}:${shown(feature.start)}-${shown(feature.end - 1)}`;
  const heading = track.labelHeading && feature.label ? `${track.labelHeading} ${feature.label}` : feature.label;
  const card = openCard(event.clientX, above, featureCard(place, [heading, trackName(track)].filter(Boolean).join(' · '), null, feature.point));
  const row = (await rpc<[string, string][]>('feature-row', { path: track.path, row: feature.row })).result;
  if (!card.isConnected) return;
  card.innerHTML = featureCard(place, [heading, trackName(track)].filter(Boolean).join(' · '), row, feature.point);
  card.onclick = click => {
    const action = (click.target as HTMLElement).closest<HTMLElement>('[data-feature-action]')?.dataset.featureAction;
    if (action === 'pin') { closeCard(); pinEnds(region(pane).contig, feature); }
    if (action === 'panel') { closeCard(); showPanel('tracks', true); }
    if (action === 'copy') copyToClipboard(() => row.map(([, value]) => value).join('\t'));
  };
}
/** What clicking a feature says: its place and its row, column by column. */
function featureCard(place: string, about: string, row: [string, string][] | null, point: boolean) {
  return `<div class="variant-card"><div class="variant-head"><strong>${escape(place)}</strong></div><small class="dim">${escape(about)}</small>`
    + `<div class="feature-fields">${row ? row.map(([heading, value]) => field(heading, value)).join('') : '<p class="muted">Reading the row…</p>'}</div>`
    + `<hr><div class="button-row"><button class="small" data-feature-action="pin" title="A line down every track at its ${point ? 'place' : 'start and end'}">${point ? 'Pin a Line Here' : 'Pin Its Ends'}</button><button class="small" data-feature-action="panel">Show in Tracks</button><button class="small" data-feature-action="copy">Copy the row</button></div></div>`;
}
function pinEnds(contig: string, feature: TableFeature) {
  state.markers = [{ contig, position: feature.start }, ...(feature.point ? [] : [{ contig, position: feature.end }])];
  resortAtLine();
}
/** A track's own menu: what its card offers for the variant or feature under the pointer. */
function featureMenu(pane: string, index: number, event: MouseEvent): MenuItem[] {
  const hit = trackHit(pane, index, event), items: MenuItem[] = [];
  if (!hit) return items;
  if ('variant' in hit) {
    const variant = hit.variant;
    if (variant.structural !== null) items.push({ label: 'Open', run: () => openVariant(variant) }, { label: 'Show in SVs', run: () => showVariantInPanel(variant) });
    items.push({ label: 'Copy the Variant', run: () => copyToClipboard(() => variantSummary(variant)) });
  } else {
    const feature = hit.feature, contig = region(pane).contig;
    items.push({ label: feature.point ? 'Pin a Line Here' : 'Pin Its Ends', run: () => pinEnds(contig, feature) }, { label: 'Show in Tracks', run: () => showPanel('tracks', true) },
      { label: 'Copy the Row', run: () => copyToClipboard(async () => (await rpc<[string, string][]>('feature-row', { path: state.tracks[index].path, row: feature.row })).result.map(([, value]) => value).join('\t')) });
  }
  items.push('separator');
  return items;
}
/** A contig as the BAM names it, with or without chr in front. */
function viewContig(name: string) {
  const names = new Set(state.sources.find(s => s.kind === 'bam')?.meta.contigs.map(contig => contig.name) ?? []), bare = name.replace(/^chr/, '');
  return [name, bare, 'chr' + bare, ...(['M', 'MT'].includes(bare) ? ['chrM', 'MT', 'M'] : [])].find(candidate => names.has(candidate)) ?? name;
}
const around = (edge: number, contig: string, span: number): Locus => ({ contig, start: Math.max(0, edge - span / 2), end: edge + span / 2 });
const showVariantInPanel = (variant: DrawnVariant) => { state.selectedVariant = variant.id; const structural = structuralOf(variant); if (structural) state.activeVariant = structural; showPanel('structural', true); };
function openVariant(variant: DrawnVariant) {
  state.selectedVariant = variant.id;
  const structural = structuralOf(variant); if (structural) showStructuralVariant(structural);
}
/**
 * As the desktop opens a structural variant: a line at each junction, both ends in one view when they are near enough
 * to share one, else the first on the left and the other across the split.
 */
function showStructuralVariant(variant: StructuralVariant) {
  state.activeVariant = variant; state.version++;
  const first = viewContig(variant.start.contig);
  if (!variant.end) {
    state.markers = [{ contig: first, position: variant.start.edge }]; state.compare = null;
    jump(around(variant.start.edge, first, 1200));
  } else {
    const second = viewContig(variant.end.contig);
    state.markers = [{ contig: first, position: variant.start.edge }, { contig: second, position: variant.end.edge }];
    if (variant.end.contig === variant.start.contig && Math.abs(variant.end.edge - variant.start.edge) <= 5000) {
      state.compare = null;
      jump({ contig: first, start: Math.max(0, Math.min(variant.start.edge, variant.end.edge) - 300), end: Math.max(variant.start.edge, variant.end.edge) + 300 });
    } else {
      jump(around(variant.start.edge, first, 1200));
      const other = around(variant.end.edge, second, 1200); state.compare = clampLocus(other, contigLength(other));
    }
  }
  log('info', 'variants', 'showing one');
  layout(); renderPanel();
}
/**
 * The opened SV for grouping by junction evidence: how near a junction a clip still counts as at it, widened by its
 * homology and confidence window, and each end's other end, so a pair counts as discordant only with its mate there.
 */
function junctionContext() {
  const variant = state.activeVariant; if (!variant) return undefined;
  const window = Math.max(0, ...(variant.fields.find(([key]) => key === 'CIPOS')?.[1] ?? '').split(',').map(Number).filter(Number.isFinite).map(Math.abs));
  return { tolerance: 3 + Math.max(variant.homology.length, window),
    partners: variant.end ? [[variant.start.edge, viewContig(variant.end.contig), variant.end.edge], [variant.end.edge, viewContig(variant.start.contig), variant.start.edge]] : [] };
}

// Genes: every gene in view with the view's margin, as the desktop's gene track, and a card for the one clicked.
const geneBuild = () => state.sources.find(s => s.kind === 'bam')?.meta.build ?? 38;
const geneOptions = () => ({ build: geneBuild(), ...(state.settings.geneDirectory ? { directory: state.settings.geneDirectory } : {}) });
async function ensureGenes(pane: PaneView) {
  const bam = state.sources.find(s => s.kind === 'bam') ?? state.sources[0]; if (!bam || bam.demo) return;
  const view = region(pane.pane), narrow = view.end - view.start <= 2_000;
  // Codons come with a narrow window, so zooming in to letters from a wide one asks again.
  const asked = pane.genesAsked;
  if (asked && covers(asked, view) && !(narrow && asked.end - asked.start > 12_000)) return;
  const interval = fetchInterval(view, contigLength(view));
  pane.genesAsked = interval;
  try {
    const { result } = await rpc<GenesInView>('genes', { ...geneOptions(), ...interval, vdj: !!state.settings.expandVdj });
    if (pane.genesAsked !== interval) return;
    pane.genes = { ...result, locus: interval }; pane.genesProblem = undefined;
    // The Coverage panel's exon card is of the gene in view, once its exons are in.
    if (pane.pane === 'main' && state.panel === 'coverage' && !$('#inspector').hidden) requestAnimationFrame(() => { measureExons(); renderPanel(); });
    // The exons load in the background; ask again for them once they are in.
    if (result.loading) setTimeout(() => { if (pane.genesAsked === interval) { pane.genesAsked = undefined; scheduleDraw(); } }, 1000);
    scheduleDraw(true);
  } catch (error) { if (pane.genesAsked === interval) { pane.genesProblem = error.message; scheduleDraw(true); } }
}
function resetGenes() { for (const pane of paneViews.values()) { pane.genesAsked = undefined; pane.genesProblem = undefined; } keptGenes.clear(); scheduleDraw(true); }
/** A gene's own place, on this BAM's spelling of its contig, with 2 kb either side as the desktop goes to a gene. */
function geneLocus(gene: GeneInfo): Locus {
  const contigs = state.sources.find(s => s.kind === 'bam')?.meta.contigs ?? [], bare = gene.contig.replace(/^chr/, '');
  const contig = contigs.find(c => c.name === gene.contig)?.name ?? contigs.find(c => c.name.replace(/^chr/, '') === bare || (['M', 'MT'].includes(bare) && ['chrM', 'MT', 'M'].includes(c.name)))?.name ?? gene.contig;
  return { contig, start: Math.max(0, gene.start - 1 - 2000), end: gene.end + 2000 };
}
function geneUnder(pane: string, event: MouseEvent) {
  const view = paneViews.get(pane), box = view?.genesCanvas.getBoundingClientRect();
  if (!view?.genes || !box) return null;
  const index = geneAt(view.geneHits ?? [], event.clientX - box.left, event.clientY - box.top);
  return index === null || !view.shownGenes ? null : { line: view.shownGenes[index], position: (cursorPositionAt(region(pane), event.clientX - box.left, box.width, columnsFor(pane)) ?? region(pane).start) + 1 };
}
async function showGeneCard(pane: string, event: MouseEvent) {
  if (suppressClick) return;
  const hit = geneUnder(pane, event); if (!hit) { closeCard(); return; }
  const { line, position } = hit, contig = region(pane).contig, build = geneBuild();
  const card = openCard(event.clientX, (event.currentTarget as HTMLElement).getBoundingClientRect().top, geneCard(line, contig, position, build, null));
  card.onclick = click => {
    const action = (click.target as HTMLElement).closest<HTMLElement>('[data-gene-action]')?.dataset.geneAction;
    if (action === 'whole') { closeCard(); jump(geneLocus(line.gene), pane); }
    if (action === 'copy') copyToClipboard(() => [line.gene.name, `${contig}:${shownNumber(line.gene.start - 1)}-${shownNumber(line.gene.end - 1)}`, line.gene.id, line.transcript?.name ?? '', line.transcript?.refSeq ?? ''].filter(Boolean).join(' '));
  };
  if (!line.transcript || line.gene.imgt) return;
  // The first BAM's reads in this half, for the codons they carry.
  const bam = state.sources.find(source => source.kind === 'bam' && !source.demo);
  const { result } = await rpc<GenePlaceInfo>('gene-card', { ...geneOptions(), gene: line.gene.id, transcript: line.transcript.name, contig, position,
    ...(bam ? { sourceID: bam.id, pane, lowQuality: state.settings.lowQuality } : {}) });
  if (card.isConnected && card.dataset.for === String(cardSerial)) card.innerHTML = geneCard(line, contig, position, build, result);
}
function geneMenu(pane: string, event: MouseEvent) {
  const hit = geneUnder(pane, event), items: MenuItem[] = [];
  if (hit) {
    items.push({ label: 'Show the Whole Gene', run: () => jump(geneLocus(hit.line.gene), pane) });
    items.push({ label: `Copy ${hit.line.gene.name}`, run: () => copyToClipboard(() => hit.line.gene.name) });
  }
  if (paneViews.get(pane)?.genes?.vdj) {
    if (items.length) items.push('separator');
    items.push({ label: 'Expand VDJ Genes', checked: !!state.settings.expandVdj, run: () => { state.settings.expandVdj = !state.settings.expandVdj; saveSettings(); resetGenes(); } });
  }
  const view = region(pane), body = paneViews.get(pane)!.genesCanvas.parentElement!, box = body.getBoundingClientRect();
  const position = cursorPositionAt(view, event.clientX - box.left, box.width, columnsFor(pane)), near = markerNear(pane, event.clientX - box.left, box.width);
  // Ensembl's first and last bases, counted from one: lines before the first and after the last, as the desktop pins them.
  if (hit) items.splice(2, 0, { label: 'Pin Its Ends', run: () => { state.markers = [{ contig: view.contig, position: hit.line.gene.start - 1 }, { contig: view.contig, position: hit.line.gene.end }]; resortAtLine(); } });
  if (items.length) items.push('separator');
  if (position !== null) items.push(near ? { label: 'Remove This Line', run: () => removeMarker(near.contig, near.position) } : { label: 'Pin a Line Here', run: () => pinMarker(pane, position) });
  openMenu(event.clientX, event.clientY, items);
}

// Lines pinned on a base: drawn down every track of their half, the ruler naming them; sorting by base and grouping by
// junction go by them.
const linesIn = (view: Locus) => state.markers.filter(marker => marker.contig === view.contig && view.start <= marker.position && marker.position < view.end).map(marker => marker.position);
const sortLine = (view: Locus) => linesIn(view)[0] ?? view.start + Math.floor((view.end - view.start) / 2);
function pinMarker(pane: string, position: number, resorting = true) {
  const view = region(pane);
  state.markers = state.markers.filter(marker => !(marker.contig === view.contig && view.start <= marker.position && marker.position <= view.end));
  state.markers.push({ contig: view.contig, position });
  log('info', 'marker', 'a line pinned');
  if (resorting) resortAtLine(); else scheduleDraw(true);
}
function removeMarker(contig: string, position: number) {
  state.markers = state.markers.filter(marker => !(marker.contig === contig && marker.position === position));
  log('info', 'marker', 'a line removed');
  resortAtLine();
}
/** The line within three pixels of a point across, if any. */
function markerNear(pane: string, x: number, width: number) {
  const view = region(pane), sc = new Scale(view, width, columnsFor(pane));
  return state.markers.find(marker => marker.contig === view.contig && Math.abs((sc.x(marker.position) + sc.right(marker.position)) / 2 - x) <= Math.max(3, sc.cell / 2)) ?? null;
}
/** Rows built again where they are, as choosing the same sort again does. */
function resort() { state.epoch++; state.version++; log('info', 'sort', `rows sorted again by ${state.settings.sortKey}`); scheduleDraw(true); }
/**
 * View, Reload, as the desktop's: both halves read again through readers opened afresh, for when the view is stuck, as on a
 * fetch that never came back or a reader left in a bad way. What was read already is read again.
 */
async function reloadView() {
  const bams = state.sources.filter(source => source.kind === 'bam' && !source.demo && source.path);
  if (!bams.length) return;
  // A read stuck under way stops first, so the readers close without waiting behind it.
  for (const view of trackViews.values()) view.stop?.abort();
  for (const source of bams) await rpc('close', { ...sourceInput(source), sourceID: source.id });
  for (const view of trackViews.values()) { view.stop?.abort(); view.stop = undefined; view.held = undefined; view.pending = undefined; view.failed = undefined; }
  stoppedViews.clear();
  // The Coverage panel's numbers are of the files as they were read before.
  state.coverage = {}; Object.assign(coverageData, { key: '', exonsKey: '', exons: null });
  if (state.panel === 'coverage' && !$('#inspector').hidden) panelOpened('coverage');
  state.version++; log('info', 'fetch', 'reloaded by hand'); scheduleDraw(true);
}
/** A line moved or taken away puts rows sorted or grouped at it in order again. */
function resortAtLine() {
  const s = state.settings;
  if (s.sortKey === 'Base at the line' || s.sortKey === 'Junction evidence' || s.groupBy === 'Junction evidence') resort(); else scheduleDraw(true);
}
function sortByBase(pane: string, position: number) {
  pinMarker(pane, position, false);
  if (state.settings.sortKey === 'Base at the line') resort(); else setting('sortKey', 'Base at the line');
}
/** Each line of a half down every track but the centre row's, boxing its base when it is wide enough; the ruler labels it. */
function drawMarkers(pane: PaneView) {
  const view = region(pane.pane), span = view.end - view.start;
  for (const old of pane.element.querySelectorAll('.marker-line')) old.remove();
  const lines = state.markers.filter(marker => marker.contig === view.contig && view.start <= marker.position && marker.position < view.end);
  if (!lines.length) return;
  for (const body of pane.element.querySelectorAll<HTMLElement>('.track-body')) {
    if (body.closest('.centre-row')) continue;
    const sc = new Scale(view, body.clientWidth, columnsFor(pane.pane)), wide = sc.cell >= 4, labelled = !!body.closest('.ruler-row'), faint = !!body.closest('.reads-track');
    for (const marker of lines) {
      const line = document.createElement('div');
      line.className = `marker-line${wide ? ' boxed' : ''}${faint ? ' faint' : ''}${labelled ? ' labelled' : ''}`;
      line.style.left = `${sc.x(marker.position)}px`; line.style.width = `${sc.right(marker.position) - sc.x(marker.position)}px`;
      if (labelled) line.innerHTML = `<span class="marker-label">${shown(marker.position)}</span>`;
      body.append(line);
    }
  }
}
/** A track's own menu: a read's, a depth to copy, and a line to pin or take away, as the desktop's right click offers. */
function trackMenu(pane: string, body: HTMLElement, event: MouseEvent) {
  const view = region(pane), box = body.getBoundingClientRect(), position = cursorPositionAt(view, event.clientX - box.left, box.width, columnsFor(pane));
  if (position === null) return;
  const items: MenuItem[] = [], track = body.closest('.track');
  const readView = [...trackViews.values()].find(candidate => candidate.pane === pane && candidate.element === track);
  // Lines come and go from right-click menus only, as on the desktop since v0.3.7.
  const near = markerNear(pane, event.clientX - box.left, box.width);
  const line: MenuItem = near ? { label: 'Remove This Line', tip: 'Takes the line off every track', run: () => removeMarker(near.contig, near.position) }
    : { label: 'Pin a Line Here', tip: 'A line down every track, on this base', run: () => pinMarker(pane, position) };
  const sort: MenuItem = { label: 'Sort by Base Here', tip: 'Pins a line on this base and puts the reads that differ from the reference there on top',
    run: () => sortByBase(pane, position) };
  // What the base offers heads the reads' menu, on a read or between them: it is what the menu is opened for most.
  if (readView) items.push(sort, line, 'separator');
  if (readView?.data) {
    const index = pointerRead(readView, event);
    if (index >= 0) {
      const c = readView.data.columns;
      const descriptor = { source: readView.source, ...recordAt(readView.data, index) }, key = selectionKey(descriptor);
      items.push({ label: 'Show in Read Pane', run: () => attempt(() => inspectDescriptor(descriptor, false)) });
      items.push({ label: state.selected.has(key) ? 'Remove from Selection' : 'Add to Selection', run: () => {
        state.selected.has(key) ? state.selected.delete(key) : state.selected.set(key, descriptor); renderPanel(); updateChrome(); scheduleDraw(true);
      } });
      if (c.flag[index] & 1 && !(c.flag[index] & 8) && c.mateChromosome[index] !== 0) {
        items.push('separator');
        items.push({ label: 'Go to Mate', run: () => attempt(async () => { await inspectDescriptor(descriptor, false); await goMate(false); }) });
        items.push({ label: 'Open Mate Beside', run: () => attempt(async () => { await inspectDescriptor(descriptor, false); await goMate(true); }) });
      }
      const insertion = nearestInsertion(readView.data, index, event.clientX - box.left, region(pane), box.width, columnsFor(pane));
      if (insertion && region(pane).end - region(pane).start <= INSERTION_SPAN_LIMIT) {
        const open = columnsFor(pane).some(column => column.position === insertion.site);
        items.push({ label: open ? 'Collapse Insertion' : `Expand ${insertion.length} bp Insertion`, run: () => toggleInsertion(pane, insertion.site, open ? undefined : Math.min(30, insertion.length)) });
      }
      items.push('separator');
      items.push({ label: 'Select Bases', disabled: state.settings.bases === 'none' || readView.source.demo, run: () => startPicking(readView, descriptor) });
      items.push('separator');
    }
  }
  const coverageView = [...trackViews.values()].find(candidate => candidate.pane === pane && candidate.coverage.closest('.track') === track);
  if (coverageView?.data) {
    const data = coverageView.data, at = Math.floor((position - data.locus.start) / data.coverageBin);
    if (at >= 0 && at < data.coverage.length) {
      const place = `${view.contig}:${shown(position)}`, depth = data.coverage[at];
      items.push({ label: `Copy Depth at ${place}`, run: () => copyToClipboard(() => `${place}\t${depth}`) }, 'separator');
    }
  }
  const featureTrack = track?.closest('.feature-track') as HTMLElement | null;
  if (featureTrack) items.push(...featureMenu(pane, Number(featureTrack.dataset.track), event));
  // The ruler offers the line alone, as the desktop's does; the coverage both.
  if (!readView) { items.push(line); if (!featureTrack && !body.closest('.ruler-row') && state.sources.length) items.push(sort); }
  openMenu(event.clientX, event.clientY, items);
}

/** A command drag across the reads adds every read it crosses to the selection, as on the desktop. */
function attachSweep(view: TrackView) {
  const body = view.element.querySelector<HTMLElement>('.track-body')!;
  let sweep: { x: number; y: number; band?: HTMLElement } | null = null;
  body.addEventListener('pointerdown', event => { if (event.button === 0 && (event.metaKey || event.ctrlKey)) sweep = { x: event.clientX, y: event.clientY }; });
  body.addEventListener('pointermove', event => {
    if (sweep && !sweep.band && !(event.buttons & 1)) sweep = null;
    if (!sweep || Math.abs(event.clientX - sweep.x) + Math.abs(event.clientY - sweep.y) <= 2) return;
    const box = body.getBoundingClientRect();
    // The pointer is held once it is dragged and not from its press: Chrome gives the click of one held to its holder, and
    // the read under a command click never had it.
    if (!sweep.band) { body.setPointerCapture(event.pointerId); sweep.band = document.createElement('div'); sweep.band.className = 'sweep-rect'; body.append(sweep.band); }
    Object.assign(sweep.band.style, { left: Math.min(sweep.x, event.clientX) - box.left + 'px', top: Math.min(sweep.y, event.clientY) - box.top + 'px', width: Math.abs(event.clientX - sweep.x) + 'px', height: Math.abs(event.clientY - sweep.y) + 'px' });
  });
  body.addEventListener('pointerup', event => {
    const done = sweep; sweep = null; if (!done?.band) return;
    done.band.remove(); suppressClick = true; setTimeout(() => suppressClick = false, 0);
    if (!view.data) return;
    const box = body.getBoundingClientRect(), shown = region(view.pane), rowHeight = state.settings.rowHeight, c = view.data.columns;
    const columns = columnsFor(view.pane), from = cursorPositionAt(shown, Math.min(done.x, event.clientX) - box.left, box.width, columns)!, to = cursorPositionAt(shown, Math.max(done.x, event.clientX) - box.left, box.width, columns)!;
    const rowOf = (y: number) => Math.floor((y - box.top + view.scroll.scrollTop - readsTop(view)) / rowHeight);
    const first = rowOf(Math.min(done.y, event.clientY)), last = rowOf(Math.max(done.y, event.clientY));
    let added = 0;
    for (let i = 0; i < c.start.length; i++) {
      if (c.row[i] < first || c.row[i] > last || c.end[i] <= from || c.start[i] > to) continue;
      const read = { source: view.source, ...recordAt(view.data, i) }, key = selectionKey(read);
      if (!state.selected.has(key)) { state.selected.set(key, read); added++; }
    }
    log('info', 'select', `${counted(added, 'read')} added to the selection`); updateChrome(); renderPanel(); scheduleDraw(true);
  });
}

// Select Bases: a drag across a read lifts its bases into a strip that goes wherever it is dragged, sitting on the bases of
// the track it is let go over, and on the reference compared with it, as the desktop's BaseStrip.
interface Picking { view: TrackView; read: ReadDescriptor; from?: number; to?: number }
let picking: Picking | null = null;
/** Bases lifted into a strip still open, marked faintly on their read until it closes. */
const lifted: { source: string; read: ReadDescriptor; from: number; to: number; strip: HTMLElement }[] = [];
function startPicking(view: TrackView, read: ReadDescriptor) {
  picking = { view, read };
  document.body.classList.add('picking'); scheduleDraw(true);
  log('info', 'bases', 'Drag across the read to lift its bases; Escape stops');
}
function stopPicking() { picking = null; document.body.classList.remove('picking'); scheduleDraw(true); }
function attachPicking(view: TrackView) {
  const body = view.element.querySelector<HTMLElement>('.track-body')!;
  const at = (event: PointerEvent) => { const box = body.getBoundingClientRect(); return cursorPositionAt(region(view.pane), event.clientX - box.left, box.width, columnsFor(view.pane)); };
  // Before the drag that pans, so a pick does not move the view.
  body.addEventListener('pointerdown', event => {
    if (!picking || picking.view !== view || event.button) return;
    event.stopImmediatePropagation(); event.preventDefault();
    const position = at(event); if (position === null) return;
    picking.from = picking.to = position; body.setPointerCapture(event.pointerId); scheduleDraw(true);
  });
  body.addEventListener('pointermove', event => {
    if (!picking || picking.view !== view || picking.from === undefined || !(event.buttons & 1)) return;
    event.stopImmediatePropagation();
    const position = at(event); if (position !== null && position !== picking.to) { picking.to = position; scheduleDraw(true); }
  });
  body.addEventListener('pointerup', event => {
    if (!picking || picking.view !== view || picking.from === undefined) return;
    event.stopImmediatePropagation(); suppressClick = true; setTimeout(() => suppressClick = false, 0);
    const pick = picking; stopPicking();
    attempt(() => liftBases(pick));
  });
}
/** The read's bases between two places, as it is drawn: soft clips too when they show, and what is inserted between. */
function pickedBases(data: RenderWindow, index: number, from: number, to: number, sequence: string) {
  const c = data.columns, low = Math.min(from, to), high = Math.max(from, to);
  let first: { query: number; position: number } | null = null, last = -1;
  for (let s = c.segmentOffsets[index]; s < c.segmentOffsets[index + 1]; s++) {
    const operation = c.segmentOperation[s];
    if (!(isAligned(operation) || operation === operations.S && state.settings.clips) || c.segmentEnd[s] <= c.segmentStart[s]) continue;
    const a = Math.max(low, c.segmentStart[s]), b = Math.min(high + 1, c.segmentEnd[s]); if (a >= b) continue;
    if (!first) first = { query: c.segmentQuery[s] + a - c.segmentStart[s], position: a };
    last = c.segmentQuery[s] + b - 1 - c.segmentStart[s];
  }
  return first && last >= first.query ? { bases: sequence.slice(first.query, last + 1).toUpperCase(), start: first.position } : null;
}
async function liftBases(pick: Picking) {
  const data = pick.view.data; if (!data || pick.from === undefined || pick.to === undefined) return;
  const index = indexOfRecord(data, pick.read); if (index < 0) return;
  const c = data.columns, read = (await rpc<ReadDetail>('read', readInput(pick.view.source, pick.read))).result;
  const picked = pickedBases(data, index, pick.from, pick.to, read.sequence ?? ''); if (!picked?.bases) return;
  const body = pick.view.canvas.getBoundingClientRect(), sc = new Scale(region(pick.view.pane), body.width, columnsFor(pick.view.pane));
  const top = body.top + c.row[index] * state.settings.rowHeight + readsTop(pick.view) - pick.view.scroll.scrollTop - 3;
  const strip = openStrip(picked.bases, sc.cell, body.left + sc.x(picked.start) - STRIP_LEAD, top - STRIP_HEIGHT + 2);
  lifted.push({ source: pick.view.source.id, read: pick.read, from: Math.min(pick.from, pick.to), to: Math.max(pick.from, pick.to), strip });
  scheduleDraw(true);
}
/** The read being picked from, outlined, the bases picked in cells with their count; and those already lifted, faintly. */
function drawPicks(view: TrackView, data: RenderWindow, shown: Locus, width: number, columns: InsertionColumn[]) {
  const marks = lifted.filter(mark => mark.source === view.source.id && mark.strip.isConnected);
  if (!marks.length && (!picking || picking.view !== view)) return;
  const ctx = view.canvas.getContext('2d')!, c = data.columns, palette = theme(state.settings), sc = new Scale(shown, width, columns), scale = sc.cell;
  const rowHeight = state.settings.rowHeight, bar = Math.max(2, rowHeight - 3), inset = readsTop(view), top = (i: number) => Math.round(c.row[i] * rowHeight + inset - view.scroll.scrollTop);
  const cells = (i: number, from: number, to: number, strong: boolean) => {
    ctx.beginPath();
    for (let s = c.segmentOffsets[i]; s < c.segmentOffsets[i + 1]; s++) {
      const operation = c.segmentOperation[s];
      if (!(isAligned(operation) || operation === operations.S && state.settings.clips)) continue;
      const a = Math.max(from, c.segmentStart[s]), b = Math.min(to + 1, c.segmentEnd[s]); if (a >= b) continue;
      if (scale >= 4) for (let p = a; p < b; p++) ctx.rect(sc.x(p) + 0.5, top(i) - 1, sc.right(p) - sc.x(p) - 1, bar + 2);
      else ctx.rect(sc.x(a), top(i) - 1, sc.right(b - 1) - sc.x(a), bar + 2);
    }
    ctx.globalAlpha = strong ? 0.32 : 0.16; ctx.fillStyle = palette.selection; ctx.fill();
    ctx.globalAlpha = strong ? 1 : 0.6; ctx.strokeStyle = palette.selection; ctx.lineWidth = 1; ctx.stroke(); ctx.globalAlpha = 1;
  };
  for (const mark of marks) { const i = indexOfRecord(data, mark.read); if (i >= 0) cells(i, mark.from, mark.to, false); }
  if (!picking || picking.view !== view) return;
  const i = indexOfRecord(data, picking.read); if (i < 0) return;
  const from = state.settings.clips ? c.drawnFrom[i] : c.start[i], to = state.settings.clips ? c.drawnTo[i] : c.end[i];
  ctx.setLineDash([3, 2]); ctx.strokeStyle = palette.selection; ctx.lineWidth = 1;
  ctx.strokeRect(sc.x(from) - 1.5, top(i) - 1.5, sc.right(to - 1) - sc.x(from) + 3, bar + 3); ctx.setLineDash([]);
  if (picking.from === undefined || picking.to === undefined) return;
  const low = Math.max(from, Math.min(picking.from, picking.to)), high = Math.min(to - 1, Math.max(picking.from, picking.to)); if (low > high) return;
  cells(i, low, high, true);
  const count = `${high - low + 1} bp`, x = (picking.to >= picking.from ? sc.right(high) + 3 : sc.x(low) - 11 - ctx.measureText(count).width);
  ctx.font = `600 10px ${fonts.mono}`; const w = ctx.measureText(count).width + 8, y = top(i) < 18 ? top(i) + bar + 3 : top(i) - 17;
  ctx.fillStyle = palette.chipFill; ctx.strokeStyle = palette.chipEdge; ctx.beginPath(); ctx.roundRect(x, y, w, 14, 3); ctx.fill(); ctx.stroke();
  ctx.fillStyle = palette.chipText; ctx.textBaseline = 'middle'; ctx.fillText(count, x + 4, y + 7.5);
}
const STRIP_LEAD = 7, STRIP_TAIL = 54, STRIP_HEIGHT = 18;
/** A strip of bases floating over the window: a grip, the bases at a cell each, and a tab with their count and a close mark. */
function openStrip(bases: string, cell: number, left: number, top: number) {
  const strip = document.createElement('div'); strip.className = 'base-strip';
  strip.title = `${bases.length} bases from a read. Drag it onto a track to line it up, onto the reference to compare. Right-click to reverse complement, copy or close.`;
  strip.innerHTML = '<span class="strip-grip"></span><canvas class="strip-cells"></canvas><span class="strip-tab"><b></b><button class="strip-close" aria-label="Close">×</button></span>';
  Object.assign(strip.dataset, { bases, cell: String(cell) });
  strip.style.left = `${left}px`; strip.style.top = `${top}px`;
  document.body.append(strip);
  let grab: { x: number; y: number; left: number; top: number } | null = null;
  strip.addEventListener('pointerdown', event => {
    if ((event.target as HTMLElement).closest('.strip-close') || event.button) return;
    grab = { x: event.clientX, y: event.clientY, left: strip.offsetLeft, top: strip.offsetTop }; strip.setPointerCapture(event.pointerId);
    strip.classList.add('moving');
  });
  strip.addEventListener('pointermove', event => { if (grab) { strip.style.left = `${grab.left + event.clientX - grab.x}px`; strip.style.top = `${grab.top + event.clientY - grab.y}px`; } });
  strip.addEventListener('pointerup', () => { if (grab) { grab = null; strip.classList.remove('moving'); placeStrip(strip); } });
  strip.addEventListener('pointercancel', () => { grab = null; strip.classList.remove('moving'); });
  strip.querySelector<HTMLElement>('.strip-close')!.onclick = () => closeStrip(strip);
  strip.addEventListener('contextmenu', event => {
    event.preventDefault();
    openMenu(event.clientX, event.clientY, [
      { label: 'Reverse Complement', run: () => { strip.dataset.bases = reverseComplement(strip.dataset.bases!); placeStrip(strip); } },
      { label: 'Copy Bases', run: () => copyToClipboard(() => strip.dataset.bases!) }, 'separator',
      { label: 'Close', run: () => closeStrip(strip) }]);
  });
  placeStrip(strip);
  return strip;
}
function closeStrip(strip: HTMLElement) { strip.remove(); scheduleDraw(true); }
/**
 * Lays a strip on the bases of the track under its first cell, at that track's scale. On the reference, or just above
 * it, it sits on the reads' side of the reference's edge, base over base, and is compared with it.
 */
function placeStrip(strip: HTMLElement) {
  const bases = strip.dataset.bases!, box = strip.getBoundingClientRect(), probe = { x: box.left + STRIP_LEAD + Number(strip.dataset.cell) / 2, y: box.top + STRIP_HEIGHT / 2 };
  let reference: string | null = null;
  const references = [...document.querySelectorAll<HTMLElement>('.reference-track .track-body')];
  const seat = references.find(body => { const area = body.getBoundingClientRect(); return probe.x >= area.left && probe.x <= area.right && probe.y >= area.top - STRIP_HEIGHT - 8 && probe.y <= area.bottom; });
  strip.style.visibility = 'hidden';
  const under = seat ?? document.elementFromPoint(probe.x, probe.y)?.closest<HTMLElement>('.track-body');
  strip.style.visibility = '';
  const pane = under?.closest<HTMLElement>('.pane')?.dataset.pane;
  if (under && pane) {
    const view = region(pane), area = under.getBoundingClientRect(), sc = new Scale(view, area.width, columnsFor(pane));
    // The base boundary nearest the first cell's left edge.
    const position = sc.position(probe.x - Number(strip.dataset.cell) / 2 - area.left + sc.cell / 2);
    strip.dataset.cell = String(sc.cell);
    strip.style.left = `${area.left + sc.x(position) - STRIP_LEAD}px`;
    const top = seat ? area.top - STRIP_HEIGHT - 1 : box.top, track = trackKey(under);
    if (track) laidStrips.set(strip, { pane, track, locus: formatLocus(view), position, y: top + STRIP_HEIGHT / 2 - area.top }); else laidStrips.delete(strip);
    if (seat) {
      strip.style.top = `${top}px`;
      const held = [...trackViews.values()].map(candidate => candidate.data).find(data => data?.referenceLength && data.locus.contig === view.contig && data.locus.start <= position && position + bases.length <= data.locus.end);
      if (held) reference = held.reference.slice(position - held.locus.start, position - held.locus.start + bases.length);
    }
  }
  drawStrip(strip, reference);
}
function drawStrip(strip: HTMLElement, reference: string | null) {
  const bases = strip.dataset.bases!, cell = Number(strip.dataset.cell), canvas = strip.querySelector('canvas')!, palette = theme(state.settings);
  const width = Math.max(1, bases.length * cell), ctx = surface(canvas, width, STRIP_HEIGHT - 4), letters = cell >= 6;
  ctx.fillStyle = palette.background; ctx.fillRect(0, 0, width, STRIP_HEIGHT - 4);
  ctx.font = `bold ${Math.min(13, Math.max(8, STRIP_HEIGHT - 6))}px ${fonts.mono}`; ctx.textAlign = 'center'; ctx.textBaseline = 'middle';
  let shared = 0;
  [...bases].forEach((base, offset) => {
    const colour = palette.reference[base] ?? palette.reference.N, x = offset * cell;
    ctx.globalAlpha = letters ? 0.28 : 0.82; ctx.fillStyle = colour; ctx.fillRect(x, 0, cell, STRIP_HEIGHT - 4); ctx.globalAlpha = 1;
    if (letters) { ctx.fillStyle = colour; ctx.fillText(base, x + cell / 2, (STRIP_HEIGHT - 4) / 2 + 0.5); }
    if (reference === null || offset >= reference.length) return;
    // Soft-masked reference is lower case, and the same base.
    if (reference[offset].toUpperCase() === base) shared++;
    else { ctx.strokeStyle = palette.failing; ctx.lineWidth = 1.5; ctx.strokeRect(x + 0.75, 0.75, cell - 1.5, STRIP_HEIGHT - 5.5); }
  });
  strip.querySelector('.strip-tab b')!.textContent = reference === null ? `${bases.length} bp` : `${shared}/${bases.length}`;
}
/** Strips laid again once the view under them changes. */
let stripsQueued = false;
function replaceStrips() {
  if (stripsQueued || !document.querySelector('.base-strip')) return;
  stripsQueued = true;
  requestAnimationFrame(() => { stripsQueued = false; document.querySelectorAll<HTMLElement>('.base-strip').forEach(followStrip); });
}
// Where a strip was laid, as desktop REX's strip keeps it: its pane and track, the stretch that track showed, the base
// under its first cell and how far down the track it sat. Tracks are built again on every layout, so one is named by
// what it shows rather than kept.
const laidStrips = new WeakMap<HTMLElement, { pane: string; track: string; locus: string; position: number; y: number }>();
const trackKinds = ['reference-track', 'reads-track', 'coverage-track', 'feature-track', 'genes-track'];
function trackKey(body: HTMLElement) {
  const track = body.closest<HTMLElement>('.track'), kind = track && trackKinds.find(name => track.classList.contains(name));
  return track && kind ? `${kind}|${track.closest<HTMLElement>('[data-source]')?.dataset.source ?? ''}|${track.dataset.track ?? ''}` : '';
}
/**
 * While the track a strip was laid on shows the stretch it did, the strip goes with its bases, which a side panel opening
 * or the window resizing moves; once the view has moved on, or the track is gone, it stays where it is on screen and
 * takes what is under it now.
 */
function followStrip(strip: HTMLElement) {
  if (strip.classList.contains('moving')) return;
  const laid = laidStrips.get(strip);
  const body = laid && [...document.querySelectorAll<HTMLElement>(`.pane[data-pane="${laid.pane}"] .track-body`)].find(candidate => trackKey(candidate) === laid.track);
  if (laid && body?.clientWidth && formatLocus(region(laid.pane)) === laid.locus) {
    const area = body.getBoundingClientRect(), sc = new Scale(region(laid.pane), area.width, columnsFor(laid.pane));
    strip.style.left = `${area.left + sc.x(laid.position) - STRIP_LEAD}px`; strip.style.top = `${area.top + laid.y - STRIP_HEIGHT / 2}px`;
  }
  placeStrip(strip);
}

/** The read's insertion in view nearest a point across, by the site it opens before. */
function nearestInsertion(data: RenderWindow, index: number, x: number, view: Locus, width: number, columns: InsertionColumn[]) {
  const c = data.columns, sc = new Scale(view, width, columns);
  let best: { site: number; length: number; distance: number } | null = null;
  for (let s = c.segmentOffsets[index]; s < c.segmentOffsets[index + 1]; s++) {
    if (c.segmentOperation[s] !== operations.I || c.segmentStart[s] <= view.start || c.segmentStart[s] >= view.end) continue;
    const distance = Math.abs(sc.x(c.segmentStart[s]) - x);
    if (!best || distance < best.distance) best = { site: c.segmentStart[s], length: c.segmentLength[s], distance };
  }
  return best;
}

/** Mark the selected base: an underline follows the base under the pointer on the read open in the Read pane, selecting nothing. */
function markSelectedBase(view: TrackView, event: MouseEvent) {
  const mark = view.element.querySelector<HTMLElement>('.selected-base')!, read = state.read;
  mark.hidden = true;
  if (!state.settings.selectedBase || !read || read.source.id !== view.source.id || !view.data || event.buttons) return;
  const index = pointerRead(view, event), c = view.data.columns;
  if (index < 0 || !sameRecord(read, recordAt(view.data, index))) return;
  const box = view.canvas.getBoundingClientRect(), shownView = region(view.pane), columns = columnsFor(view.pane), sc = new Scale(shownView, box.width, columns);
  const position = cursorPositionAt(shownView, event.clientX - box.left, box.width, columns); if (position === null) return;
  const point = readPointAt(view.data, index, position, event.clientX - box.left, shownView, box.width, columns); if (!point) return;
  // An insertion's mark, or its opened column; a base between its edges.
  const opened = point.kind === 'insertion' && columns.some(column => column.position === point.position);
  const left = point.kind === 'insertion' ? (opened ? sc.right(point.position - 1) : sc.x(point.position) - 3) : sc.x(point.position);
  const right = point.kind === 'insertion' ? (opened ? sc.x(point.position) : left + 6) : sc.right(point.position), width = Math.max(right - left, 5), bar = Math.max(2, state.settings.rowHeight - 3);
  const top = Math.round(c.row[index] * state.settings.rowHeight + readsTop(view) - view.scroll.scrollTop) + bar;
  Object.assign(mark.style, { left: `${(left + right) / 2 - width / 2}px`, width: `${width}px`, top: `${top}px` }); mark.hidden = false;
}

/** The reads' calls at one base, as CoveragePanel.rows lays them out: depth and the share not the reference, then each kind. */
function showCounts(place: string, counts: { forward: number[]; reverse: number[]; reference: string | null }, x: number, below: number) {
  const kinds = ['A', 'C', 'G', 'T', 'N', 'DEL', 'INS'], count = (kind: number) => counts.forward[kind] + counts.reverse[kind];
  const depth = [0, 1, 2, 3, 4, 5].reduce((sum, kind) => sum + count(kind), 0), own = counts.reference ? kinds.slice(0, 4).indexOf(counts.reference) : -1;
  const share = (value: number) => depth > 0 ? `${Math.round(value / depth * 100)}%` : '0%';
  const rows = [['Depth', `${depth}${own >= 0 ? `, ${share(depth - count(own))} not ${kinds[own]}` : ''}`],
    ...kinds.map((kind, index) => [index, kind] as const).filter(([index]) => index < 4 || count(index) > 0)
      .map(([index, kind]) => [kind + (index === own ? ' (ref)' : ''), count(index) === 0 ? '0' : `${count(index)}   ${counts.forward[index]}+ ${counts.reverse[index]}−${index < 6 ? `   ${share(count(index))}` : ''}`])];
  let card = document.querySelector<HTMLElement>('.counts-card');
  if (!card) { card = document.createElement('div'); card.className = 'counts-card'; document.body.append(card); }
  card.innerHTML = `<strong>${escape(place)}</strong>${rows.map(([label, value]) => `<div class="field-row"><span>${escape(label)}</span><code>${escape(value)}</code></div>`).join('')}`;
  const box = card.getBoundingClientRect();
  card.style.left = Math.max(8, Math.min(innerWidth - box.width - 8, x + 12)) + 'px'; card.style.top = Math.min(innerHeight - box.height - 8, below + 4) + 'px';
}

// Cards and menus float over the window, as the desktop's popovers and context menus do.
let cardSerial = 0;
function openCard(x: number, above: number, html: string): HTMLElement {
  closeCard();
  const card = document.createElement('div'); card.className = 'popover'; card.dataset.for = String(++cardSerial); card.innerHTML = html;
  document.body.append(card);
  const box = card.getBoundingClientRect();
  card.style.left = Math.max(8, Math.min(innerWidth - box.width - 8, x - 24)) + 'px';
  card.style.top = Math.max(8, above - box.height - 6) + 'px';
  return card;
}
function closeCard() { document.querySelectorAll('.popover').forEach(card => card.remove()); }
type MenuItem = { label: string; run: () => void; checked?: boolean; disabled?: boolean; tip?: string } | 'separator';
/** A context menu at a point; `host` is the open modal dialog a menu inside one belongs to, which is all a page takes then. */
function openMenu(x: number, y: number, items: MenuItem[], host: HTMLElement = document.body) {
  closeMenu();
  // A separator only between items: menus put together from parts can leave one first, last or twice.
  items = items.filter((item, index) => item !== 'separator' || (index > 0 && items[index - 1] !== 'separator' && items.slice(index + 1).some(next => next !== 'separator')));
  if (!items.length) return;
  const menu = document.createElement('div'); menu.className = 'context-menu'; menu.setAttribute('role', 'menu');
  for (const item of items) {
    if (item === 'separator') { menu.append(document.createElement('hr')); continue; }
    const button = document.createElement('button'); button.disabled = !!item.disabled; if (item.tip) button.title = item.tip;
    button.innerHTML = `<span class="menu-check">${item.checked ? '✓' : ''}</span>${escape(item.label)}`;
    button.onclick = () => { closeMenu(); item.run(); };
    menu.append(button);
  }
  host.append(menu);
  const box = menu.getBoundingClientRect();
  menu.style.left = Math.min(x, innerWidth - box.width - 4) + 'px'; menu.style.top = Math.min(y, innerHeight - box.height - 4) + 'px';
}
function closeMenu() { document.querySelectorAll('.context-menu').forEach(menu => menu.remove()); }
document.addEventListener('pointerdown', event => {
  const target = event.target as HTMLElement;
  if (!target.closest('.context-menu')) closeMenu();
  if (!target.closest('.popover') && !target.closest('.genes-body')) closeCard();
}, true);

// Pointer: a cursor line across every track, drag and sideways scroll to pan, pinch and the wheel to zoom.
function attachCursor(body: HTMLElement, pane: string, labelled: boolean) {
  const line = document.createElement('div'); line.className = labelled ? 'cursor-line labelled' : 'cursor-line'; line.hidden = true; line.setAttribute('aria-hidden', 'true');
  if (labelled) line.innerHTML = '<span class="cursor-position"></span>';
  body.append(line);
  const lines = cursorOverlays.get(pane) ?? []; lines.push(line); cursorOverlays.set(pane, lines);
  const zoomsHere = !!body.closest('.coverage-track, .reads-track');
  body.addEventListener('pointermove', event => {
    const box = body.getBoundingClientRect(), position = cursorPositionAt(region(pane), event.clientX - box.left, box.width, columnsFor(pane));
    updateCursor(pane, position);
    if (zoomsHere) pointedTrack = position === null ? null : { pane, contig: region(pane).contig, position };
    if (position !== null && body.closest('.reads-track')) { state.pointed = { contig: region(pane).contig, position }; refreshCoveragePanel(); }
  });
  body.addEventListener('pointerleave', () => { updateCursor(pane, null); if (zoomsHere) pointedTrack = null; });
}
function updateCursor(pane: string, position: number | null) {
  const sc = new Scale(region(pane), bodyWidth(paneViews.get(pane)?.ruler.parentElement ?? null), columnsFor(pane));
  // Each border is a line one point wide centred on an edge of the base, the edges snapped to device pixels as the
  // base's cells are, as desktop REX draws them; with the right border inside the box, the base showed past it.
  const ratio = devicePixelRatio || 1, snap = (value: number) => Math.round(value * ratio) / ratio;
  for (const line of cursorOverlays.get(pane) ?? []) {
    line.hidden = !state.settings.cursorLine || position === null;
    if (line.hidden) continue;
    const left = snap(sc.x(position!)), right = snap(sc.right(position!));
    line.style.left = `${left - 0.5}px`; line.style.width = `${right - left + 1}px`;
    const label = line.querySelector<HTMLElement>('.cursor-position'); if (label) label.textContent = shown(position!);
  }
}
const wheel = new WheelGesture();
let suppressClick = false;
/** The zoom under way by a pinch or the wheel in each half, from where it began, and where and when it last moved. */
const zoomGestures = new Map<string, { gesture: ZoomGesture; x: number; at: number }>();
/** When a pinch last moved: a scroll meanwhile is its fingers drifting. */
let lastPinch = -Infinity;
/**
 * Zooms a half about the pointer, as the desktop's pinch does: from where the gesture began, the base under the fingers
 * staying exactly where it is, the view part way into its first base. A pause, or the pointer moved, starts afresh.
 */
function gestureZoom(pane: string, body: HTMLElement, clientX: number, factor: number, pinch: boolean) {
  const view = region(pane), box = body.getBoundingClientRect(), x = clientX - box.left, now = performance.now();
  let held = zoomGestures.get(pane);
  if (!held || now - held.at > 200 || Math.abs(x - held.x) > 2 || held.gesture.contig !== view.contig) {
    held = { gesture: new ZoomGesture(view, new Scale(view, box.width, columnsFor(pane)).exactPosition(x), x / Math.max(1, box.width)), x, at: now };
    zoomGestures.set(pane, held);
  }
  held.at = now;
  if (pinch) lastPinch = now;
  const step = held.gesture.step(factor), placed = clampLocus(step.locus, contigLength(view));
  // Part way into a base only where it was put: one held at a contig's end starts on its base.
  setViewShift(placed, placed.start === step.locus.start && placed.end === step.locus.end ? step.shift : 0);
  setRegion(pane, placed); scheduleDraw(true);
  readOnceRested(pane);
}
function attachNavigation(body: HTMLElement, pane: string) {
  body.addEventListener('wheel', event => {
    if (!state.sources.length) return;
    const view = region(pane), basesPerPixel = (view.end - view.start) / bodyWidth(body);
    // A pinch arrives as a wheel with control held.
    if (event.ctrlKey) { event.preventDefault(); gestureZoom(pane, body, event.clientX, wheelZoomFactor(event, true), true); return; }
    // Fingers drift as they pinch, which a trackpad sends as a scroll: taken for a pan, it slid the view off what was pinched.
    if (performance.now() - lastPinch < 200) { event.preventDefault(); return; }
    const bases = wheel.pan(event, basesPerPixel, performance.now());
    if (bases !== null) { event.preventDefault(); if (bases) pan(pane, bases); return; }
    // Up and down does what the status bar says; held command does the other.
    if (state.settings.scrollZooms !== event.metaKey) { event.preventDefault(); gestureZoom(pane, body, event.clientX, wheelZoomFactor(event), false); }
  }, { passive: false });
  const sweeps = !!body.closest('.ruler-row, .centre-row');
  let drag: { x: number; region: Locus; moved: boolean; id: number; band?: HTMLElement } | null = null;
  body.addEventListener('pointerdown', event => {
    if (event.button || event.metaKey || event.ctrlKey || !state.sources.length) return;
    drag = { x: event.clientX, region: { ...region(pane) }, moved: false, id: event.pointerId };
  });
  body.addEventListener('pointermove', event => {
    if (!drag || drag.id !== event.pointerId || !(event.buttons & 1)) return;
    const dx = event.clientX - drag.x;
    // A press that wanders a point or two is still a click; past that it pans from where it was pressed.
    if (!drag.moved && Math.abs(dx) <= 3) return;
    if (!drag.moved) { drag.moved = true; body.setPointerCapture(event.pointerId); body.style.cursor = sweeps ? 'col-resize' : 'grabbing'; }
    if (sweeps) {
      const box = body.getBoundingClientRect(), from = Math.min(drag.x, event.clientX) - box.left, to = Math.max(drag.x, event.clientX) - box.left;
      if (!drag.band) { drag.band = document.createElement('div'); drag.band.className = 'sweep-band'; body.append(drag.band); }
      drag.band.style.left = Math.max(0, from) + 'px'; drag.band.style.width = Math.max(0, Math.min(box.width, to) - Math.max(0, from)) + 'px';
      return;
    }
    const basesPerPixel = (drag.region.end - drag.region.start) / bodyWidth(body);
    setRegion(pane, panLocus(drag.region, Math.trunc(-dx * basesPerPixel), contigLength(drag.region)));
  });
  const end = (event: PointerEvent) => {
    if (drag?.moved) { suppressClick = true; setTimeout(() => suppressClick = false, 0); }
    if (drag?.band) {
      // A sweep across the ruler zooms to the bases it crosses; a handful of bases is a slip, not a 3 bp view.
      const box = body.getBoundingClientRect(), view = drag.region;
      const a = cursorPositionAt(view, Math.min(drag.x, event.clientX) - box.left, box.width, columnsFor(pane)), b = cursorPositionAt(view, Math.max(drag.x, event.clientX) - box.left, box.width, columnsFor(pane));
      drag.band.remove();
      if (a !== null && b !== null && b + 1 - a >= 20) jump({ contig: view.contig, start: a, end: b + 1 }, pane);
    }
    drag = null; body.style.cursor = '';
  };
  body.addEventListener('pointerup', end); body.addEventListener('pointercancel', end);
  body.addEventListener('contextmenu', event => { if (!body.closest('.genes-track')) { event.preventDefault(); trackMenu(pane, body, event); } });
}
/** Safari's pinch, which comes as gesture events rather than wheels, and says when its fingers lift: read then. */
function attachPinch(element: HTMLElement, pane: string) {
  let scale = 1;
  element.addEventListener('gesturestart', (event: any) => { event.preventDefault(); scale = 1; zoomGestures.delete(pane); });
  element.addEventListener('gesturechange', (event: any) => {
    event.preventDefault();
    const body = (event.target as HTMLElement).closest('.track-body') as HTMLElement | null;
    if (body) gestureZoom(pane, body, event.clientX, scale / event.scale, true); else { zoom(pane, scale / event.scale); readOnceRested(pane); }
    scale = event.scale;
  });
  element.addEventListener('gestureend', (event: any) => { event.preventDefault(); readNow(pane); });
}

// Reads: a click opens one in the Read pane, a command click selects it.
function pointerRead(view: TrackView, event: MouseEvent) {
  const box = view.canvas.getBoundingClientRect(), view_ = region(view.pane), rowHeight = state.settings.rowHeight;
  const position = cursorPositionAt(view_, event.clientX - box.left, box.width, columnsFor(view.pane)) ?? view_.start;
  const offset = event.clientY - box.top + view.scroll.scrollTop - readsTop(view), row = Math.floor(offset / rowHeight);
  // Only reads that are drawn: none past the read limit, and none of a window held for another contig.
  if (!view.data || view_.end - view_.start > READ_SPAN_LIMIT || view.data.locus.contig !== view_.contig || offset - row * rowHeight > Math.max(2, rowHeight - 3) + 1) return -1;
  return hitRead(view.data, position, row, state.settings.clips);
}
async function inspect(view: TrackView, event: MouseEvent) {
  if (suppressClick || !view.data) return;
  const index = pointerRead(view, event); if (index < 0) return;
  const box = view.canvas.getBoundingClientRect(), shown = region(view.pane), descriptor = { source: view.source, ...recordAt(view.data, index) };
  const position = cursorPositionAt(shown, event.clientX - box.left, box.width, columnsFor(view.pane)) ?? descriptor.position;
  const selecting = event.metaKey || event.ctrlKey;
  if (selecting) {
    const key = selectionKey(descriptor);
    state.selected.has(key) ? state.selected.delete(key) : state.selected.set(key, descriptor); scheduleDraw(true); updateChrome();
  }
  await inspectDescriptor(descriptor, selecting, readPointAt(view.data, index, position, event.clientX - box.left, shown, box.width, columnsFor(view.pane)));
}
let inspectToken = 0;
/** What the synthetic demo has in place of a read's record. */
const syntheticRead = (descriptor: InspectedRead): ReadDetail =>
  ({ ...descriptor, name: 'SYNTHETIC_READ', mapq: 60, cigar: `${descriptor.end - descriptor.position}M`, sequence: '', tags: { RG: 'synthetic' }, flags: [], sam: '', fasta: '' });
/** Opens a read in the Read pane: its record, then its mate's, then where it aligned in each other BAM open. */
async function inspectDescriptor(descriptor: InspectedRead, selecting: boolean, point?: ReadPoint) {
  const source = descriptor.source, key = selectionKey(descriptor);
  if (state.read?.hash !== descriptor.hash || state.read?.flag !== descriptor.flag) supplementaryCursor = 0;
  state.read = { ...descriptor, point }; state.readLoading = true; state.panel = selecting ? 'selection' : 'read'; $('#inspector').hidden = false; renderPanel();
  const token = ++inspectToken;
  try {
    const read = source.demo ? syntheticRead(descriptor) : (await rpc<ReadDetail>('read', readInput(source, descriptor))).result;
    if (token !== inspectToken) return;
    state.read = { ...read, cigarHash: descriptor.cigarHash, source, point, mateLoading: !source.demo && !!(read.flag & 1), others: bamSources().filter(other => other.id !== source.id).map(other => ({ label: nameOf(other), entries: null })) };
    if (state.selected.has(key)) state.selected.set(key, state.read);
  } catch (error) { if (token === inspectToken) state.read = null; throw error; }
  finally { if (token === inspectToken) { state.readLoading = false; renderPanel(); } }
  const read = state.read; if (!read || token !== inspectToken || source.demo) return;
  if (read.flag & 1) {
    try { const reply = await rpc('mate', readInput(source, read)); if (token === inspectToken) read.mate = reply.result.read ?? (read.flag & 8 ? 'unmapped' : null); }
    catch { if (token === inspectToken) read.mate = null; }
    finally { if (token === inspectToken) { read.mateLoading = false; renderPanel(); } }
  }
  for (const [at, other] of bamSources().filter(candidate => candidate.id !== source.id).entries()) {
    try { const { result } = await rpc('trace', { ...sourceInput(other), name: read.name, sourceID: other.id, pane: 'main' }); if (token === inspectToken && read.others?.[at]) read.others[at].entries = result.entries; }
    catch (error) { if (token === inspectToken && read.others?.[at]) read.others[at].problem = error.message; }
    if (token === inspectToken) renderPanel();
  }
}

// Hover's card, as desktop REX's: the read the pointer rests on, beside the pointer. Once up it stays, following the
// pointer, and what it says changes as the pointer goes from read to read: hidden and shown again at each, it blinked.
type CardRead = { key: string; descriptor: InspectedRead; point?: ReadPoint };
const readCardDetails: { key: string; read: ReadDetail }[] = [];
let readCardShown: { key: string; read: ReadDetail; point?: ReadPoint } | null = null, readCardWanted: CardRead | null = null;
let readCardFetching: string | null = null, readCardToken = 0, readCardHiding: ReturnType<typeof setTimeout> | undefined, readCardPointer = { x: 0, y: 0 };
const readCardElement = () => document.querySelector<HTMLElement>('.read-card');
function readCardAfterDwell(view: TrackView, event: MouseEvent) {
  if (!state.settings.readCard || event.buttons) return;
  readCardPointer = { x: event.clientX, y: event.clientY };
  const index = pointerRead(view, event);
  if (index < 0 || !view.data) {
    // Between reads, or past them: a moment's grace, as the pointer crosses the gap between two reads all the time.
    readCardWanted = null; readCardFetching = null; readCardToken++;
    placeReadCard();
    readCardHiding ??= setTimeout(hideReadCard, 400);
    return;
  }
  clearTimeout(readCardHiding); readCardHiding = undefined;
  const box = view.canvas.getBoundingClientRect(), shownView = region(view.pane), columns = columnsFor(view.pane);
  const descriptor: InspectedRead = { source: view.source, ...recordAt(view.data, index) };
  const position = cursorPositionAt(shownView, event.clientX - box.left, box.width, columns) ?? descriptor.position;
  const point = readPointAt(view.data, index, position, event.clientX - box.left, shownView, box.width, columns);
  // In a column opened for an insertion, a card only for a read with inserted bases there: the others leave it blank.
  if (new Scale(shownView, box.width, columns).column(event.clientX - box.left) && point?.kind !== 'insertion') {
    readCardWanted = null; readCardFetching = null; readCardToken++; placeReadCard();
    readCardHiding ??= setTimeout(hideReadCard, 400);
    return;
  }
  readCardWanted = { key: readKey(descriptor), descriptor, point };
  if (readCardShown?.key === readCardWanted.key && readCardElement()) return pointReadCard(point);
  placeReadCard(); fetchReadCard();
}
/** Reads the record of the read the pointer is on, unless it is being read already: a rest before the first, and once up, each next read at once. */
function fetchReadCard() {
  const wanted = readCardWanted; if (!wanted || wanted.key === readCardFetching) return;
  const token = ++readCardToken; readCardFetching = wanted.key;
  setTimeout(async () => {
    if (token !== readCardToken) return;
    const read = await readCardDetail(wanted).catch(() => null);
    if (token !== readCardToken) return;
    readCardFetching = null;
    if (read && state.settings.readCard && readCardWanted?.key === wanted.key) openReadCard(wanted.key, read, readCardWanted.point);
  }, readCardElement() ? 0 : 150);
}
/** A read's record for the card, read as a click reads it, the last few kept as the pointer goes back and forth. */
async function readCardDetail(wanted: CardRead): Promise<ReadDetail> {
  const kept = readCardDetails.find(entry => entry.key === wanted.key); if (kept) return kept.read;
  const descriptor = wanted.descriptor;
  const read = descriptor.source.demo ? syntheticRead(descriptor) : (await rpc<ReadDetail>('read', readInput(descriptor.source, descriptor))).result;
  readCardDetails.push({ key: wanted.key, read }); if (readCardDetails.length > 16) readCardDetails.shift();
  return read;
}
function openReadCard(key: string, read: ReadDetail, point?: ReadPoint) {
  let card = readCardElement();
  if (!card) { card = document.createElement('div'); card.className = 'read-card'; card.setAttribute('aria-hidden', 'true'); document.body.append(card); }
  card.innerHTML = readCardHTML(read, point, state.settings.lowQuality);
  const strip = card.querySelector<HTMLCanvasElement>('.quality-strip'); if (strip) drawQualityStrip(strip, read, themeMode(state.settings), state.settings.lowQuality);
  readCardShown = { key, read, point }; placeReadCard();
}
/** The card kept beside the pointer, and on the same read, the base under it. */
function pointReadCard(point?: ReadPoint) {
  const shown = readCardShown, under = readCardElement()?.querySelector<HTMLElement>('.read-card-under'); if (!shown || !under) return;
  if (JSON.stringify(point) !== JSON.stringify(shown.point)) { shown.point = point; under.innerHTML = readCardBase(shown.read, point, state.settings.lowQuality); }
  placeReadCard();
}
/** Beside the pointer, on whichever side keeps it in the window. */
function placeReadCard() {
  const card = readCardElement(); if (!card) return;
  const box = card.getBoundingClientRect(), { x, y } = readCardPointer;
  const left = x + 16 + box.width > innerWidth - 4 ? x - 16 - box.width : x + 16, top = y + 18 + box.height > innerHeight - 4 ? y - 18 - box.height : y + 18;
  card.style.left = `${Math.max(4, left)}px`; card.style.top = `${Math.max(4, top)}px`;
}
function hideReadCard() {
  readCardToken++; clearTimeout(readCardHiding); readCardHiding = undefined;
  readCardShown = null; readCardWanted = null; readCardFetching = null;
  readCardElement()?.remove();
}

// Panels, as desktop REX lays them out: a caps title, then cards with caps headers.
const check = (name: string, label: string, invert = false, title = '') => `<label class="check"${title ? ` title="${escape(title)}"` : ''}><input type="checkbox" data-setting="${name}"${invert ? ' data-invert="true"' : ''}${(invert ? !state.settings[name] : state.settings[name]) ? ' checked' : ''}>${escape(label)}</label>`;
const picker = (name: string, label: string, options: [string, string][]) => `<label class="picker"><span>${escape(label)}</span><select data-setting="${name}">${options.map(([value, text]) => `<option value="${escape(value)}"${String(state.settings[name]) === value ? ' selected' : ''}>${escape(text)}</option>`).join('')}</select></label>`;
const titles: Record<string, string> = { read: 'Read', filter: 'Filter', display: 'Display', fusions: 'Fusions', structural: 'Structural variants', selection: 'Selection', coverage: 'Coverage', realign: 'Realign',
  export: 'Export', settings: 'Settings', tracks: 'Tracks', problems: 'Problems', trace: 'Trace', multimap: 'Multimap', homology: 'Homology', aggregate: 'Aggregate' };
/** A rail button opens its panel, and closes it when it is already open, unless `open` says to keep it. */
function showPanel(name: string, open = false) {
  const close = !open && name === state.panel && !$('#inspector').hidden, leaving = state.panel === 'multimap' && (close || name !== 'multimap');
  state.panel = name; $('#inspector').hidden = close; renderPanel(); scheduleDraw();
  // The desktop's Multimap ends its isolate as it disappears.
  if (leaving && multimapIsolated) { multimapIsolated = false; if (multimapIsolating()) clearFocus(); }
  if (!close) panelOpened(name);
}
/** What a panel reads as it opens: the chromosome chart, the references to realign against, the name indexes, what Export would run. */
function panelOpened(name: string) {
  // A BAM opened while the panel was closed is counted too.
  if (name === 'coverage') { if (bamSources().some(source => !state.coverage[source.id])) attempt(surveyCoverage); refreshCoveragePanel(); }
  if (name === 'realign') attempt(refreshReferences);
  if (name === 'settings') { attempt(refreshNameIndexes); attempt(refreshAlignerIndexes); }
  if (name === 'export') attempt(refreshExportPreview);
  if (name === 'multimap') attempt(loadMultimap);
  if (name === 'display' || name === 'filter') { inView.key = ''; refreshInView(); }
}

// A panel's parts, as desktop REX's PanelFrame: its cards, controls on its title row, a block pinned under the title.
interface PanelParts { body: string; trailing?: string; pinned?: string; after?: (panel: HTMLElement) => void }
const infoMark = (text: string) => ` <span class="info-mark" tabindex="0" title="${escape(text)}">${icon('info')}</span>`;
/** Values a card's copy button puts on the clipboard, worked out when it is pressed. */
const copyValues = new Map<string, () => string>();
const copyMark = (label: string, value: () => string) => { const id = uid(); copyValues.set(id, value); return ` <button class="copy-card" data-copy-id="${id}" title="${escape(label)}" aria-label="${escape(label)}">${icon('copy')}</button>`; };
/** The files a panel read, each by name with a × that closes it and what was read from it, as LoadedFiles. */
const shownName = (path: string) => path.split('?')[0].split('/').pop() || path;
/** A BAM's name in a list of those open, with as many of its folders as tell it from another of the same name. */
function nameOf(source: Source): string {
  const folders = (of: Source) => locationOf(of.path ?? '').split('/').slice(0, -1).filter(Boolean), own = folders(source);
  const others = bamSources().filter(other => other !== source && other.label === source.label).map(folders).filter(theirs => theirs.join('/') !== own.join('/'));
  if (!others.length) return source.label;
  const tail = (of: string[], count: number) => of.slice(-count).join('/');
  let count = 1; while (count < own.length && others.some(theirs => tail(theirs, count) === tail(own, count))) count++;
  return `${tail(own, count)}/${source.label}`;
}
function loadedFiles(rows: { name: string; detail: string; close: string }[]) {
  if (!rows.length) return '';
  return card(rows.length > 1 ? `Loaded, ${rows.length} files` : 'Loaded', rows.map(row => `<div class="loaded-file">${icon('doc')}<span data-sensitive title="${escape(row.name)}">${escape(row.name)}</span>`
    + `<code>${escape(row.detail)}</code><button data-close-file="${escape(row.close)}" title="Close this file, and what was read from it" aria-label="Close">${icon('xmark')}</button></div>`).join(''));
}
const pathBox = (id: string, help: string) => `<form class="path-box" data-path-form="${id}"><input id="${id}" placeholder="Or paste a gs://, https:// or file path" spellcheck="false" autocomplete="off" title="${escape(help)}" data-sensitive></form>`;
const chip = (action: string, label: string, on: boolean, title = '') => `<button class="chip toggle${on ? ' on' : ''}" data-action="${action}"${title ? ` title="${escape(title)}"` : ''}>${escape(label)}</button>`;
const optionList = (values: string[], chosen: string) => values.map(value => `<option${value === chosen ? ' selected' : ''}>${escape(value)}</option>`).join('');

function renderPanel() {
  const panel = $('#panel') as HTMLElement;
  document.querySelectorAll<HTMLElement>('.rail [data-panel]').forEach(button => button.classList.toggle('active', button.dataset.panel === state.panel && !$('#inspector').hidden));
  $('#panel-title').textContent = (titles[state.panel] ?? state.panel).toUpperCase();
  // Filter's and Display's Reset, the one saying how many choices it puts back, in every tab.
  const changes = state.panel === 'display' ? displayChanges() : state.panel === 'filter' ? filterChanges() : 0;
  $('#panel-reset').hidden = !['filter', 'display'].includes(state.panel);
  $('#panel-reset').disabled = !changes;
  setText($('#panel-reset'), changes ? `Reset · ${changes}` : 'Reset');
  $('#panel-reset').title = state.panel === 'display' ? 'Everything in this panel back as REX starts, in every tab' : 'Every filter back as REX starts, in every tab';
  if ($('#inspector').hidden) return;
  const parts = panelParts(state.panel);
  // Built again as things change: the box being typed in keeps its caret, and the panel its scroll.
  const typing = document.activeElement as HTMLInputElement | null, keep = typing && panel.parentElement!.contains(typing) && typing.id
    ? { id: typing.id, start: typing.selectionStart, end: typing.selectionEnd } : null;
  const scroll = panel.scrollTop, same = panel.dataset.showing === state.panel;
  copyValues.clear();
  $('#panel-trailing').innerHTML = parts.trailing ?? '';
  $('#panel-pinned').hidden = !parts.pinned; $('#panel-pinned').innerHTML = parts.pinned ?? '';
  panel.innerHTML = parts.body; panel.dataset.showing = state.panel;
  if (same) panel.scrollTop = scroll;
  attachTables(panel);
  if (keep) { const again = document.getElementById(keep.id) as HTMLInputElement | null; if (again) { again.focus(); try { again.setSelectionRange(keep.start, keep.end); } catch {} } }
  panel.ondragover = panel.ondragleave = panel.ondrop = null;
  parts.after?.(panel);
}
function panelParts(name: string): PanelParts {
  switch (name) {
    case 'read': return { body: comparCard() + (state.read ? readPaneHTML(state.read, state.readLoading, trackTitle(state.read.source, nameOf(state.read.source))) + readRealignCard(state.read) : readPanel()),
      after: panel => { const strip = panel.querySelector<HTMLCanvasElement>('.quality-strip'); if (strip && state.read) drawQualityStrip(strip, state.read, themeMode(state.settings), state.settings.lowQuality); } };
    case 'filter': return filterPanel();
    case 'structural': return structuralPanel();
    case 'fusions': return fusionsPanel();
    case 'tracks': return tracksPanel();
    case 'coverage': return coveragePanel();
    case 'selection': return selectionPanel();
    case 'realign': return realignPanel();
    case 'export': return exportPanel();
    case 'display': return displayPanel();
    case 'settings': return settingsPanel();
    case 'trace': return tracePanel();
    case 'multimap': return multimapPanel();
    case 'homology': return homologyPanel();
    case 'aggregate': return aggregatePanel();
    default: {
      const errors = problems();
      return { body: card('Problems', errors.map(item => `<div class="field-row"><span>${escape(item.time)}</span><code data-sensitive>${escape(item.method)}: ${escape(item.problem ?? item.message)}</code></div>`).join('') || '<p class="muted">No problems.</p>')
        + (errors.length ? '<div class="line start"><button class="small" data-action="clear-problems">Clear</button></div>' : '') };
    }
  }
}

// Filter: which reads every tab shows, as desktop REX's Filter panel, and how many of those in view each choice names,
// shown or not. In what order, coloured and drawn how, is Display's.
const filterKeys = ['minimumMappingQuality', 'hideDuplicates', 'hideSecondary', 'hideSupplementary', 'showsUnmappedMates', 'requireSoftClip', 'downsample', 'downsampleDepth', 'minimumInsertSize'];
const filterAtDefaults = () => filterKeys.every(key => JSON.stringify(state.settings[key]) === JSON.stringify(defaults[key]));
/** How many of the Filter panel's choices are not as REX starts, which its Reset says. Downsample's depth counts only while it is on. */
function filterChanges() {
  const s = state.settings, differs = (key: string) => JSON.stringify(s[key]) !== JSON.stringify(defaults[key]);
  return [...['minimumMappingQuality', 'hideDuplicates', 'hideSecondary', 'hideSupplementary', 'showsUnmappedMates', 'requireSoftClip', 'minimumInsertSize'].map(differs),
    differs('downsample') || s.downsample && differs('downsampleDepth')].filter(Boolean).length;
}
/** Reads in view below a MAPQ, which MAPQ at least hides. */
const belowMapq = (counts: FilterCounts, threshold: number) => counts.mappingQualities.slice(0, Math.max(0, Math.min(256, threshold))).reduce((sum, count) => sum + count, 0);
const mapqNote = (threshold: number) => threshold === 0 ? 'Every read, MAPQ 0 among them' : inView.counts ? `${grouped(belowMapq(inView.counts, threshold))} below it hidden` : 'Reads below it hidden';
function filterPanel(): PanelParts {
  const s = state.settings, counts = inView.counts, threshold = s.minimumMappingQuality;
  // A kind of read, on or off, and how many of it are in view, shown or not, over every BAM and both halves of a split.
  const chip = (key: string, label: string, count: number | undefined, invert: boolean, title: string) => `<button class="chip toggle${(invert ? !s[key] : s[key]) ? ' on' : ''}" data-toggle="${key}" title="${escape(title)}">${escape(label)}${count === undefined ? '' : ` <span class="chip-count">${grouped(count)}</span>`}</button>`;
  const summary = !counts ? '' : counts.total === 0 ? '<p class="dim">No reads in view</p>'
    : `<div class="filter-summary"><span><b>${grouped(counts.shown)}</b> of ${grouped(counts.total)} reads in view shown</span><div class="share-bar"><span style="width:${(100 * counts.shown / counts.total).toFixed(2)}%"></span></div></div>`;
  const row = (heading: string, body: string, title = '', centred = false) => `<div class="filter-row${centred ? ' centred' : ''}"${title ? ` title="${escape(title)}"` : ''}><span class="filter-heading">${heading}</span><div class="filter-controls">${body}</div></div>`;
  return { body: summary + card('Reads shown',
      row('MAPQ', `<input class="slider" type="range" min="0" max="60" step="1" value="${Math.min(60, threshold)}" data-setting="minimumMappingQuality" aria-label="MAPQ at least">`
        + `<input id="mapq-box" class="mono mapq-box" data-mapq-filter data-take inputmode="numeric" value="${threshold}" aria-label="MAPQ at least, typed">`,
        'Reads below this MAPQ are left out of the pileup and the coverage alike. Typed, it goes past the slider\'s 60 to 255, for STAR\'s unique reads.', true)
      + `<p class="filter-note" id="mapq-note">${escape(mapqNote(threshold))}</p>`
      + row('Show', chip('hideDuplicates', 'Duplicates', counts?.duplicates, true, 'Reads flagged as duplicates, hidden as REX starts. Shown, they draw as any read; a colour rule on duplicate marks them.')
        + chip('hideSecondary', 'Secondary', counts?.secondary, true, 'Secondary alignments, the other places a read could go')
        + chip('hideSupplementary', 'Supplementary', counts?.supplementary, true, 'Supplementary alignments, the other parts of a split read')
        + chip('showsUnmappedMates', 'Unmapped mates', counts?.unmappedMates, false, 'The unmapped half of a half-mapped pair: drawn grey at its mate\'s place, in a row of its own, and its bases shown in the Read pane in a grey card. Its bases are never laid against the reference.'))
      + row('Only', chip('requireSoftClip', 'Clipped', counts?.clipped, false, 'Only reads clipped, soft or hard, at either end')
        + `<label class="inline-box" title="Only pairs spanning at least this many bases, and pairs whose mate lies on another contig, which have no insert size. Empty shows every read."><span class="dim">insert ≥</span><input type="text" id="insert-box" class="mono" inputmode="numeric" placeholder="Off" value="${s.minimumInsertSize || ''}" data-setting="minimumInsertSize" data-take aria-label="Insert size at least"><span class="dim">bp</span></label>`)
      + row('Thin', chip('downsample', 'Downsample', undefined, false, 'Reads kept to about the depth beside it, the same ones every time, gathered by the 50 bases they start in, as IGV downsamples. Coverage still counts every read, and thinned stretches are marked along the top.')
        + (s.downsample ? `<label class="inline-box"><span class="dim">to</span><input type="text" id="downsample-box" class="mono" inputmode="numeric" value="${escape(s.downsampleDepth)}" data-setting="downsampleDepth" data-take aria-label="Downsample to"><span class="dim">× deep</span></label>` : '')),
      infoMark('Which reads REX looks at, in every tab. The pileup, the coverage track, Export, Realign and the Read pane\'s other BAMs all go by these; the chromosome counts, from the index alone, do not. Beside each choice, how many reads in view are of its kind, shown or not, over every BAM and both halves of a split.')) };
}

// Display: how every tab shows its reads, as desktop REX's Display panel: in what order, coloured, shaded and drawn how.
// Each colour sits beside what it colours, a choice's boxes show while it is picked, and textures, base colours and the
// clip band wait under More.
const heights: [string, number][] = [['Squished', 4], ['Collapsed', 8], ['Expanded', 13], ['Large', 21], ['Extra large', 27]];
const sortKeys = ['Start position', 'Strand', 'Fragment strand', 'Soft clip', 'Pair orientation', 'Junction evidence', 'Base at the line', 'Mapping quality', 'Insert size', 'Tag'];
/** What a read is, by its colour; how sure its place is is Shade by's. Mapping quality was one until Shade by took it over. */
const colourChoices = ['None', 'Strand', 'Fragment strand', 'Insert size', 'Pair orientation', 'Realignment verdict', 'Group'];
const colourKeys: Record<string, (palette: ReturnType<typeof theme>) => [string, string][]> = {
  'Insert size': palette => [[palette.smallInsert, `Insert under ${grouped(state.settings.insertSmall)} bp`], [palette.largeInsert, `Over ${grouped(state.settings.insertLarge)} bp, or mate on a contig that is no chromosome`],
    [palette.orientationLL, 'Mates on the same strand, as an inversion\'s are'], ['#5050ff', 'Mate on another chromosome, in that chromosome\'s colour'], [palette.defaultRead, 'Between, or no mate placed']],
  'Pair orientation': palette => [[palette.orientationRL, 'Facing out, RL'], [palette.orientationRR, 'Both reverse, RR'], [palette.orientationLL, 'Both forward, LL'], [palette.defaultRead, 'Facing in, FR, or mate on another contig']],
};
/** What Display's Reset puts back, each choice counted once as its Reset says, as the desktop's displayChanges counts them. */
const displayChoices: string[][] = [['sortKey', 'sortTag'], ['sortDescending'], ['tagRules'], ['colourBy'], ['shadeBy'], ['mapqShade'], ['insertSmall', 'insertLarge'],
  ['colours', 'texture', 'baseTint', 'cigarColours'], ['clipHighlight', 'clipColour'], ['bases'], ['mismatchStyle'], ['shadeQuality'], ['rowHeight'], ['pairs'], ['clips', 'clipBases'], ['expandInsertions'], ['insertionReads', 'insertionPercent'], ['allelePercent']];
const displayChanges = () => displayChoices.filter(keys => keys.some(key => JSON.stringify(state.settings[key]) !== JSON.stringify(defaults[key]))).length;
/** Everything in the Display panel back as REX starts; the filters, the pointer's settings and the colours saved by name stay. */
function resetDisplay() {
  for (const key of displayChoices.flat()) state.settings[key] = structuredClone(defaults[key]);
  insertionChoices.clear(); saveSettings(); state.version++; retitleCoverage(); applyCigarColours(); updateChrome(); renderPanel(); scheduleDraw(true);
}
/** The CIGAR colours picked, on the page for every CIGAR written, in every theme; the rest the theme's own. */
function applyCigarColours() {
  const root = document.documentElement.style, chosen: Record<string, string> = state.settings.cigarColours;
  for (const [operation] of cigarOperations) { if (chosen[operation]) root.setProperty(`--cigar-pick-${operation}`, chosen[operation]); else root.removeProperty(`--cigar-pick-${operation}`); }
}
const displayRow = (label: string, control: string, title = '') => `<div class="display-row"${title ? ` title="${escape(title)}"` : ''}><span class="display-label">${escape(label)}</span>${control}</div>`;
const displayIndent = (html: string, title = '') => `<div class="display-indent"${title ? ` title="${escape(title)}"` : ''}>${html}</div>`;
const menuOf = (key: string, label: string, options: [string, string][]) => `<select data-setting="${key}" aria-label="${escape(label)}">${options.map(([value, text]) => `<option value="${escape(value)}"${String(state.settings[key]) === value ? ' selected' : ''}>${escape(text)}</option>`).join('')}</select>`;
const toggleChip = (key: string, label: string, title = '') => `<button class="chip toggle${state.settings[key] ? ' on' : ''}" data-toggle="${key}"${title ? ` title="${escape(title)}"` : ''}>${escape(label)}</button>`;
const strandColour = (key: string, label: string) => `<label class="colour-row">${escape(label)}<input type="color" value="${escape(state.settings.colours[key] ?? defaultColours[key])}" data-colour="${key}"></label>`;
function displayPanel(): PanelParts {
  const s = state.settings, palette = theme(s), key = colourKeys[s.colourBy]?.(palette), shading = s.shadeBy !== 'None', sized = heights.some(([, points]) => points === s.rowHeight);
  const rows = displayRow('Sort by', menuOf('sortKey', 'Sort by', sortKeys.map(v => [v, v])) + `<button class="panel-close" data-action="sort-again" title="Sort again at the line, or the centre of the view, where it is now (⇧⌘R)" aria-label="Sort again">${icon('refresh')}</button>`)
    + (s.sortKey === 'Tag' ? displayIndent(`Tag <input type="text" id="sort-tag" class="narrow" maxlength="2" value="${escape(s.sortTag)}" data-setting="sortTag" data-take spellcheck="false" aria-label="Tag">${/^[A-Za-z][A-Za-z0-9]$/.test(s.sortTag) ? '' : '<span class="warning">two letters, as HP or tp</span>'}`,
      'Rows in order by this tag\'s value on each one\'s read at the line: numbers first, then text in order, then reads without it') : '')
    + displayRow('Height', `<select data-action="row-height" aria-label="Height">${heights.map(([name, points]) => `<option value="${points}"${points === s.rowHeight ? ' selected' : ''}>${name}</option>`).join('')}${sized ? '' : '<option value="0" selected>Custom</option>'}</select>`
      + `<span class="stepper-box"><button class="plain" data-action="row-step" data-value="-1" aria-label="A point lower"${s.rowHeight <= 4 ? ' disabled' : ''}>−</button><span class="mono">${s.rowHeight} pt</span><button class="plain" data-action="row-step" data-value="1" aria-label="A point higher"${s.rowHeight >= 40 ? ' disabled' : ''}>+</button></span>`,
      'Height of each read row, as IGV\'s squished, collapsed and expanded, and a point up or down from any of them. Base letters grow with the row when there is room.')
    + displayIndent(toggleChip('sortDescending', 'Descending') + toggleChip('pairs', 'Mates on one row', 'Each read and its mate on one row, joined by a line, as IGV\'s View as pairs'));
  const choices = colourChoices.filter(choice => choice !== 'Realignment verdict' || Object.keys(state.realign.verdicts).length || s.colourBy === choice);
  const colour = displayRow('Colour by', menuOf('colourBy', 'Colour by', choices.map(v => [v, v])), 'What each read is, as its colour says')
    // The strand colours, which Strand and Fragment strand share, and a table of which each read takes under both.
    + (s.colourBy === 'Strand' || s.colourBy === 'Fragment strand' ? displayIndent(strandColour('forward', 'Forward') + strandColour('reverse', 'Reverse')
      + `<button class="info-mark plain" data-action="strands-info" title="Which colour each read takes under Strand and Fragment strand" aria-label="Which colour each read takes">${icon('info')}</button>`,
      s.colourBy === 'Fragment strand' ? 'Each read in its fragment\'s strand, which is R1\'s: R2 takes its mate\'s, so both mates are one colour, as IGV\'s first-of-pair strand. The strand colours are shared with Strand' : '') : '')
    + (s.colourBy === 'Insert size' ? displayIndent(`<span class="sentence">Small under <input type="number" min="1" value="${s.insertSmall}" data-setting="insertSmall" aria-label="Small under"> bp, large over <input type="number" min="1" value="${s.insertLarge}" data-setting="insertLarge" aria-label="Large over"> bp</span>`, 'Kept between launches') : '')
    + (key ? displayIndent(`<div class="colour-key">${key.map(([colour, meaning]) => `<div><span style="background:${colour}"></span>${escape(meaning)}</div>`).join('')}</div>`) : '')
    + displayRow('Shade by', menuOf('shadeBy', 'Shade by', SHADE_CHOICES.map(v => [v, v])), 'How sure each read\'s place is, whatever its colour, as IGV\'s Shade alignments by: paler as its MAPQ falls, its clips and bases with it, MAPQ 0 the palest shade of the read\'s own colour; or, low standing out, as it rises. Kept between launches')
    + (shading ? mapqStrip(s.shadeBy === 'Mapping quality, low stands out') : '')
    + `<hr class="card-rule"><div class="line"><span>Rules${infoMark(rulesHelp)}</span>${(s.tagRules as TagRule[]).length ? copyMark('Copy colour rules', () => (state.settings.tagRules as TagRule[]).map(ruleSummary).join('\n')) : ''}</div>`
    + (s.tagRules as TagRule[]).map(ruleRow).join('') + `<div class="line start"><button class="small" data-action="add-rule">${icon('plus')} Add Rule</button></div>`;
  const bases = displayRow('Bases', menuOf('bases', 'Bases', [['none', 'Off'], ['mismatch', 'Mismatches'], ['all', 'All']]),
      s.bases === 'none' ? 'Read sequence is not loaded: lowest memory, and no mismatches can be shown' : 'How much of each read\'s sequence is kept. Changing it reads the view again, because it changes what is stored.')
    + displayRow('Clips', `<select data-action="clips-choice" aria-label="Clips">${[['hidden', 'Hidden'], ['band', 'Band only'], ['mismatches', 'Mismatched bases'], ['all', 'Every base']].map(([value, text]) => `<option value="${value}"${(s.clips ? s.clipBases : 'hidden') === value ? ' selected' : ''}>${text}</option>`).join('')}</select>`,
      'What a soft clip shows, at every zoom. Hidden, its end is marked on the read')
    + displayRow('Letters', menuOf('mismatchStyle', 'Letters', [['both', 'Letter on colour'], ['letter', 'Letter only'], ['colour', 'Colour only']]), 'Applies once a letter fits. Zoomed out further, a mismatch is always a coloured block.')
    + displayRow('Depth', `<span class="sentence"><input type="text" id="allele-percent" class="mono narrow-box" inputmode="numeric" value="${s.allelePercent}" data-setting="allelePercent" data-take aria-label="Depth"> % of a column's quality colours it</span>`,
      'A depth column takes its bases\' colours where this share of its calls\' quality is another base: 20, as IGV, or lower to show rarer changes. Kept between launches')
    + displayRow('Insertions', `<select data-action="insertions-choice" aria-label="Insertions"><option value="marks"${s.expandInsertions ? '' : ' selected'}>Marks</option><option value="open"${s.expandInsertions ? ' selected' : ''}>Opened out</option></select>`,
      `Opened out: within ${grouped(INSERTION_SPAN_LIMIT)} bp, a site where as many reads insert as the boxes below say opens a column as wide as its longest insertion, up to 30 bases, in every track; reads draw their inserted bases there, and the rest leave it blank. Each such site has a dark purple mark at the foot of the depth histogram, a click on which opens or closes it alone, and a read's menu opens its own insertion, as wide as it is`)
    + displayIndent(`<span class="sentence">From <input type="text" id="insertion-reads" class="mono narrow-box" inputmode="numeric" value="${s.insertionReads}" data-setting="insertionReads" data-take aria-label="From this many reads"> reads and `
      + `<input type="text" id="insertion-percent" class="mono narrow-box" inputmode="numeric" value="${s.insertionPercent}" data-setting="insertionPercent" data-take aria-label="And this share of the depth"> % of the depth</span>`,
      'Where reads insert enough for a mark at the foot of the depth histogram, and, opened out, a column: at least this many reads, and this share of the depth there. Kept between launches')
    + displayIndent(toggleChip('shadeQuality', 'Fade low-quality bases', 'Low-quality base calls fade: Q5 and below faint, Q20 and above whole, as IGV draws them'));
  const more = coloursCards();
  return { body: card('Rows', rows) + card('Colour', colour) + card('Bases', bases)
      + `<details class="display-more" data-setting-open="displayShowsMore"${s.displayShowsMore ? ' open' : ''}><summary title="Textures, base colours and the clip band">MORE</summary>${more.body}</details>`,
    after: panel => { more.after(panel); drawMapqStrip(panel); } };
}
/**
 * Shade by's range on a strip, as the desktop's: the MAPQs of the reads in view as bars over the shade each takes, from 0
 * to an end of its own, 60 as BWA's go or 255 for STAR's, typed over, and the range's two ends on sliders under it.
 */
function mapqStrip(lowStandsOut: boolean) {
  const shade = state.settings.mapqShade;
  const end = (which: 'low' | 'high', label: string) => `<label class="strip-end"><span>${label}</span><input type="range" min="0" max="${shade.top}" step="1" value="${shade[which]}" data-mapq-end="${which}" aria-label="${label}"><span class="mono" data-mapq-value="${which}">${shade[which]}</span></label>`;
  return `<div class="mapq-strip"><canvas class="mapq-bars" aria-label="How many reads in view take each MAPQ"></canvas><canvas class="mapq-gradient" aria-hidden="true"></canvas>`
    + `<div class="strip-axis"><span class="mono">0</span><span class="dim small">MAPQ of the reads in view</span><input id="mapq-top" class="mono" data-mapq-shade="top" data-take inputmode="numeric" value="${shade.top}" aria-label="Where the strip ends" title="Where the strip ends: 60 for BWA's MAPQs, 255 for STAR's. Kept between launches"></div>`
    + end('low', lowStandsOut ? 'Full at' : 'Palest at') + end('high', lowStandsOut ? 'Palest at' : 'Full at') + '</div>';
}
/** The reads in view, over every BAM and both halves of a split: how many take each MAPQ, for Shade by's strip. */
interface FilterCounts { total: number; shown: number; duplicates: number; secondary: number; supplementary: number; unmappedMates: number; clipped: number; mappingQualities: number[] }
/** For the Filter panel, every read over the view, held or left out, by the kinds its choices name, null until counted. */
const inView = { key: '', mapq: new Array<number>(256).fill(0), counts: null as FilterCounts | null };
/** Reads by MAPQ from 0 to the strip's end, those above it counted at it. */
function mapqBins(counts: number[], top: number) {
  const end = Math.max(1, Math.min(255, top)), bins = counts.slice(0, end + 1);
  while (bins.length < end + 1) bins.push(0);
  bins[end] += counts.slice(end + 1).reduce((sum, count) => sum + count, 0);
  return bins;
}
function drawMapqStrip(panel: ParentNode = document) {
  const bars = panel.querySelector<HTMLCanvasElement>('.mapq-bars'), strip = panel.querySelector<HTMLCanvasElement>('.mapq-gradient');
  if (!bars || !strip) return;
  const holder = bars.parentElement!, padding = getComputedStyle(holder), s = state.settings, palette = theme(s), top = Math.max(1, s.mapqShade.top);
  const width = Math.max(100, holder.clientWidth - parseFloat(padding.paddingLeft) - parseFloat(padding.paddingRight));
  const counts = mapqBins(inView.mapq, top), ctx = surface(bars, width, 24), step = width / counts.length;
  // On a log scale, so a few reads placed with doubt show beside thousands placed once.
  const most = Math.log(1 + Math.max(1, ...counts));
  ctx.fillStyle = palette.coverage;
  counts.forEach((count, mapq) => { if (!count) return; const height = Math.max(1, 24 * Math.log(1 + count) / most); ctx.fillRect(mapq * step, 24 - height, Math.max(1, step - 1), height); });
  const shades = surface(strip, width, 8), fill = shades.createLinearGradient(0, 0, width, 0), colour = s.colours.forward ?? defaultColours.forward;
  for (let mapq = 0; ; mapq = Math.min(top, mapq + Math.max(1, Math.floor(top / 24)))) { fill.addColorStop(mapq / top, shadedAt(colour, mapq, s, palette.background)); if (mapq >= top) break; }
  shades.fillStyle = fill; shades.fillRect(0, 0, width, 8);
}
let inViewTimer: ReturnType<typeof setTimeout> | undefined;
/**
 * The reads in view, asked of each BAM's window once the view rests, as the desktop counts them away from drawing: their
 * MAPQs for Shade by's strip while it shades, and the Filter panel's counts. Over a deep window a count takes milliseconds.
 */
function refreshInView() {
  if ($('#inspector').hidden || !(state.panel === 'filter' || state.panel === 'display' && state.settings.shadeBy !== 'None')) return;
  clearTimeout(inViewTimer);
  inViewTimer = setTimeout(() => attempt(async () => {
    const bams = state.sources.filter(source => source.kind === 'bam' && !source.demo), panes = state.compare ? ['main', 'compare'] : ['main'];
    const key = `${formatLocus(state.locus)}|${state.compare ? formatLocus(state.compare) : ''}|${bams.flatMap(source => panes.map(pane => trackViews.get(`${source.id}:${pane}`)?.held?.seq ?? -1)).join(',')}`;
    if (key === inView.key) return;
    inView.key = key;
    const total = new Array<number>(256).fill(0);
    const counts: FilterCounts = { total: 0, shown: 0, duplicates: 0, secondary: 0, supplementary: 0, unmappedMates: 0, clipped: 0, mappingQualities: new Array<number>(256).fill(0) };
    let counted = false;
    for (const source of bams) for (const pane of panes) {
      const { result } = await rpc<{ mapq: number[]; counts: FilterCounts } | null>('in-view', { ...sourceInput(source), sourceID: source.id, pane, ...region(pane) });
      if (!result) continue;
      result.mapq.forEach((count, mapq) => { total[mapq] += count; });
      for (const kind of ['total', 'shown', 'duplicates', 'secondary', 'supplementary', 'unmappedMates', 'clipped'] as const) counts[kind] += result.counts[kind];
      result.counts.mappingQualities.forEach((count, mapq) => { counts.mappingQualities[mapq] += count; });
      counted = true;
    }
    if (inView.key !== key) return;
    inView.mapq = total; inView.counts = counted ? counts : null;
    if (state.panel === 'filter') renderPanel(); else drawMapqStrip();
  }), 60);
}

// Colour rules, each a row as the desktop's: on or off, what it picks as an expression, and its colour, the swatch while
// none is written.
const hexOf = (rule: TagRule) => '#' + [rule.red, rule.green, rule.blue].map(value => Math.round(Math.max(0, Math.min(1, Number(value) || 0)) * 255).toString(16).padStart(2, '0')).join('');
/** What the engine says of each rule: what is wrong with its expressions, and the colour a written colour stands for. */
let ruleHelp: { problems: (string | null)[]; swatches: (string | null)[]; for: string } | null = null;
function ruleRow(rule: TagRule, index: number) {
  const tint = rule.colourExpression?.trim() ?? '', known = ruleHelp?.for === JSON.stringify(state.settings.tagRules) ? ruleHelp : null;
  if (!known) queueMicrotask(() => attempt(checkRules));
  const problem = known?.problems[index], swatch = known?.swatches[index];
  return `<div class="rule-row" data-rule="${index}"><div class="line start"><input type="checkbox" data-rule-field="enabled"${rule.enabled ? ' checked' : ''} aria-label="Use this rule">`
    + `<input id="rule-when-${index}" class="mono rule-when" data-rule-field="whenExpression" data-take value="${escape(whenOf(rule))}" placeholder="NM >= 3 and !SA" spellcheck="false" aria-label="What the rule picks">`
    + `<button class="plain" data-remove-rule="${index}" title="Remove the rule" aria-label="Remove the rule">${icon('xmark')}</button></div>`
    // A written colour that is one colour shows as one, and one worked out from each read as none.
    + `<div class="line start rule-colour"><small class="dim">colour</small>`
    + (!tint ? `<input type="color" data-rule-field="colour" value="${hexOf(rule)}" title="Choose the colour">` : swatch ? `<span class="rule-swatch" style="background:${escape(swatch)}"></span>` : '')
    + `<input id="rule-tint-${index}" class="mono rule-tint" data-rule-field="colourExpression" data-take value="${escape(rule.colourExpression ?? '')}" placeholder="or orange, #ff8000, heat(scale(NM, 0, 8))" spellcheck="false" aria-label="The rule's colour"></div>`
    + (problem ? `<p class="small amber">${escape(problem)}</p>` : '') + '</div>';
}
async function checkRules() {
  const rules = state.settings.tagRules, key = JSON.stringify(rules);
  if (ruleHelp?.for === key) return;
  const { result } = await rpc<{ problems: (string | null)[]; swatches: (string | null)[] }>('tag-rules', { rules });
  ruleHelp = { ...result, for: key };
  if (state.panel === 'display') renderPanel();
}
/** A rule's box or swatch taken. A box taken as it already reads changes nothing, so a saved rule keeps its tag and sign. */
function changeRule(index: number, field: string, value: string | boolean) {
  const rules = structuredClone(state.settings.tagRules) as TagRule[], rule = rules[index]; if (!rule) return;
  if (field === 'whenExpression' && value === whenOf(rule) || field === 'colourExpression' && value === (rule.colourExpression ?? '')) return;
  if (field === 'colour') { const hex = String(value); [rule.red, rule.green, rule.blue] = [1, 3, 5].map(at => parseInt(hex.slice(at, at + 2), 16) / 255); }
  else (rule as any)[field] = value;
  setting('tagRules', rules); renderPanel();
}

// Structural variants: an SV caller's VCF, its events listed, each opened where both its ends show.
const sortKeysByShape = ['Start position', 'Strand', 'Soft clip', 'Pair orientation', 'Junction evidence', 'Base at the line'];
function structuralPanel(): PanelParts {
  const s = state.settings, all = state.variantFiles.flatMap(file => file.variants), columns = svColumns(themeMode(s)), active = state.activeVariant;
  const matching = filtered(all.filter(variant => svMatches(variant, state.svSearch) && (!state.svPass || isPass(variant.filter))), columns, state.svTable);
  const rows = sorted(matching, columns, state.svTable, byQuality);
  const pinned = `<div class="pinned-row">${picker('groupBy', 'GROUP READS', ['None', 'Junction evidence', 'Clipped side'].map(v => [v, v]))}${chip('colour-groups', 'Colour', s.colourBy === 'Group', 'Colour each read by its group')}</div>`
    + `<div class="pinned-row">${picker('sortKey', 'SORT', sortKeysByShape.map(v => [v, v]))}<button class="panel-close" data-action="sort-again" title="Sort again at the line, or the centre of the view, where it is now (⇧⌘R)">${icon('refresh')}</button></div>`;
  const filters = Object.values(state.svTable.only).filter(values => values.length).length + Object.keys(state.svTable.least).length;
  const body = pathBox('sv-path', 'An SV caller\'s VCF: Esvee, GRIDSS or Manta. A gs:// one is read with your gcloud login.')
    + loadedFiles(state.variantFiles.map(file => ({ name: shownName(file.path), detail: `${grouped(file.count)} ${file.structural ? (file.count === 1 ? 'SV' : 'SVs') : (file.count === 1 ? 'variant' : 'variants')}`, close: `variants:${file.path}` })))
    + (active ? card(placeShown(active.label), svDetails(active) + `<p class="dim small">${escape(qualitySaid(active))} · ${escape(active.filter)}</p>`) : '')
    + (!all.length ? '<p class="muted">Open... picks a VCF on this Mac; the box takes one in a bucket, at a URL or on a path.</p>'
      : `<div class="search-row"><input id="sv-search" type="search" value="${escape(state.svSearch)}" placeholder="Type, chr, chr:pos or chr:start-end" title="A type such as DEL, a chromosome, an end within a kilobase of chr:pos, or one in chr:start-end" spellcheck="false" autocomplete="off">${chip('sv-pass', 'PASS', state.svPass, 'Only variants whose FILTER is PASS')}</div>`
      + `<p class="count-line" title="Every one is listed, in the order the table is sorted. Click a heading to sort by it, or filter to narrow them.">${grouped(rows.length)} of ${grouped(all.length)}, ${orderSaid(state.svTable, columns)}</p>`
      + tableLinks('sv', state.svTable.hidden.length, filters)
      + tableHTML('sv', rows, columns, state.svTable, { id: eventKey, active: variant => variant === active,
        tooltip: variant => `${placeShown(variant.label)} · ${breakendPlace(variant.start)}${variant.end ? ` to ${breakendPlace(variant.end)}` : ''}` }));
  return { body, pinned, trailing: '<button class="small" data-action="open-variants" title="Choose an SV caller\'s VCF">Open…</button>' };
}
const tableLinks = (name: string, hidden: number, filters: number) => (hidden || filters) ? `<p class="table-links">${hidden ? `${counted(hidden, 'column')} hidden · <button class="link" data-action="table-show-all" data-table-name="${name}">show all</button>` : ''}`
  + `${hidden && filters ? ' · ' : ''}${filters ? `${counted(filters, 'column filter')} · <button class="link" data-action="table-clear-filters" data-table-name="${name}">clear</button>` : ''}</p>` : '';

// Fusions: Isofox's, or one made up here, each opened across the split with the fragments reaching both ends picked out.
const madeDraft = { upGene: '', upPlace: '', upOrientation: 1, downGene: '', downPlace: '', downOrientation: -1 };
function fusionsPanel(): PanelParts {
  const columns = fusionColumns(), all = state.fusions, active = state.activeFusion;
  const matching = filtered(all.filter(fusion => fusionMatches(fusion, state.fusionSearch) && (!state.fusionPass || isPassing(fusion) || fusion.filter === FABRICATED)), columns, state.fusionTable);
  const rows = sorted(matching, columns, state.fusionTable, (a, b) => b.total - a.total);
  const filters = Object.values(state.fusionTable.only).filter(values => values.length).length + Object.keys(state.fusionTable.least).length;
  const made = all.some(fusion => fusion.filter === FABRICATED);
  const body = (state.making ? newFusionCard() : '')
    + pathBox('fusion-path', 'An Isofox fusions.tsv or pass_fusions.tsv. A gs:// one is read with your gcloud login.')
    + loadedFiles(state.fusionsFile || made ? [{ name: state.fusionsFile ? shownName(state.fusionsFile) : 'Made up here', detail: counted(all.length, 'fusion'), close: 'fusions' }] : [])
    + (active ? activeFusionCard(active) : '')
    + (!all.length ? '<p class="muted">Give an Isofox fusions.tsv or pass_fusions.tsv above, or Open one on this Mac.</p>'
      : `<div class="search-row"><input id="fusion-search" type="search" value="${escape(state.fusionSearch)}" placeholder="Gene, chr, chr:pos or chr:start-end" title="A gene, a chromosome, a fusion end within a kilobase of chr:pos, or one in chr:start-end" spellcheck="false" autocomplete="off">${chip('fusion-pass', 'PASS', state.fusionPass, 'Only fusions that pass Isofox\'s filters')}</div>`
      + `<p class="count-line">${grouped(matching.length)} of ${grouped(all.length)}</p>`
      + tableLinks('fusions', state.fusionTable.hidden.length, filters)
      + tableHTML('fusions', rows, columns, state.fusionTable, { id: fusion => fusion.id, active: fusion => fusion.id === active?.id, dividers: true }));
  return { body, trailing: `<button class="small${state.making ? ' on' : ''}" data-action="new-fusion" title="Make up a fusion to look for in the BAMs">New…</button><button class="small" data-action="open-fusions" title="Choose an Isofox fusions.tsv or pass_fusions.tsv">Open…</button>` };
}
function newFusionCard() {
  const end = (label: string, side: 'up' | 'down') => `<div class="fusion-form-row"><span class="end-label">${label}</span><input id="made-${side}-gene" data-made="${side}Gene" placeholder="gene" value="${escape(madeDraft[`${side}Gene`])}" spellcheck="false">`
    + `<input id="made-${side}-place" class="mono" data-made="${side}Place" placeholder="chr:position" value="${escape(madeDraft[`${side}Place`])}" spellcheck="false">`
    + `<select data-made="${side}Orientation"><option value="1"${madeDraft[`${side}Orientation`] === 1 ? ' selected' : ''}>keeps left ⟩</option><option value="-1"${madeDraft[`${side}Orientation`] === -1 ? ' selected' : ''}>⟨ keeps right</option></select></div>`;
  const unreadable = [madeDraft.upPlace, madeDraft.downPlace].some(text => text && !typedPlace(text)), ready = !!typedPlace(madeDraft.upPlace) && !!typedPlace(madeDraft.downPlace);
  return card('New fusion', end('UP', 'up') + end('DOWN', 'down') + `<p class="dim small" id="made-hint"${unreadable ? '' : ' hidden'}>Give each end as chr:position, as chr2:42,296,000.</p>`
    + `<div class="button-row end"><button class="small" data-action="cancel-fusion">Cancel</button><button class="small default" data-action="add-fusion" id="add-fusion"${ready ? '' : ' disabled'}>Add</button></div>`,
    infoMark('Made up here, not called by Isofox. It is listed as MADE and opened across the split, and each BAM\'s fragments reaching both ends are counted as for a called one.'));
}
function activeFusionCard(fusion: Fusion) {
  const bams = state.sources.filter(source => source.kind === 'bam' && !source.demo), supported = fusion.split + fusion.realigned;
  return card(fusionTitle(fusion), fusionEnd('UP', fusion.up, supported) + fusionEnd('DOWN', fusion.down, supported)
    + `<p class="dim small">split ${fusion.split} · realigned ${fusion.realigned} · discordant ${fusion.discordant} · ${fusion.total} in all${isPassing(fusion) ? '' : ` · ${escape(fusion.filter)}`}</p>`
    + (!state.fusionSupport ? '<p class="dim small">Finding the fragments that reach both breakends...</p>'
      : bams.map(source => state.fusionSupport![source.id] === undefined ? '' : `<p class="small" data-sensitive title="Fragments with a read in both halves: split reads, discordant pairs and reads spliced across. Isofox's realigned fragments sit on one side only, so are not among them.">${escape(nameOf(source))}: ${counted(state.fusionSupport![source.id], 'fragment')} here reach both breakends</p>`).join(''))
    // The read's name whole, on a line of its own, Pin read under it: cut short beside the button, it hid what tells one read
    // from the next. Lit among the fusion's fragments is not pinned.
    + (fusion.readId ? `<div class="fusion-read"><code data-sensitive>${escape(fusion.readId)}</code>${copyMark('Copy read name', () => fusion.readId ?? '')}</div>`
      + `<div class="line start">${state.focusName === fusion.readId ? '<button class="small" data-action="unpin-fusion-read" title="Lets the read go back to its place in the pile">Unpin read</button>' : '<button class="small" data-action="pin-fusion-read" title="Pins the read Isofox took this fusion from, as searching it does">Pin read</button>'}</div>` : ''));
}

// Tracks: tables whose rows name places, each laid out by a column picker.
function tracksPanel(): PanelParts {
  const tables = state.tracks.map((track, index) => ({ track, index })).filter(({ track }) => !isVariantTrack(track));
  const selected = state.selectedFeature ? state.tracks[state.selectedFeature.track] : undefined, row = selectedFeatureRow;
  return { trailing: '<button class="small" data-action="open-table" title="Choose a TSV, CSV or BED whose rows name places on the genome">Open…</button>',
    body: pathBox('table-path', 'A TSV, CSV or BED whose rows name places, such as Esvee\'s junctions. A gs:// one is read with your gcloud login.')
      + loadedFiles(tables.map(({ track, index }) => ({ name: trackName(track) === shownName(track.path) ? trackName(track) : `${trackName(track)} · ${shownName(track.path)}`, detail: track.count !== undefined ? counted(track.count, 'feature') : '', close: `track:${index}` })))
      + (selected && row ? card(`${row.place}${row.label ? ` · ${row.label}` : ''}`, row.fields.map(([heading, value]) => field(heading, value)).join(''), copyMark('Copy the row', () => row.fields.map(([heading, value]) => `${heading}\t${value}`).join('\n'))) : '')
      + (!tables.length ? '<p class="muted">Give a table above, or Open one on this Mac, then pick what places and labels its rows.</p>' : '') };
}
/** The feature last clicked, its row read for the Tracks panel's card. */
let selectedFeatureRow: { place: string; label: string; fields: [string, string][] } | null = null;

// Coverage: depth over the view, the calls at a base, each exon's depth, the spliced reads, and reads per chromosome.
interface CoverageView { id: string; name: string; depth: Depth | null; gene: Depth | null; geneID?: string; junctions: Junction[]; profile: number[]; view: Locus }
/** The gene the Coverage panel's gene card is of, by id, while it is in view: picked from its menu when several are. */
let pickedGene: string | null = null;
/** Each gene in view once, in the gene track's order: a gene drawn with several transcripts is listed with each. */
const genesInView = () => { const seen = new Set<string>(); return (paneViews.get('main')?.shownGenes ?? []).map(line => line.gene).filter(gene => !seen.has(gene.id) && !!seen.add(gene.id)); };
/** The gene card's gene: the one picked while it is in view, else the one over the middle of the view, else the first. */
function coverageGene(genes = genesInView()) {
  const view = state.locus, middle = Math.floor((view.start + view.end) / 2) + 1;
  return genes.find(gene => gene.id === pickedGene) ?? genes.find(gene => gene.start <= middle && middle <= gene.end) ?? genes[0];
}
/** A gene's whole span within the view, introns and all. A gene's ends count from 1, both in it. */
const geneSpan = (gene: GeneInfo, view: Locus): Locus => ({ contig: view.contig, start: Math.max(view.start, gene.start - 1), end: Math.min(view.end, gene.end) });
const coverageData = { key: '', views: [] as CoverageView[], at: null as { place: string; counted: { name: string; counts: BaseCounts }[] } | null,
  exonsKey: '', exons: null as { name: string; exons: ExonDepth[]; problem?: string }[] | null, hovered: null as string | null };
/** What was measured of the BAMs still open and of a place still on screen: once the view has gone elsewhere, it is not this view's. */
const coverageViews = () => coverageData.views.filter(({ id, view }) => bamSources().some(bam => bam.id === id)
  && view.contig === state.locus.contig && view.start < state.locus.end && state.locus.start < view.end);
function coveragePanel(): PanelParts {
  const s = state.settings, bams = bamSources(), thresholds: number[] = s.coverageDepths;
  const views = coverageViews().filter(view => view.depth);
  const gene = exonGene(), measured = gene && coverageData.exonsKey === exonsKey(gene) ? coverageData.exons : null, several = bams.length > 1;
  const heading = (name: string) => several ? `<p class="bam-heading" data-sensitive>${escape(name)}</p>` : '';
  const inView = views.length ? card('This view', views.map(view => heading(view.name) + fieldRows(depthRows(view.depth!, thresholds))).join('')
    + `<label class="line start dim" title="The depths each BAM's share of bases is given at, kept between launches">Depths <input id="coverage-depths" class="mono" placeholder="1, 10, 20, 30" value="${escape(thresholds.join(', '))}" spellcheck="false"></label>`,
    infoMark('Depth over the bases in view, as the coverage track counts it: the reads the Filter panel shows, duplicates left out unless they show. A view too wide for reads has none.')) : '';
  const at = coverageData.at?.counted.length ? card(`At ${coverageData.at.place}`, coverageData.at.counted.map(entry => heading(entry.name) + fieldRows(countRows(entry.counts))).join(''),
    infoMark('What the reads call at the base last under the pointer, or at the middle of the view: each base, forward and reverse apart, a deletion over it and an insertion just after it, from the reads the Filter panel shows. The depth counts the bases and the deletions.')) : '';
  const sashimiViews = coverageViews().filter(view => view.junctions.length);
  const strand = s.sashimiStrand as SashimiStrand, minimum = Math.max(1, s.sashimiMinimum);
  const shownJunctions = (view: CoverageView) => view.junctions.map((junction): [Junction, number] => [junction, junctionReads(junction, strand)]).filter(([, reads]) => reads >= minimum);
  const sashimi = sashimiViews.length ? card('Sashimi', `<div class="line"><label class="stepper" title="Leaves out junctions fewer reads cross">At least <input id="sashimi-minimum" type="number" min="1" max="100000" value="${minimum}"> ${minimum === 1 ? 'read' : 'reads'}</label>`
      + `<span class="segmented" title="Junctions of reads on either strand, or on one, by the strand of the first of each pair">${(['Both', '+', '−'] as SashimiStrand[]).map(value => `<button class="${strand === value ? 'on' : ''}" data-action="sashimi-strand" data-value="${value}">${value}</button>`).join('')}</span></div>`
      + sashimiViews.map((view, index) => { const junctions = shownJunctions(view); return heading(view.name) + `<canvas class="sashimi" data-sashimi="${index}"></canvas>`
        + (junctions.length ? `<div class="junction-list" data-sashimi-list="${index}">${sashimiList(junctions, strand)}</div>` : `<p class="dim small">No junction has ${minimum} or more reads${strand === 'Both' ? '' : ' on that strand'}.</p>`); }).join(''),
    infoMark('The spliced reads in view, as a sashimi plot draws them: the coverage, and each junction as an arc from one exon to the next, thicker for more reads and labelled with how many cross it, from the reads the Filter panel shows. A read\'s strand is its pair\'s first read\'s, the strand a stranded library\'s transcript is on. A click on a junction in the list goes to it.')
    + copyMark('Copy sashimi', () => ['bam\tcontig\tintron_start\tintron_end\tlength\treads\tforward\treverse', ...sashimiViews.flatMap(view => shownJunctions(view).map(([junction, reads]) =>
      [view.name, view.view.contig, junction[0] + 1, junction[1], junction[1] - junction[0], reads, junction[2], junction[3]].join('\t')))].join('\n'))) : '';
  const exons = gene ? card(`Exons of ${gene.gene.name}`, `<label class="stepper" title="The depth an exon's share of bases is given at, and below 95% of which its depth shows amber">Share at <input id="exon-depth" type="number" min="1" max="10000" value="${Number(s.exonDepth) || 20}">× or more</label>`
      + (!measured ? `<p class="dim small">Measuring ${gene.transcript.exons.length} exons...</p>`
        : measured.map(entry => heading(entry.name) + (entry.problem ? `<p class="small amber" data-sensitive>Could not measure this BAM: ${escape(entry.problem)}</p>` : exonRows(entry.exons, s.exonDepth))).join('')),
    infoMark(`Each exon of ${gene.transcript.name}, the transcript the gene track draws: its mean depth and the share of its bases at ${s.exonDepth}x or more, by the reads the Filter panel shows, measured over the exons themselves, in view or not. A click on an exon goes to it.`)) : '';
  const charts = bams.length ? bams.map(source => {
    const bars = state.coverage[source.id];
    return heading(nameOf(source)) + (bars ? chromosomeChart(bars, source.id) : `<p class="dim small">${state.coverageWorking ? 'Reading the index...' : 'Press Refresh.'}</p>`);
  }).join('') : '<p class="dim small">Open a BAM to see its coverage.</p>';
  return { trailing: `${state.coverageWorking ? '<span class="spinner"></span>' : ''}${infoMark('Mapped reads on each chromosome, counted straight from the index, so no record is read. Other adds up every other contig on the reference: alts, decoys, unplaced scaffolds and HLA. Unmapped is the reads that did not align. Hover a bar for its count.')}<button class="small" data-action="survey-coverage">Refresh</button>`,
    body: inView + coverageGeneCard() + at + sashimi + exons + `<div class="charts">${charts}</div>`,
    after: panel => {
      const palette = theme(s), colours = { forward: s.colours.forward ?? defaultColours.forward, reverse: s.colours.reverse ?? defaultColours.reverse };
      const transcripts = (paneViews.get('main')?.shownGenes ?? []).filter(line => line.transcript?.mane !== 'MANE Plus Clinical').flatMap(line => line.transcript ? [line.transcript] : []);
      panel.querySelectorAll<HTMLCanvasElement>('canvas.sashimi').forEach(canvas => {
        const view = sashimiViews[Number(canvas.dataset.sashimi)];
        drawSashimi(canvas, view.view, view.profile, shownJunctions(view), transcripts, Math.max(200, canvas.parentElement!.clientWidth), palette, colours, strand);
      });
    } };
}
/** One gene's depth over its whole span in view, introns and all, from the reads already read, as the desktop's gene card. */
function coverageGeneCard() {
  const genes = genesInView(), gene = coverageGene(genes), views = coverageViews().filter(view => view.gene && view.geneID === gene?.id);
  if (!gene || !views.length) return '';
  const span = geneSpan(gene, state.locus), thresholds: number[] = state.settings.coverageDepths, several = views.length > 1;
  return card('Gene in view', (genes.length > 1 ? `<label class="picker"><span>Gene</span><select data-action="coverage-gene" aria-label="Gene">${genes.map(candidate => `<option value="${escape(candidate.id)}"${candidate.id === gene.id ? ' selected' : ''}>${escape(candidate.name)}</option>`).join('')}</select></label>` : field('Gene', gene.name))
      + `<p class="dim small">${grouped(span.end - span.start)} of its ${grouped(gene.end - gene.start + 1)} bp in view</p>`
      + views.map(view => (several ? `<p class="bam-heading" data-sensitive>${escape(view.name)}</p>` : '') + fieldRows(depthRows(view.gene!, thresholds))).join(''),
    infoMark('Depth over the gene\'s whole span in view, introns and all, as the coverage track counts it, from the reads already read: nothing is read again. With several genes in view, pick one.'));
}
/** The gene the exon card is of: the one over the middle of the view, else the first in it, with the transcript its track draws. */
function exonGene() {
  const view = state.locus, middle = Math.floor((view.start + view.end) / 2) + 1;
  const lines = (paneViews.get('main')?.shownGenes ?? []).filter(line => !line.gene.imgt && line.transcript) as (GeneLine & { transcript: TranscriptInfo })[];
  return lines.find(line => line.gene.start <= middle && middle <= line.gene.end) ?? lines[0];
}
let coverageTimer: ReturnType<typeof setTimeout> | undefined;
/** The Coverage panel's view, base and exons, worked out again once the view settles. */
function refreshCoveragePanel() {
  if (state.panel !== 'coverage' || $('#inspector').hidden) return;
  clearTimeout(coverageTimer);
  coverageTimer = setTimeout(() => attempt(async () => {
    measureExons();
    const view = state.locus, bams = bamSources(), s = state.settings;
    const pointed = state.pointed && (state.pointed.contig === view.contig && view.start <= state.pointed.position && state.pointed.position < view.end ? 'main'
      : state.compare && state.pointed.contig === state.compare.contig && state.compare.start <= state.pointed.position && state.pointed.position < state.compare.end ? 'compare' : null);
    const position = pointed ? state.pointed!.position : Math.floor((view.start + view.end) / 2), pane = pointed ?? 'main';
    const held = bams.map(source => trackViews.get(`${source.id}:main`)?.held?.seq ?? -1).join(',');
    const gene = coverageGene(), span = gene && geneSpan(gene, view);
    const key = `${formatLocus(view)}|${held}|${s.coverageDepths.join(',')}|${pane}:${position}|${state.version}|${gene?.id ?? ''}`;
    if (key === coverageData.key) return;
    coverageData.key = key;
    if (view.end - view.start > READ_SPAN_LIMIT) { coverageData.views = []; coverageData.at = null; renderPanel(); return; }
    const views: CoverageView[] = [], counted: { name: string; counts: BaseCounts }[] = [];
    for (const source of bams) {
      const { result } = await rpc<{ depth: Depth | null; gene: Depth | null; junctions: Junction[]; profile: number[] } | null>('coverage-view', { ...sourceInput(source), sourceID: source.id, pane: 'main', ...view, thresholds: s.coverageDepths, columns: 360,
        ...(span && span.end > span.start ? { gene: [span.start, span.end] } : {}) });
      if (result) views.push({ id: source.id, name: nameOf(source), depth: result.depth, gene: result.gene ?? null, geneID: gene?.id, junctions: result.junctions, profile: result.profile, view });
      const counts = (await rpc<BaseCounts | null>('counts', { ...sourceInput(source), sourceID: source.id, pane, position })).result;
      if (counts) counted.push({ name: nameOf(source), counts });
    }
    if (coverageData.key !== key) return;
    coverageData.views = views; coverageData.at = { place: `${(pane === 'main' ? view : state.compare!).contig}:${shown(position)}`, counted };
    renderPanel();
  }), 150);
}
/** What the exon card's numbers are of: a transcript, by the filter and the depth, in the BAMs open. */
const exonsKey = (gene: { transcript: TranscriptInfo }) =>
  [gene.transcript.name, state.locus.contig, JSON.stringify(rules().filter), state.settings.exonDepth, ...bamSources().map(source => source.id)].join('|');
/** Each BAM's exons of the gene the card is of, measured over the exons themselves, or why they could not be. */
async function measureExons() {
  const gene = exonGene(), key = gene ? exonsKey(gene) : '', contig = state.locus.contig;
  if (key === coverageData.exonsKey) return;
  coverageData.exonsKey = key; coverageData.exons = null; renderPanel();
  if (!gene) return;
  const exons = [...gene.transcript.exons].sort((a, b) => a[0] - b[0]).map(([rank, start, end]) => [rank, start, end]);
  const measured: { name: string; exons: ExonDepth[]; problem?: string }[] = [];
  for (const source of bamSources()) {
    const one = await rpc<ExonDepth[]>('exon-depths', { ...sourceInput(source), contig, exons, atLeast: state.settings.exonDepth, rules: rules() })
      .then(reply => ({ exons: reply.result }), error => ({ exons: [], problem: error.message as string }));
    // Another gene, BAM or filter is being measured by now, and landing after it, these would show as its exons.
    if (coverageData.exonsKey !== key) return;
    measured.push({ name: nameOf(source), ...one });
  }
  coverageData.exons = measured; renderPanel();
}
let coverageSurveys = 0;
/** Mapped reads per chromosome for each BAM, from its index alone. One whose index cannot be read keeps no other from being counted. */
async function surveyCoverage() {
  const bams = bamSources(); if (!bams.length) return;
  const survey = ++coverageSurveys; state.coverageWorking = true; renderPanel();
  for (const source of bams) {
    await rpc<{ bars: ChromosomeBar[] }>('coverage', sourceInput(source)).then(reply => { state.coverage[source.id] = reply.result.bars; }, error => { if (!unwanted(error)) toast(error.message); });
    // A later one, of the BAMs open by then, has started.
    if (survey !== coverageSurveys) return;
  }
  state.coverageWorking = false; renderPanel();
}

// Selection: reads command clicked, one record each or with their mates, to pin, copy, realign or export.
type NamedRead = RecordName & { source: Source };
const readKey = (read: NamedRead) => `${read.source.id}:${recordKey(read)}`;
const selectionKey = (read: NamedRead) => state.settings.selectionGrabsMates ? `${read.source.id}:${read.hash}` : readKey(read);
/** How many reads are selected, or records when they are picked one by one: one picked in two BAMs once. */
const pickedCount = () => new Set([...state.selected.values()].map(read => state.settings.selectionGrabsMates ? read.hash : recordKey(read))).size;
/** Where a selected read was seen: its own start, and with mates its mate's, once its record has been read. */
const placesPicked = (read: InspectedRead): [string, number][] => [[read.contig, read.position],
  ...(state.settings.selectionGrabsMates && read.mateContig && (read.matePosition ?? -1) >= 0 && !(read.flag & 8) ? [[read.mateContig, read.matePosition!] as [string, number]] : [])];
/** Names of selected reads not yet known, and where their mates align, read in batches per BAM and contig, as the desktop loads them. */
let namesLoading = 0, namesRead: Promise<unknown> = Promise.resolve();
const namesAsked = new Set<string>();
const unnamed = () => [...state.selected.entries()].filter(([key, read]) => !read.name && !read.source.demo && !namesAsked.has(key));
/** Done once every read selected by now has been asked for, by this call or one before it. */
const loadSelectedNames = () => { const run = namesRead.catch(() => {}).then(readSelectedNames); namesRead = run; return run; };
async function readSelectedNames() {
  const missing = unnamed(); if (!missing.length) return;
  for (const [key] of missing) namesAsked.add(key);
  namesLoading = missing.length; renderPanel();
  try {
    for (const group of Object.values(groupBy(missing.map(([, read]) => read), read => `${read.source.id}\t${read.contig}`))) {
      // No more a request than the engine takes in one.
      for (let from = 0; from < group.length; from += 2000) {
        const asked = group.slice(from, from + 2000);
        const { result } = await rpc<({ name: string; mate: [string, number] | null } | null)[]>('names', { ...sourceInput(group[0].source), contig: group[0].contig,
          picks: asked.map(read => [read.hash, read.position, read.flag, read.cigarHash ?? 0]) });
        result.forEach((found, at) => { if (found) Object.assign(asked[at], { name: found.name, mateContig: found.mate?.[0] ?? null, matePosition: found.mate?.[1] ?? -1 }); });
      }
    }
  } finally { namesLoading = 0; if (state.panel === 'selection') renderPanel(); }
}
/**
 * Takes reads one by one, or with their mates and other alignments. What is picked is kept across the switch, as the
 * desktop keeps it: records become their reads, and reads the records of them in view, in either half. A read with none
 * in view is let go, and said.
 */
async function setGrabsMates(grabs: boolean) {
  if (grabs === state.settings.selectionGrabsMates) return;
  const picked = [...state.selected.values()], kept = new Map<string, InspectedRead>();
  if (grabs) { for (const read of picked) { const key = `${read.source.id}:${read.hash}`; if (!kept.has(key)) kept.set(key, read); } }
  else for (const [id, group] of Object.entries(groupBy(picked, read => read.source.id))) {
    const names = new Map(group.map(read => [read.hash, read.name]));
    for (const view of trackViews.values()) {
      if (view.source.id !== id || !view.data) continue;
      // The engine has the view's every row, the page those near the ones on screen.
      const held = view.source.demo ? null : (await rpc<{ picks: ViewPick[] } | null>('view-picks', { sourceID: id, pane: view.pane, hashes: [...names.keys()] })).result;
      const records = held ? held.picks.map(([contig, hash, position, flag, cigarHash, end]) => ({ contig, hash, position, flag, cigarHash, end }))
        : view.data.columns.hash.flatMap((hash, index) => names.has(hash) ? [recordAt(view.data!, index)] : []);
      for (const record of records) kept.set(readKey({ source: view.source, ...record }), { source: view.source, ...record, name: names.get(record.hash) });
    }
  }
  const letGo = new Set(picked.map(read => `${read.source.id}:${read.hash}`)).size - new Set([...kept.values()].map(read => `${read.source.id}:${read.hash}`)).size;
  state.selected = kept; setting('selectionGrabsMates', grabs); renderPanel();
  if (picked.length) toast(`${grouped(pickedCount())} selected${letGo > 0 ? `, ${counted(letGo, 'read')} not in view let go` : ''}`);
}
/** A record as `view-picks` names it: contig, name's hash, start, flag, CIGAR's hash and end. */
type ViewPick = [string, string, number, number, number, number];
function selectionPanel(): PanelParts {
  const s = state.settings, selected = [...state.selected.entries()], names = () => [...new Set(selected.map(([, read]) => read.name ?? read.hash))].join('\n');
  if (!namesLoading && unnamed().length) queueMicrotask(() => attempt(loadSelectedNames));
  return { trailing: selected.length ? `${copyMark('Copy all read names', names)}<button class="small" data-action="clear-selection">Clear</button>` : '',
    body: `<label class="check" title="Off, a command click takes the one record clicked; on, the read with its mate and its other alignments, as they share its name. Switched, what is picked is kept: on, each record becomes its read, and off, each read its records in view."><input type="checkbox" data-action="grab-mates"${s.selectionGrabsMates ? ' checked' : ''}>With mates and supplementaries</label>`
      + '<div class="line start"><button class="small" data-action="collect-mates">Open Unmapped Mates Window…</button></div>'
      + (!selected.length ? '<p class="muted">Command click reads to collect them here.</p>'
        : `<div class="line"><strong class="small">${counted(selected.length, s.selectionGrabsMates ? 'read' : 'record')}</strong><button class="small" data-action="pin-selection" title="Pins every selected read at once, so a collected set can be inspected together">Pin All</button></div>`
        + (namesLoading ? `<p class="dim small">Loading ${counted(namesLoading, 'read name')}…</p>` : '')
        + selected.map(([key, read]) => `<div class="selection-row"><div><div class="read-name" data-sensitive>${escape(read.name ?? read.hash)}</div><small class="dim" data-sensitive>${escape(read.contig)}:${shown(read.position)} · ${escape(nameOf(read.source))}</small></div>`
          + `${copyMark('Copy name', () => read.name ?? read.hash)}<button class="panel-close" data-remove-selection="${escape(key)}" aria-label="Remove" title="Remove">${icon('xmark')}</button></div>`).join('')) };
}

// The desktop's parked panels, Trace, Multimap, Homology and Aggregate: on the rail once Settings asks for them, as the
// desktop keeps their code for their return.
const parked = ['trace', 'multimap', 'homology', 'aggregate'];
const bamSources = () => state.sources.filter(source => source.kind === 'bam' && !source.demo);

/** Everywhere a read aligned, in every BAM open, the Filter panel applied, as the desktop's Trace panel lists it. */
async function buildTrace(name: string) {
  if (!bamSources().length) throw new Error('Open a BAM to find reads by name');
  const trace: NonNullable<AppState['trace']> = { name, sources: {}, working: true };
  state.trace = trace; renderPanel();
  try {
    for (const source of bamSources()) {
      const { result } = await rpc('trace', { ...sourceInput(source), name, sourceID: source.id, pane: 'main', rules: rules() });
      if (state.trace !== trace) return;
      trace.sources[source.id] = { label: nameOf(source), entries: result.entries, hidden: result.hidden ?? 0, partial: result.partial.length > 0 };
      renderPanel();
    }
  } finally { if (state.trace === trace) { trace.working = false; renderPanel(); } }
}
function tracePanel(): PanelParts {
  const trace = state.trace, found = trace ? Object.entries(trace.sources).filter(([, source]) => source.entries.length) : [];
  if (!trace || !found.length) {
    return { body: `<p class="muted">${trace?.working ? `Looking for ${escape(trace.name)}…` : 'Search a read name to see every place it aligned.'}</p>`
      + (state.read?.name && !trace?.working ? `<div class="line start"><button class="chip toggle on" data-action="trace-read" title="${escape(state.read.name)}">Trace the Read in the Read Pane</button></div>` : '') };
  }
  const hidden = Object.values(trace.sources).reduce((sum, source) => sum + source.hidden, 0), touched = contigsTouched(Object.values(trace.sources));
  return { trailing: trace.working ? '<span class="spinner"></span>' : '',
    body: `<div class="line start trace-name"><strong class="mono" data-sensitive>${escape(trace.name)}</strong>${copyMark('Copy read name', () => trace.name)}</div>`
      + (touched.length > 1 ? `<p class="dim small">Spans ${escape(touched.join(', '))}</p>` : '')
      + found.map(([id, source]) => card(source.label, traceRows(id, source.entries, index => copyMark('Copy locus', () => `${source.entries[index].contig}:${shownNumber(source.entries[index].start)}`)), '').replace('<h3>', '<h3 class="name" data-sensitive>')).join('')
      + (hidden ? `<p class="dim small" title="Secondary or supplementary alignments, or ones below its MAPQ, as the Filter panel has them">${grouped(hidden)} more hidden by the Filter panel</p>` : '')
      + (Object.values(trace.sources).some(source => source.partial) ? '<p class="dim small">No read-name index yet for every BAM, so those show what is in view</p>' : '') };
}
function goTrace(id: string, index: number) {
  const entry = state.trace?.sources[id]?.entries[index]; if (!entry) return;
  for (const view of trackViews.values()) view.scroll.scrollTop = 0;
  jump(traceLocus(entry, Math.max(1200, state.locus.end - state.locus.start)));
}

/** The reads Multimap lists: those command clicked, else the one open in the Read pane, and any names dropped on it. */
function multimapSubjects() {
  const reads = new Map<string, string | null>();
  for (const read of state.selected.values()) if (!read.source.demo && !reads.has(read.hash)) reads.set(read.hash, read.name ?? null);
  if (!reads.size && state.read?.name && !state.read.source.demo) reads.set(state.read.hash, state.read.name);
  for (const name of state.multimap.names) reads.set(nameHash(name), name);
  return [...reads].map(([hash, name]) => ({ hash, name }));
}
let multimapAsked = 0, multimapIsolated = false, multimapCount = -1;
/** Every alignment of each read, in each BAM, the bwa alternatives too when XA is on, gathered off the view's engine. */
async function loadMultimap() {
  const reads = multimapSubjects(), bams = bamSources(), mm = state.multimap, asked = ++multimapAsked;
  multimapCount = state.selected.size;
  if (!reads.length || !bams.length) { mm.rows = []; mm.working = false; renderPanel(); return; }
  mm.working = true; renderPanel();
  try {
    const rows = new Map(reads.map(read => [read.hash, { hash: read.hash, name: read.name ?? read.hash, entries: [] } as MultimapRow]));
    for (const source of bams) {
      // Where the view holds each read, for a BAM with no read-name index.
      const data = trackViews.get(`${source.id}:main`)?.data, seen = new Map<string, [string, number][]>();
      if (data) for (let i = 0; i < data.columns.start.length; i++) { const hash = data.columns.hash[i]; if (rows.has(hash)) seen.set(hash, [...(seen.get(hash) ?? []), [data.locus.contig, data.columns.start[i]]]); }
      const { result } = await rpc<{ hash: string; name: string | null; entries: Omit<MultimapEntry, 'source'>[] }[]>('multimap', { ...sourceInput(source),
        reads: reads.map(read => ({ hash: read.hash, ...(read.name ? { name: read.name } : {}), places: seen.get(read.hash) ?? [] })), alternatives: mm.alternatives });
      if (asked !== multimapAsked) return;
      for (const read of result) {
        const row = rows.get(read.hash); if (!row) continue;
        if (read.name && row.name === row.hash) row.name = read.name;
        row.entries.push(...read.entries.map(entry => ({ ...entry, source: source.id })));
      }
    }
    mm.rows = [...rows.values()].filter(row => row.entries.length);
    if (multimapIsolated && state.focusMode === 'isolate') isolateMultimap(true);
  } finally { if (asked === multimapAsked) { mm.working = false; renderPanel(); } }
}
/** Isolate in the main view, limited to the reads listed. */
function isolateMultimap(on: boolean) {
  multimapIsolated = on;
  if (!on) return clearFocus();
  state.pinned = state.multimap.rows.map(row => row.hash); state.focusMode = 'isolate'; state.focusName = null; state.version++;
  updateChrome(); scheduleDraw(true); renderPanel();
}
const multimapIsolating = () => state.focusMode === 'isolate' && state.pinned.length > 0;
function multimapPanel(): PanelParts {
  const mm = state.multimap, bams = bamSources(), ids = bams.map(source => source.id), label = (id: string) => { const bam = bams.find(source => source.id === id); return bam ? nameOf(bam) : id; };
  const rows = ranked(mm.rows, ids), shownRows = mm.differences ? rows.filter(row => isDisagreement(row.verdict)) : rows;
  const controls = `<div class="button-row multimap-controls">${chip('multimap-isolate', 'Only these reads', multimapIsolating(), 'Grey out every other read in the main view')}`
    + (ids.length > 1 ? chip('multimap-differences', 'Differences', mm.differences, 'Only reads the BAMs placed differently') : '')
    + chip('multimap-alternatives', 'XA', mm.alternatives, 'Include bwa alternative hits from the XA tag') + '<span class="spacer"></span>'
    + (mm.working ? '<span class="spinner"></span>' : '') + `<button class="small" data-action="multimap-refresh"${mm.working ? ' disabled' : ''}>Refresh</button>`
    + (mm.rows.length ? '<button class="small" data-action="multimap-clear">Clear</button>' : '') + '</div>';
  if (!mm.rows.length) return { pinned: controls, body: '<div class="panel-empty multimap-drop">Command click reads, or drop read names here.</div>', after: acceptNames };
  const summary = `<div class="multimap-summary">${tally(mm.rows, ids).map(([verdict, count]) => `<span class="capsule"><i class="dot ${verdictColour[verdict]}"></i>${count} ${escape(verdict)}</span>`).join('')}`
    + (ids.length === 1 ? '<small class="dim">One BAM loaded, so these rank by ambiguity. Load a second to compare.</small>' : '') + '</div>';
  const cell = (row: MultimapRow, id: string) => {
    const entry = primaryIn(row, id), supplementaries = supplementaryCount(row, id);
    return `<div class="source-cell"><small class="dim" data-sensitive>${escape(label(id).toUpperCase())}</small>`
      + (entry ? `<button class="link mono" data-multimap-go="${escape(row.hash)}:${row.entries.indexOf(entry)}">${escape(entry.contig)}:${shown(entry.position - 1)}</button>`
        + `<small class="dim">MQ ${entry.mapq}  ${entry.reverse ? '-' : '+'}${supplementaries ? `  +${supplementaries} supp` : ''}</small>` : '<span class="red small">not here</span>') + '</div>';
  };
  const detail = (row: MultimapRow) => '<div class="multimap-detail">' + placesOf(row).map(({ first, group }) => `<div class="place-row"><button class="link mono" data-multimap-go="${escape(row.hash)}:${row.entries.indexOf(first)}">${escape(first.contig)}:${shown(first.position - 1)}</button>`
    + ids.map(id => { const mine = group.filter(entry => entry.source === id); return `<code class="${mine.length ? '' : 'dim'}" title="${escape(label(id))}" data-sensitive>${escape(mine.length ? placeMark(mine) : '–')}</code>`; }).join('')
    + `<small class="dim cigar">${cigarHTML(first.cigar)}</small></div>`).join('') + '</div>';
  const block = ({ row, verdict, spread }: ReturnType<typeof ranked>[number]) => {
    const open = mm.expanded.includes(row.hash);
    return `<div class="multimap-row${isDisagreement(verdict) ? ` flagged ${verdictColour[verdict]}` : ''}"><div class="line start">`
      + `<button class="disclosure" data-multimap-toggle="${escape(row.hash)}" aria-label="${open ? 'Hide' : 'Show'} every place">${icon(open ? 'down' : 'right')}</button>`
      + `<span class="capsule verdict ${verdictColour[verdict]}">${escape(verdict)}</span><span class="read-name mono" data-sensitive title="${escape(row.name)}">${escape(row.name)}</span>${copyMark('Copy read name', () => row.name)}<span class="spacer"></span>`
      + (verdict === 'moved' && spread > 0 ? `<small class="dim">${grouped(spread)} bp apart</small>` : '') + `<small class="dim">${distinctPlaces(row)} place(s)</small>`
      + `<button class="panel-close" data-multimap-remove="${escape(row.hash)}" title="Drop this read from the list" aria-label="Drop">${icon('xmark')}</button></div>`
      + `<div class="source-cells">${ids.map(id => cell(row, id)).join('')}</div>${open ? detail(row) : ''}</div>`;
  };
  return { pinned: controls + summary, body: shownRows.map(block).join('') || '<p class="muted">Every read agreed across the loaded BAMs.</p>', after: acceptNames };
}
/** Read names dropped as text, from a spreadsheet, a log or another tool: added to the list. */
function acceptNames(panel: HTMLElement) {
  panel.ondragover = event => { if (event.dataTransfer?.types.includes('text/plain') && !event.dataTransfer.types.includes('Files')) { event.preventDefault(); panel.classList.add('drop-target'); } };
  panel.ondragleave = () => panel.classList.remove('drop-target');
  panel.ondrop = event => {
    const names = namesIn(event.dataTransfer?.getData('text/plain') ?? ''); panel.classList.remove('drop-target');
    if (!names.length) return;
    event.preventDefault(); event.stopPropagation();
    state.multimap.names = [...new Set([...state.multimap.names, ...names])];
    attempt(loadMultimap);
  };
}
/** Goes to a placement; an XA one, which has no record there, is drawn as a ghost over the pileup. */
function goMultimap(hash: string, index: number) {
  const row = state.multimap.rows.find(candidate => candidate.hash === hash), entry = row?.entries[index]; if (!row || !entry) return;
  if (entry.kind !== 'XA') {
    state.ghost = null; const span = state.locus.end - state.locus.start;
    jump({ contig: entry.contig, start: Math.max(0, entry.position - 1 - Math.floor(span / 2)), end: entry.position - 1 + Math.ceil(span / 2) });
    return;
  }
  showGhost({ name: row.name === row.hash ? '' : row.name, contig: entry.contig, position: entry.position, cigar: entry.cigar, reverse: entry.reverse, origin: 'XA' });
}
/** Shows a candidate placement and goes to it, padded so the read has context around it rather than filling the view. */
function showGhost(ghost: Ghost) {
  state.ghost = ghost;
  const length = referenceSpan(ghost.cigar), span = Math.max(400, length * 4), centre = ghost.position - 1 + Math.floor(length / 2);
  jump({ contig: ghost.contig, start: Math.max(0, centre - Math.floor(span / 2)), end: centre + Math.floor(span / 2) });
  log('info', 'ghost', `${ghost.origin} placement shown`); updateChrome(); scheduleDraw(true);
}
/** Where a view's first row starts: a ghost on screen takes a row of its own above the pile, so a placement that is not
 * in the file never covers a read that is. */
function readsTop(view: TrackView) {
  const ghost = state.ghost, shown = region(view.pane);
  if (!ghost || ghost.contig !== shown.contig) return TOP_INSET;
  const start = ghost.position - 1;
  return start + referenceSpan(ghost.cigar) > shown.start && start < shown.end ? TOP_INSET + state.settings.rowHeight + 4 : TOP_INSET;
}
function ghostFor(view: TrackView) {
  const ghost = state.ghost; if (!ghost || readsTop(view) === TOP_INSET) return undefined;
  return { start: ghost.position - 1, end: ghost.position - 1 + referenceSpan(ghost.cigar), reverse: ghost.reverse, hash: ghost.name ? nameHash(ghost.name) : '' };
}

/** Microhomology at the junctions the read open in the Read pane crosses, from its supplementary alignments. */
let homologyRead = '';
async function analyseHomology() {
  const read = state.read, h = state.homology;
  if (!read) { h.message = 'No read selected'; renderPanel(); return; }
  homologyRead = readKey(read);
  h.working = true; renderPanel();
  try {
    const { result } = await rpc<{ junctions: number; results: HomologyResult[] }>('homology', { ...readInput(read.source, read), window: h.window });
    h.results = result.results; h.junctions = result.junctions;
    h.message = result.junctions ? `${result.results.length} junction(s), window ${h.window} bp` : 'This read has no supplementary alignment, so it crosses no junction.';
  } catch (error) { h.results = []; h.junctions = null; h.message = error.message; throw error; }
  finally { h.working = false; renderPanel(); }
}
function homologyPanel(): PanelParts {
  const h = state.homology, read = state.read;
  // Beside the pileup it follows the read open, as the desktop's docked panel analyses each read chosen.
  if (read && !read.source.demo && !h.working && homologyRead !== readKey(read)) queueMicrotask(() => attempt(analyseHomology));
  return { pinned: `<div class="line homology-controls"><span class="dim small">Window</span><label class="stepper"><input type="number" min="10" max="200" step="10" value="${h.window}" data-homology-window aria-label="Window in bases"> bp</label>`
      + `<span class="spacer"></span>${h.working ? '<span class="spinner"></span>' : ''}<button class="small" data-action="homology-analyse">Analyse</button></div>`
      + (h.message ? `<p class="dim small">${escape(h.message)}</p>` : ''),
    body: h.results.length ? h.results.map(result => homologyBlock(result, copyMark('Copy homology', () => result.sequence))).join('')
      : `<div class="panel-empty">${!read ? 'Select a read with a supplementary alignment, then press Analyse.' : 'No junctions found. This read has no supplementary alignment.'}</div>` };
}

/** What the reads command clicked have in common, or every read in view when none are, in the first BAM, as the desktop's Aggregate. */
async function computeAggregate() {
  const source = bamSources()[0]; if (!source) throw new Error('Open a BAM first');
  const hashes = [...new Set([...state.selected.values()].map(read => read.hash))], view = state.locus;
  state.aggregateWorking = true; renderPanel();
  try {
    const { result } = await rpc<Aggregate>('aggregate', { ...sourceInput(source), ...(hashes.length ? { hashes } : {}), contig: view.contig, start: view.start, end: view.end,
      supplementary: true, secondary: true });
    state.aggregate = result;
    if (!result.reads) log('warning', 'aggregate', 'Nothing to aggregate: no reads matched. With nothing command clicked it covers the reads in view.');
  } catch (error) { state.aggregate = null; throw error; }
  finally { state.aggregateWorking = false; renderPanel(); }
}
function aggregatePanel(): PanelParts {
  const selection = state.selected.size > 0, view = state.locus;
  const inView = [...trackViews.values()].filter(track => track.pane === 'main' && track.data?.locus.contig === view.contig).reduce((sum, track) => {
    const c = track.data!.columns; let count = 0;
    for (let i = 0; i < c.start.length; i++) if (c.start[i] < view.end && c.end[i] > view.start) count++;
    return sum + count;
  }, 0);
  const sentence = selection ? `${counted(state.selected.size, state.settings.selectionGrabsMates ? 'read' : 'record')} command clicked` : `${counted(inView, 'read')} in view, ${displayLocus(view, baseOffset())}`;
  return { trailing: `${state.aggregateWorking ? '<span class="spinner"></span>' : ''}<button class="small" data-action="aggregate-compute"${state.aggregateWorking ? ' disabled' : ''}>Compute</button>`,
    body: `<div class="scope-banner"><strong class="small">${selection ? 'Selection' : 'View'}</strong><code class="dim">${escape(sentence)}</code></div>`
      + (state.aggregate?.alignments ? aggregateCards(state.aggregate)
        : '<p class="muted">Command click reads, then press Compute. With nothing selected it summarises everything in view.</p>') };
}

// Check for Updates and Load Genome: what the server allows, asked once.
let serverInfo: ServerInfo | undefined;
/** When this session's Google token was given, on a shared server; the token itself is held only by its engines. */
let googleToken: string | null = null;
/** Whether the tunnel script that shared it renews it, while its window is open. */
let googleRenewed = false;
/** The command that prints a person's Google access token, written out to copy, as the token boxes say to run it. */
const tokenCommand = `<div class="command-copy"><code>gcloud auth print-access-token</code><button type="button" class="copy" data-copy-command="gcloud auth print-access-token" title="Copy the command, to run in Terminal" aria-label="Copy the command">${icon('copy')}</button></div>`;
/** A person's own Google token, on a shared server: passed to this session's engines and kept nowhere else. */
async function giveGoogleToken(value: string) {
  if (!value) throw new Error('Paste an access token: in Terminal, gcloud auth print-access-token');
  const { result } = await rpc<{ given: boolean }>('credentials', { accessToken: value });
  googleToken = result.given ? new Date().toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' }) : null;
  googleRenewed = false;
}
/**
 * The Google token a tunnel script's Share step gave, which a shared server holds for this browser for under an hour,
 * or for as long as the script's window renews it: the code it opened REX with is traded for it, and every session
 * this browser opens takes it too, so links open BAMs without a paste. The token never reaches the page.
 */
async function takeBrowserToken(claim: string) {
  const reply = await server<{ given: boolean; claimed?: boolean; at?: number; renews?: boolean }>('/api/browser-token', claim ? { claim } : {});
  if (claim && !reply.claimed) toast('The token the tunnel shared was taken or had expired: share it again, or paste one in Settings, Google Cloud');
  if (!reply.given) return;
  googleToken = new Date(reply.at ?? Date.now()).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
  googleRenewed = reply.renews === true;
  log('info', 'token', reply.claimed ? `The Google token the tunnel shared is in place for this browser, ${googleRenewed ? `renewed while the tunnel's window is open` : 'for under an hour'}` : 'This session took the Google token the tunnel shared');
}
async function server<T>(path: string, body?: unknown): Promise<T> {
  await sessionReady;
  const response = await fetch(path, { method: 'POST', headers: { 'X-REX-Token': token, ...(body === undefined ? {} : { 'Content-Type': 'application/json' }) },
    ...(body === undefined ? {} : { body: JSON.stringify(body) }) }), reply = await response.json().catch(() => ({}));
  if (!response.ok) { sessionEnded(reply); throw new Error(reply.error ?? `The server did not answer (${response.status})`); }
  return reply as T;
}
/** On a shared server what an export or slice writes waits in the session's folder, and is handed over once, as a download. */
async function downloadWritten(written: string) {
  await sessionReady;
  const name = written.split('/').pop() ?? '';
  const response = await fetch('/api/download', { method: 'POST', headers: { 'Content-Type': 'application/json', 'X-REX-Token': token }, body: JSON.stringify({ name }) });
  if (!response.ok) throw new Error((await response.json().catch(() => ({}))).error ?? `The download did not arrive (${response.status})`);
  const link = document.createElement('a'); link.href = URL.createObjectURL(await response.blob()); link.download = name; link.click();
  setTimeout(() => URL.revokeObjectURL(link.href), 60_000);
}
const hostedServer = () => !!serverInfo?.hosted;
/** As Sparkle's check: the newest release the feed lists, against this copy's. */
async function checkForUpdates() {
  $('#updates-body').innerHTML = '<p class="muted">Checking…</p>'; $('#updates-dialog').showModal();
  try {
    const reply = await server<{ current: string | null; newest: string; newer: boolean; download: string | null; notes: string | null }>('/api/updates');
    const link = (href: string | null, text: string) => href && /^https?:\/\//.test(href) ? `<a class="chip" href="${escape(href)}" target="_blank" rel="noopener noreferrer">${escape(text)}</a>` : '';
    $('#updates-body').innerHTML = reply.newer
      ? `<h2>A new version of REX is available</h2><p>REX ${escape(reply.newest)} is available. You have ${reply.current ? `REX ${escape(reply.current)}` : 'a development copy'}.</p><div class="button-row">${link(reply.download, 'Download')}${link(reply.notes, 'Release Notes')}</div>`
      : `<h2>You're up to date</h2><p>REX ${escape(reply.current ?? reply.newest)} is the newest version available.</p>`;
    log('info', 'updates', reply.newer ? `REX ${reply.newest} is available` : 'Up to date');
  } catch (error) { $('#updates-body').innerHTML = `<h2>Update check failed</h2><p>${escape(error.message)}</p>`; failed('updates', error); }
}
/**
 * Desktop REX's Load Genome, and its Load Genome from URL, as IGV's: a gs:// FASTA or the folder it is in, a signed URL with
 * its .fai's own signed URL, or a FASTA on the server's disk with its .fai beside it, in place of the reference, when the
 * server allows it. The dialog opens on the gs:// genome remembered for the open BAM's build.
 */
function loadGenome() {
  if (!capabilities?.customGenomes) {
    toast('This server keeps to its reference and HMF\'s GRCh37 and GRCh38 for now. Start it with --custom-genomes to load another FASTA.');
    return;
  }
  const build = bamSources()[0]?.meta.build, remembered = build ? (state.settings.rememberedGenomes as Record<string, string>)[build] : undefined;
  $('#genome-url').value = remembered ?? ''; $('#genome-index').value = ''; $('#genome-google-token').value = ''; $('#genome-status').hidden = true;
  updateGenomeDialog(); $('#genome-dialog').showModal(); $('#genome-url').focus();
}
function updateGenomeDialog() {
  const url = String($('#genome-url').value).trim(), cloud = url.startsWith('gs://'), web = /^https?:\/\//.test(url), signed = web && url.includes('?');
  // On a shared server a bucket opens only with the person's own token, asked for here as the Open dialog asks for it.
  const asksToken = cloud && hostedServer() && !googleToken;
  $('#genome-cloud-note').hidden = !cloud || asksToken;
  setText($('#genome-cloud-text'), hostedServer() ? 'Opens with the Google token this session was given. A folder is looked in for a FASTA with its .fai beside it.'
    : 'Opens with your gcloud login. A folder is looked in for a FASTA with its .fai beside it.');
  $('#genome-token').hidden = !asksToken; $('#genome-index-field').hidden = !web;
  $('#genome-load').disabled = !url || signed && !String($('#genome-index').value).trim() || asksToken && !String($('#genome-google-token').value).trim();
}
for (const id of ['#genome-url', '#genome-index', '#genome-google-token']) $(id).addEventListener('input', updateGenomeDialog);
$('#genome-form').addEventListener('submit', (event: SubmitEvent) => {
  event.preventDefault();
  const url = String($('#genome-url').value).trim(), index = String($('#genome-index').value).trim(), box = $('#genome-google-token') as HTMLInputElement, button = $('#genome-load');
  if (button.disabled) return;
  button.disabled = true; button.textContent = 'Loading…';
  attempt(async () => {
    try {
      if (!$('#genome-token').hidden) { await giveGoogleToken(box.value.trim()); box.value = ''; }
      await loadGenomeFrom(url, index || undefined); $('#genome-dialog').close();
    } finally { $('#genome-status').hidden = true; button.textContent = 'Load'; updateGenomeDialog(); }
  });
});
async function loadGenomeFrom(path: string, index?: string) {
  if (!capabilities) return;
  const { result } = await rpc<{ reference: string; contigs: number; build: number | null }>('load-genome', { reference: path, ...(index ? { referenceIndex: index } : {}) });
  capabilities.reference = { path: result.reference, index: index ?? null };
  // A gs:// genome is remembered for its build, the address as typed, a folder or the FASTA; a signed URL is a credential.
  if (path.startsWith('gs://') && result.build) setting('rememberedGenomes', { ...state.settings.rememberedGenomes, [result.build]: path });
  // Each BAM's reference is worked out again: one whose contigs are the genome's gets its bases from it.
  for (const source of bamSources()) source.meta = { ...source.meta, ...(await rpc('open', { ...sourceInput(source), at: formatLocus(state.locus) }).catch(() => ({ result: {} }))).result };
  for (const view of trackViews.values()) view.held = undefined;
  state.version++; log('info', 'genome', `Loaded ${shownName(result.reference)}: ${counted(result.contigs, 'contig')}${result.build ? `, GRCh${result.build}` : ''}`);
  // The Reference row says what it reads from, so the rows are laid out again.
  layout(); updateChrome(); renderPanel(); scheduleDraw(true);
}

// The Read pane's Realign: the read open, or a piece of it, asked of an aligner against one reference.
interface ReadHit { contig: string; position: number; end: number; mapq: number; cigar: string; reverse: boolean; kind: string; nm: number | null; as: number | null;
  matched: number; length: number; leftClip: number; rightClip: number; score: number; match: number; mismatch: number; ns: number; queryGaps: number; queryGapBases: number;
  targetGaps: number; targetGapBases: number }
interface ReadRealign { running: boolean; error: string; result: { hits: ReadHit[]; command: string; seconds: number; query: string } | null }
/** Each read's own, as another can be opened while it runs, the last 50 kept. */
const readRealigns = new Map<string, ReadRealign>();
function realignOf(read: NamedRead): ReadRealign {
  const key = readKey(read), kept = readRealigns.get(key) ?? { running: false, error: '', result: null };
  readRealigns.delete(key); readRealigns.set(key, kept);
  for (const [other, run] of readRealigns) { if (readRealigns.size <= 50) break; if (!run.running && other !== key) readRealigns.delete(other); }
  return kept;
}
/** Each piece of the read with its length, as the desktop's Sequence picker names them. */
function readPieces(read: InspectedRead): [string, number][] {
  const length = (read.sequence ?? '').length, left = read.leadingSoftClip ?? 0, right = read.trailingSoftClip ?? 0;
  return [['Full read', length], ['Aligned bases', Math.max(0, length - left - right)], ['Left clip', left], ['Right clip', right]];
}
function readRealignCard(read: InspectedRead) {
  if (read.source.demo || !read.sequence) return '';
  const s = state.settings, readRealign = realignOf(read), tool = realignTool();
  if (!state.realign.references.length) queueMicrotask(() => attempt(refreshReferences));
  const references = state.realign.references, chosen = references.find(reference => reference.path === s.realignReference) ?? references.find(reference => !reference.problem) ?? references[0];
  const piece = readPieces(read).find(([name]) => name === s.realignPiece) ?? readPieces(read)[0], building = chosen && state.realign.building.includes(`${chosen.path}|${tool}`);
  const result = readRealign.result;
  const sameProblem = chosen?.problem ? `<p class="small amber">${escape(chosen.problem)}</p>` + (chosen.canBuild ? `<div class="line start"><button class="small" data-build-index="${escape(chosen.path)}"${building ? ' disabled' : ''}>Build ${tool} Index</button>${building ? '<span class="spinner"></span>' : ''}</div><p class="dim small">Saved in REX's Alignment Indexes folder. A human genome can take an hour and tens of GB.</p>` : '') : '';
  const hitRow = (hit: ReadHit, index: number) => `<div class="hit-row"><div class="line"><button class="link mono" data-read-hit="${index}">${escape(hit.contig)}:${shown(hit.position - 1)}</button>`
    + (hit.contig === read.contig && Math.abs(hit.position - (read.position + 1)) < 50 ? '<span class="same-place">same place</span>' : '') + `<span class="spacer"></span><small class="dim">${escape(hit.kind)}</small></div>`
    + `<small class="dim">${[hit.reverse ? 'reverse' : 'forward', `MQ ${hit.mapq >= 0 ? hit.mapq : '-'}`, `${hit.matched}/${hit.length} bp`, hit.nm !== null ? `NM ${hit.nm}` : '', hit.as !== null ? `AS ${hit.as}` : ''].filter(Boolean).join('   ')}</small>`
    + `<code class="dim">${cigarHTML(hit.cigar)}${hit.leftClip ? `   LC ${hit.leftClip}` : ''}${hit.rightClip ? `   RC ${hit.rightClip}` : ''}</code></div>`;
  const table = (hits: ReadHit[]) => `<p class="dim tiny">Query, ${result!.query.length} bp</p><code class="query-text dim">${escape(result!.query)}</code><p class="dim tiny">Click a place to go to the alignment</p>`
    + `<div class="blat"><table><thead><tr>${['chr', 'start', 'end', 'strand', 'score', 'match', 'mis-match', 'rep. match', "N's", 'Q gap count', 'Q gap bases', 'T gap count', 'T gap bases', 'MAPQ', 'AS', 'from', 'CIGAR'].map(name => `<th>${name}</th>`).join('')}</tr></thead><tbody>`
    + hits.map((hit, index) => `<tr><td><button class="link mono" data-read-hit="${index}">${escape(hit.contig)}</button></td><td>${grouped(hit.position - 1)}</td><td>${grouped(hit.end - 1)}</td><td>${hit.reverse ? '-' : '+'}</td><td>${hit.score}</td><td>${hit.match}</td><td>${hit.mismatch}</td><td>-</td><td>${hit.ns}</td>`
      + `<td>${hit.queryGaps}</td><td>${hit.queryGapBases}</td><td>${hit.targetGaps}</td><td>${hit.targetGapBases}</td><td>${hit.mapq >= 0 ? hit.mapq : '-'}</td><td>${hit.as ?? '-'}</td><td>${escape(hit.kind)}</td><td>${cigarHTML(hit.cigar)}</td></tr>`).join('') + '</tbody></table></div>';
  return card('Realign', alignerControls(true)
    + (references.length ? `<label class="picker"><span>Reference</span><select data-action="read-reference">${references.map(reference => `<option value="${escape(reference.path)}"${reference === chosen ? ' selected' : ''}>${escape(shownName(reference.path))}</option>`).join('')}</select></label>` : '<p class="dim small">Add a reference in the Realign panel.</p>')
    + sameProblem
    + `<label class="picker"><span>Sequence</span><select data-setting="realignPiece">${readPieces(read).map(([name, length]) => `<option value="${name}"${name === piece[0] ? ' selected' : ''}>${name}, ${length ? `${length} bp` : 'none'}</option>`).join('')}</select></label>`
    + (tool === 'minimap2' ? '' : pairingControls(piece[0] === 'Full read'))
    + `<div class="line start"><button class="small" data-action="run-read-realign"${readRealign.running || !chosen || !!chosen.problem || !piece[1] ? ' disabled' : ''}>${icon('play')} Run ${tool}</button>${readRealign.running ? '<span class="spinner"></span>' : ''}<span class="spacer"></span>${result ? '<button class="small" data-action="clear-read-realign">Clear</button>' : ''}</div>`
    + (readRealign.error ? `<p class="small amber">${escape(readRealign.error)}</p>` : '')
    + (result ? `<div class="line dim small"><span>${counted(result.hits.length, 'hit')} in ${result.seconds.toFixed(2)}s</span><span class="segmented">${[['rows', 'Rows'], ['table', 'Table']].map(([value, label]) => `<button class="${s.realignStyle === value ? 'on' : ''}" data-action="read-realign-style" data-value="${value}">${label}</button>`).join('')}</span></div>`
      + (s.realignStyle === 'table' ? table(result.hits) : result.hits.map(hitRow).join('')) + `<code class="command dim">${escape(result.command)}</code>` : ''));
}
async function runReadRealign() {
  const read = state.read, s = state.settings; if (!read || read.source.demo) return;
  const references = state.realign.references, chosen = references.find(reference => reference.path === s.realignReference) ?? references.find(reference => !reference.problem), readRealign = realignOf(read);
  if (!chosen) { readRealign.error = `No reference here has a sound ${realignTool()} index.`; renderPanel(); return; }
  readRealign.running = true; readRealign.error = ''; readRealign.result = null; renderPanel();
  try {
    const { result } = await rpc<{ hits: ReadHit[]; command: string; seconds: number; query: string }>('realign-read', { ...readInput(read.source, read), tool: realignTool(), reference: chosen.path,
      piece: s.realignPiece, arguments: extraArguments(), reporting: s.reporting, minimumScore: s.realignMinScore,
      withMate: s.realignWithMate && s.realignPiece === 'Full read', sourceID: read.source.id });
    readRealign.result = result;
    log('info', 'realign', `${realignTool()} against ${shownName(chosen.path)}: ${counted(result.hits.length, 'hit')}`);
  } catch (error) { readRealign.error = error.message; throw error; }
  finally { readRealign.running = false; renderPanel(); }
}

// Realign: reads realigned against the references ticked, the pileup coloured by where each landed.
const tools = ['bwa-mem2', 'bwa', 'minimap2'];
const groupBy = <T>(items: T[], key: (item: T) => string) => { const groups: Record<string, T[]> = {}; for (const item of items) (groups[key(item)] ??= []).push(item); return groups; };
const verdictOrder = ['Nearby', 'Ambiguous, MAPQ 0', 'Same contig, far', 'Same contig, very far', 'Other contig'];
const verdictMeaning: Record<string, string> = { 'Nearby': 'Landed within 1 kb of where its read sits', 'Same contig, far': 'Landed 1 kb to 1 Mb from where its read sits',
  'Same contig, very far': 'Landed 1 Mb or more from where its read sits', 'Other contig': 'Landed on another contig', 'Ambiguous, MAPQ 0': 'MAPQ 0: as good in more than one place. Checked before the distance' };
/** The profile chosen: an aligner's own settings, or a saved one with its aligner and parameters. */
const activeProfile = () => (state.settings.alignerProfiles as { id: string; name: string; tool: string }[]).find(profile => profile.id === state.settings.alignerProfile);
/** The aligner a run uses: only ever one REX knows, whatever settings were saved. */
const realignTool = () => { const tool = activeProfile()?.tool ?? state.settings.alignerTool; return tools.includes(tool) ? tool : 'bwa-mem2'; };
const extraArguments = () => (state.settings.alignerArguments as Record<string, string>)[state.settings.alignerProfile || `default:${realignTool()}`] ?? '';
/**
 * The Read pane's Realign card's own, with bwa or bwa-mem2, as the desktop's: Min score, bwa's -T, with -k set to seed a
 * match that short, so a short soft clip is placed; and Use mate, the whole read aligned with its mate as a pair.
 */
function pairingControls(fullRead: boolean) {
  const s = state.settings;
  return `<label class="picker" title="bwa's -T, the lowest alignment score it reports, with -k set to seed a match that short. A base matched scores 1, so 20 places an exact 20 bp clip; one with a mismatch scores less and needs a lower number. 30 is bwa's own, which leaves short clips unplaced."><span>Min score</span>`
    + `<input type="text" class="mono narrow-box" inputmode="numeric" value="${s.realignMinScore}" data-setting="realignMinScore" data-take aria-label="Min score"></label>`
    + `<label class="check" title="${fullRead ? "Aligns the whole read with its mate as a pair: bwa scores a concordant pair up and can rescue a mate, taking the library's insert size from the proper pairs in view. Off, the read or its clip is placed alone." : 'Use mate aligns the whole read with its mate: choose Full read.'}">`
    + `<input type="checkbox" data-setting="realignWithMate"${s.realignWithMate && fullRead ? ' checked' : ''}${fullRead ? '' : ' disabled'}>Use mate</label>`;
}
/** The aligner, its profile and what it reports; on the Read pane's card without Min alignment score, which the card's Min score is there. */
function alignerControls(card = false) {
  const s = state.settings, profile = activeProfile(), r = s.reporting;
  const stepper = (key: string, label: string, min: number, max: number, step: number, flag: string, note: string) => `<label class="stepper" title="${escape(flag)}: ${escape(note)}">${escape(label)} <input type="number" data-reporting="${key}" min="${min}" max="${max}" step="${step}" value="${Number(r[key]) || 0}"><small class="dim mono">${escape(flag)}</small></label>`;
  return `<label class="picker"><span>Profile</span><select data-action="aligner-profile">${tools.map(tool => `<option value="default:${tool}"${!profile && s.alignerTool === tool ? ' selected' : ''}>${tool} settings</option>`).join('')}`
    + (s.alignerProfiles as { id: string; name: string }[]).map(saved => `<option value="${escape(saved.id)}"${profile?.id === saved.id ? ' selected' : ''}>${escape(saved.name)}</option>`).join('') + '</select></label>'
    + `<input id="aligner-arguments" class="mono" placeholder="Parameters" value="${escape(extraArguments())}" title="Additional aligner arguments, applied after the reporting options" spellcheck="false">`
    + (profile ? `<label class="picker"><span>Aligner</span><select data-action="profile-tool">${tools.map(tool => `<option${profile.tool === tool ? ' selected' : ''}>${tool}</option>`).join('')}</select></label>`
      + `<input id="profile-name" placeholder="Profile name" value="${escape(profile.name)}" spellcheck="false"><div class="line start"><button class="small" data-action="delete-profile">Delete Profile</button></div>` : '')
    + '<div class="line start"><button class="small" data-action="save-profile">Save as New Profile</button></div>'
    + '<p class="dim small">Shared by the Read pane and Realign library. Changing these settings changes both.</p><p class="dim small">BWA + TARS always uses bwa-mem2; select a bwa-mem2 profile to apply its reporting options there.</p>'
    + `<details class="reporting"><summary>REPORTING</summary><p class="dim small">A low MAPQ means the aligner found other places the read fits. These decide how many of them it reports.</p>`
    + stepper('xaHitLimit', 'XA hit limit', 1, 500, 5, '-h', 'bwa default 5, which reports none in a repeat') + stepper('xaHitLimitLowScore', 'XA limit, low score', 1, 1000, 50, '-h ,', 'bwa default 200')
    + stepper('maxSeedOccurrence', 'Max seed occurrence', 10, 20000, 500, '-c', 'bwa default 500') + (card ? '' : stepper('minimumScore', 'Min alignment score', 0, 200, 5, '-T', 'bwa default 30'))
    + `<label class="check"><input type="checkbox" data-reporting="allAlignments"${r.allAlignments ? ' checked' : ''}>Every alignment as its own record</label><small class="dim mono">-a. Otherwise the alternatives arrive folded into the XA tag.</small>`
    + `<label class="check"><input type="checkbox" data-reporting="expandTags"${r.expandTags ? ' checked' : ''}>Unfold XA and SA tags into hits</label>`
    + '<div class="button-row"><button class="small" data-action="bwa-defaults">bwa defaults</button><button class="small" data-action="rex-defaults">REX defaults</button></div></details>';
}
function realignPanel(): PanelParts {
  const s = state.settings, tool = realignTool(), result = state.realign, enabled: string[] = s.realignEnabled;
  const ready = result.references.filter(reference => enabled.includes(reference.path) && !reference.problem);
  const blocker = !ready.length ? `tick a reference ${tool} can use` : !(s.realignSources as string[]).length ? 'tick what to send' : '';
  // Same-named references told apart by as many of their folders as it takes.
  const hints = new Map<string, string>();
  for (const group of Object.values(groupBy(result.references, reference => reference.label))) {
    if (!group || group.length < 2) continue;
    const folders = group.map(reference => reference.path.split('/').slice(0, -1)), deepest = Math.max(...folders.map(folder => folder.length));
    for (let depth = 1; depth <= deepest; depth++) {
      const tails = folders.map(folder => folder.slice(-depth).join('/'));
      if (new Set(tails).size === tails.length || depth === deepest) { group.forEach((reference, at) => hints.set(reference.path, tails[at])); break; }
    }
  }
  const references = result.references.map(reference => {
    const on = enabled.includes(reference.path), building = result.building.includes(`${reference.path}|${tool}`);
    return `<div class="reference-row"><button class="tick${on ? ' on' : ''}" data-reference="${escape(reference.path)}" title="${escape(reference.path)}">${icon(on ? 'tick' : 'circle')}<span${on ? ' class="strong"' : ''}>${escape(reference.label)}</span>${hints.has(reference.path) ? `<small class="dim"><bdi>${escape(hints.get(reference.path)!)}</bdi></small>` : ''}</button>`
      + (reference.added ? `<button class="panel-close" data-remove-reference="${escape(reference.path)}" aria-label="Take it off the list" title="Take it off the list">${icon('xmark')}</button>` : '') + '</div>'
      + (!on ? '' : building ? `<p class="small"><span class="spinner"></span> Building ${tool} index…</p>`
        : reference.problem ? `<p class="small amber">${escape(reference.problem)}</p>` + (reference.canBuild ? `<button class="small" data-build-index="${escape(reference.path)}">Build ${tool} Index</button><p class="dim small">Saved in REX's Alignment Indexes folder. Human genome indexes can take an hour and tens of GB.</p>` : '')
        : reference.direct ? `<p class="dim small">minimap2 can use the FASTA directly, or keep an index for faster starts.</p><button class="small" data-build-index="${escape(reference.path)}">Build minimap2 Index</button>` : '');
  }).join('');
  const reads = Object.entries(groupBy(result.outcomes, outcome => outcome.hash)).map(([hash, outcomes]) => ({ hash, name: outcomes![0].name, verdict: result.verdicts[hash], outcomes: [...outcomes!].sort((a, b) => b.mapq - a.mapq) }))
    .sort((a, b) => verdictOrder.indexOf(b.verdict) - verdictOrder.indexOf(a.verdict) || a.name.localeCompare(b.name));
  const tallies = verdictOrder.map(verdict => [verdict, Object.values(result.verdicts).filter(found => found === verdict).length] as const).filter(([, count]) => count);
  const palette = theme(s);
  return { trailing: '<button class="small" data-action="align-sequence">Align Sequence…</button>' + (result.outcomes.length ? copyMark('Copy results as TSV', realignTable) + '<button class="small" data-action="clear-realign">Clear</button>' : ''),
    body: '<p class="dim small">Realigns reads against the ticked references, and colours the pileup by what they find.</p>'
      + card('Aligner profile', alignerControls())
      + card('References', (references || '<p class="dim small">Choose a reference FASTA to add it here.</p>')
        + '<form class="add-reference" data-path-form="reference-path"><input id="reference-path" placeholder="+ Add Another: /path/to/reference.fa" spellcheck="false" title="Choose another reference; its aligner index can be built here" data-sensitive></form>')
      + card('Send', `<div class="chips">${['Full read', 'Aligned bases', 'Left clip', 'Right clip'].map(source => `<button class="chip toggle${(s.realignSources as string[]).includes(source) ? ' on' : ''}" data-realign-source="${source}">${source}</button>`).join('')}</div>`
        + `<label class="line start dim small">Skip pieces under <input type="number" class="narrow mono" min="1" value="${Number(s.realignMinimum) || 20}" data-setting="realignMinimum"> bp</label>`,
        infoMark('Each ticked piece of every read goes as a query of its own. The full read and both clips make three per read, which is often what you want: the clips say where the read wanted to go, the full read where it settled. A short clip aligns anywhere and tells you nothing, and identical sequences are aligned once.'))
      + card('Run', `<label class="picker"><span>Reads</span><select data-setting="batchScope"><option value="view"${s.batchScope === 'view' ? ' selected' : ''}>Everything in view</option><option value="selection"${s.batchScope === 'selection' ? ' selected' : ''}>Command clicked reads</option></select></label>`
        + `<div class="line start"><button class="small" data-action="run-realign"${result.running || blocker ? ' disabled' : ''}>${icon('play')} Realign</button>${result.running ? '<span class="spinner"></span>' : blocker ? `<span class="dim small">${escape(blocker)}</span>` : ''}</div>`
        + (result.status ? `<p id="realign-status" class="dim small">${escape(result.status)}</p>` : ''))
      + (result.outcomes.length ? card('Verdicts', `<label class="check"><input type="checkbox" data-setting="onlyInteresting"${s.onlyInteresting ? ' checked' : ''}>Show only interesting reads</label><p class="dim small">Colour by is set to Realignment verdict, so the pileup shows this.</p>`
          + tallies.map(([verdict, count]) => `<div class="verdict-row" title="${escape(verdictMeaning[verdict])}"><span class="dot" style="background:${palette.verdicts[verdict]}"></span>${escape(verdict)}<span class="spacer"></span><code>${grouped(count)}</code></div>`).join(''),
          infoMark('Where each piece\'s best hit landed, against where its read sits now: nearby within 1 kb, far within 1 Mb, very far beyond, or on another contig. MAPQ 0 is checked first, as ambiguous.'))
        + card('Results', reads.slice(0, 60).map(read => `<div class="result-read"><span class="dot" style="background:${palette.verdicts[read.verdict]}"></span><code data-sensitive>${escape(read.name)}</code>${copyMark('Copy name', () => read.name)}</div>`
          + read.outcomes.slice(0, 6).map(outcome => `<button class="result-hit" data-hit="${escape(JSON.stringify({ contig: outcome.contig, position: outcome.position }))}"><small class="mono">${escape([outcome.mate, outcome.piece].filter(Boolean).join(' '))}</small><span>${escape(outcome.contig)}:${shown(outcome.position - 1)}</span><small>MQ ${outcome.mapq}</small><small class="dim">${escape(outcome.reference)}</small></button>`).join('')
          + (read.outcomes.length > 6 ? `<p class="dim small">${grouped(read.outcomes.length - 6)} more. Copy for the rest.</p>` : '')).join('')
          + (reads.length > 60 ? `<p class="dim small">Showing 60 of ${grouped(reads.length)}. Copy for the rest.</p>` : '')) : '') };
}
const realignTable = () => ['read\tmate\tpiece\treference\tcontig\tposition\tmapq\tcigar\tnm\tmatched\tquery\tverdict', ...state.realign.outcomes.map(outcome =>
  [outcome.name, outcome.mate, outcome.piece, outcome.reference, outcome.contig, outcome.position, outcome.mapq, outcome.cigar, outcome.nm ?? '', outcome.matched, outcome.query, outcome.verdict].join('\t'))].join('\n');
async function refreshReferences() {
  const s = state.settings;
  state.realign.references = (await rpc<RealignReference[]>('realign-references', { tool: realignTool(), references: s.realignReferences })).result;
  if (state.panel === 'realign') renderPanel();
}
/** The most reads a batch sends: each is read again by its place, which on a remote BAM is a round trip. */
const BATCH_LIMIT = 2000;
/**
 * The reads the batch covers in every BAM, as the desktop picks them, the first 2,000 of `total`: each end of each read
 * in view, or those command clicked, wherever they were, one picked with its mates at its mate's place too.
 */
async function realignPicks(): Promise<{ bams: (ReturnType<typeof sourceInput> & { picks: unknown[] })[]; sent: number; total: number }> {
  const selecting = state.settings.batchScope === 'selection', grabs = state.settings.selectionGrabsMates;
  const bams: (ReturnType<typeof sourceInput> & { picks: unknown[] })[] = [];
  let sent = 0, total = 0;
  if (selecting) { if (grabs) await loadSelectedNames(); }
  else if ([...trackViews.values()].some(view => view.pane === 'main' && view.pending)) throw new Error('The view is still loading. Realign once its reads show');
  for (const source of bamSources()) {
    const reads = [...state.selected.values()].filter(read => read.source.id === source.id);
    const inView = selecting || state.locus.end - state.locus.start > READ_SPAN_LIMIT ? null
      : (await rpc<{ total: number; picks: ViewPick[] } | null>('view-picks', { sourceID: source.id, pane: 'main', ...state.locus })).result;
    const picks: unknown[] = !selecting ? inView?.picks ?? [] : grabs ? reads.flatMap(read => placesPicked(read).map(([contig, position]) => [contig, read.hash, position]))
      : reads.map(read => [read.contig, read.hash, read.position, read.flag, read.cigarHash ?? 0]);
    const taken = picks.slice(0, BATCH_LIMIT - sent);
    total += inView?.total ?? picks.length; sent += taken.length;
    if (taken.length) bams.push({ ...sourceInput(source), picks: taken });
  }
  return { bams, sent, total };
}
async function runRealign() {
  const s = state.settings, result = state.realign;
  if (result.running) return;
  result.running = true; result.status = 'Finding the reads'; renderPanel();
  const started = performance.now(); let said = '', ticker: ReturnType<typeof setInterval> | undefined;
  try {
    const batch = await realignPicks();
    if (!batch.total) { result.status = s.batchScope === 'selection' ? 'Nothing selected. Command click some reads first.' : 'No reads in view.'; return; }
    const cut = batch.sent < batch.total ? `the first ${grouped(batch.sent)} of ${counted(batch.total, 'read')}` : '';
    said = result.status = `Realigning ${cut || counted(batch.total, 'read')}`; renderPanel();
    ticker = setInterval(() => { result.status = `${said}, ${Math.round((performance.now() - started) / 1000)} s`; const line = document.getElementById('realign-status'); if (state.panel === 'realign' && line) line.textContent = result.status; }, 1000);
    const references = result.references.filter(reference => s.realignEnabled.includes(reference.path) && !reference.problem).map(reference => reference.path);
    const { result: run } = await rpc<{ reads: number; queries: number; outcomes: RealignOutcome[]; failures: string[] }>('realign', { bams: batch.bams,
      tool: realignTool(), references, sources: s.realignSources, minimumLength: s.realignMinimum, arguments: extraArguments(), reporting: s.reporting });
    if (!run.queries) { result.status = run.reads ? `None of those ${counted(run.reads, 'read')} has a piece of ${s.realignMinimum} bp or more.` : 'None of those reads was found again.'; return; }
    // A read's verdict is the most interesting any of its pieces gave, since one clip landing elsewhere is the finding.
    const verdicts: Record<string, string> = {};
    for (const outcome of run.outcomes) if (!verdicts[outcome.hash] || verdictOrder.indexOf(outcome.verdict) > verdictOrder.indexOf(verdicts[outcome.hash])) verdicts[outcome.hash] = outcome.verdict;
    result.outcomes = run.outcomes; result.verdicts = verdicts;
    const interesting = Object.values(verdicts).filter(verdict => verdict !== 'Nearby').length;
    result.status = `${counted(run.outcomes.length, 'alignment')} over ${counted(Object.keys(verdicts).length, 'read')}, ${grouped(interesting)} worth a look${cut ? `. Only ${cut} went` : ''}`;
    for (const failure of run.failures) log('warning', 'library', 'A reference gave no alignments', failure);
    log('info', 'library', `${counted(run.outcomes.length, 'alignment')} over ${counted(references.length, 'reference')} in ${Math.round((performance.now() - started) / 1000)} s`);
    colourBy('Realignment verdict'); saveSettings(); scheduleDraw(true);
  } catch (error) { result.status = error.message; throw error; }
  finally { clearInterval(ticker); result.running = false; renderPanel(); }
}

// Export: reads written out as a BAM with its index, or as a table of chosen columns and tags.
const exportColumnNames = ['read_name', 'source', 'contig', 'position', 'end_position', 'strand', 'mapq', 'flag', 'cigar', 'left_clip', 'right_clip', 'mate_contig', 'mate_position', 'insert_size', 'alignment_type', 'pair_end', 'read_length', 'sequence', 'qualities'];
const defaultExportColumns = ['read_name', 'source', 'contig', 'position', 'strand', 'mapq', 'cigar', 'alignment_type'];
interface Written { output: string; records: number; index?: string | null; namesProblem?: string }
const exportPreview = { samtools: null as string | null, notes: [] as string[], header: '', tags: null as string[] | null, tagsKey: '', last: null as Written | null, writing: false };
/** What export reads: the BAM chosen, else the one the open read came from, else the first. */
const exportSource = () => bamSources().find(source => source.id === state.settings.exportFrom) ?? bamSources().find(source => source === state.read?.source) ?? bamSources()[0];
const exportStem = () => `${(exportSource()?.label ?? 'reads').replace(/\.(bam|cram)$/i, '')}.${placeName(formatLocus(state.locus))}`;
const exportNames = () => String(state.settings.exportNames).split(/[\s,]+/).filter(Boolean);
/** Where the reads command clicked were seen, outside the view: without these, one picked before a pan or a zoom is left out. */
function exportPlaces() {
  const view = state.locus, places = new Map([...state.selected.values()].flatMap(placesPicked).map(([contig, position]) => [`${contig}:${position}`, [contig, position, position + 1] as const]));
  return [...places.values()].filter(([contig, position]) => contig !== view.contig || position < view.start || position >= view.end);
}
/**
 * What Export takes, by its scope: the view, by all of the Filter panel and with the reads pinned; or the reads command
 * clicked, or a list of names, wherever they were seen, by its duplicates and MAPQ alone; and what to include.
 */
function exportScope(): Record<string, unknown> {
  const s = state.settings, picked = [...state.selected.values()];
  if (s.exportScope === 'names') return { names: exportNames() };
  if (s.exportScope !== 'selection') return { unmapped: s.showsUnmappedMates, pinned: state.pinned };
  // Picked one by one, those records alone go; with mates, every record of each name.
  return { places: exportPlaces(), ...(s.selectionGrabsMates ? { hashes: [...new Set(picked.map(read => read.hash))], nameList: [...new Set(picked.flatMap(read => read.name ?? []))] }
    : { records: picked.map(read => [read.hash, read.position, read.flag, read.cigarHash ?? 0]) }) };
}
function exportInput(source: Source) {
  const s = state.settings;
  return { ...sourceInput(source), ...state.locus, ...exportScope(), rules: rules(), supplementary: s.includeSupplementary, secondary: s.includeSecondary,
    columns: s.exportColumns, tags: s.exportTags, label: source.label, protecting: protectedPaths(), protectingNames: protectedNames() };
}
/** Every file open: BAMs and their indexes, VCFs, tables and fusions. Nothing REX writes may land on one. */
const protectedPaths = () => [...state.sources.flatMap(source => [source.path, source.index]), ...state.tracks.map(track => track.path), state.fusionsFile].filter((path): path is string => !!path);
/**
 * The names of the originals of copies chosen in the browser: the page never learns their folders, so a file of the
 * same name is not replaced anywhere.
 */
const originalNames = new Map<string, string[]>();
const protectedNames = () => [...new Set([...originalNames.entries()].filter(([path]) => protectedPaths().includes(path)).flatMap(([, names]) => names))];
// An extension typed with the name would be there twice, and a slash would name a folder.
const exportOutput = () => { const s = state.settings, name = String(s.exportName).trim().replace(/\//g, '-').replace(/\.(bam|tsv|txt)$/i, '') || exportStem(); return `${String(s.exportWhere).replace(/\/$/, '')}/${name}${s.exportFormat === 'bam' ? '.bam' : s.exportSuffix}`; };
/** One sentence naming the reads Export takes, and what of them a BAM without a read name index gives no way to find. */
function scopeSentence() {
  const s = state.settings, count = pickedCount(), names = exportNames().length;
  const without = (missed: string) => exportSource()?.meta.nameIndex === 'ready' ? '.' : `. This BAM has no read name index, so ${missed} are left out.`;
  if (s.exportScope === 'selection') return !count ? 'Nothing command clicked yet.' : s.selectionGrabsMates ? `${counted(count, 'read')} command clicked, each with its mate and other alignments${without('their other records outside the view')}`
    : `${counted(count, 'record')} command clicked, each alone.`;
  if (s.exportScope === 'names') return names ? `${counted(names, 'read name')}, every alignment of each${without('records outside the view')}` : 'No read names entered.';
  return `Every read over ${displayLocus(state.locus, baseOffset())}, as the Filter panel has them.`;
}
/** Why Export cannot run as things are, or nothing when it can. */
function exportBlocker() {
  const s = state.settings;
  if (!exportSource()) return 'Open a BAM first';
  if (s.exportFormat === 'tsv' && !(s.exportColumns as string[]).length && !(s.exportTags as string[]).length) return 'Pick at least one column';
  if (s.exportScope === 'selection') return state.selected.size ? '' : 'Command click reads to export them';
  if (s.exportScope === 'names') return exportNames().length ? '' : 'Enter the read names to export';
  return state.locus.end - state.locus.start > READ_SPAN_LIMIT ? 'Zoom in until reads show. File, Slice a BAM… cuts out wider regions' : '';
}
function exportPanel(): PanelParts {
  const s = state.settings, bams = bamSources(), source = exportSource(), table = s.exportFormat === 'tsv', blocked = exportBlocker(), last = exportPreview.last;
  const where = [...new Set([s.exportWhere, '~/Downloads', '~/Desktop', '~/Documents'])];
  return { trailing: `<span class="segmented">${[['bam', 'BAM'], ['tsv', 'TSV']].map(([value, label]) => `<button class="${s.exportFormat === value ? 'on' : ''}" data-action="export-format" data-value="${value}">${label}</button>`).join('')}</span>`,
    body: card('What to export', (bams.length > 1 ? `<label class="picker"><span>From</span><select data-setting="exportFrom">${bams.map(bam => `<option value="${bam.id}"${bam === source ? ' selected' : ''} data-sensitive>${escape(nameOf(bam))}</option>`).join('')}</select></label>` : '')
        + `<label class="picker"><span>Reads</span><select data-setting="exportScope">${[['view', 'Everything in view'], ['selection', 'Command clicked reads'], ['names', 'A list of read names']].map(([value, label]) => `<option value="${value}"${s.exportScope === value ? ' selected' : ''}>${label}</option>`).join('')}</select></label>`
        + `<p class="dim small">${escape(scopeSentence())}</p>`
        + (s.exportScope === 'selection' && state.selected.size ? '<div class="line start"><button class="small" data-action="clear-selection">Clear Selection</button></div>' : '')
        + (s.exportScope === 'names' ? `<textarea id="export-names" rows="4" spellcheck="false" data-sensitive placeholder="One per line, or comma separated">${escape(s.exportNames)}</textarea><div class="line"><span class="dim small">One per line, or comma separated</span><button class="small" data-action="clear-names">Clear</button></div>` : ''))
      + card('Include', check('includeSupplementary', 'Supplementary') + check('includeSecondary', 'Secondary'), infoMark('Everything in view goes by the Filter panel, as the pileup does, but for Downsample: the reads it leaves out are written too. Command clicked and named reads go by its duplicates and MAPQ alone. Records picked one by one go alone; a read picked with its mates and supplementaries brings those of its records these let through.'))
      + (table ? card('Columns', `<div class="chips">${exportColumnNames.map(column => `<button class="chip toggle${(s.exportColumns as string[]).includes(column) ? ' on' : ''}" data-export-column="${column}">${column}</button>`).join('')}</div>`
          + '<div class="button-row"><button class="small" data-action="columns-all">All</button><button class="small" data-action="columns-default">Default</button><button class="small" data-action="columns-none">None</button></div>')
        + card('Tags', (exportPreview.tags === null ? '<p class="dim small">Reading which tags these reads carry; Find reads them again.</p>'
          : `<div class="chips">${exportPreview.tags.map(tag => `<button class="chip toggle${(s.exportTags as string[]).includes(tag) ? ' on' : ''}" data-export-tag="${escape(tag)}">${escape(tag)}</button>`).join('') || '<span class="dim small">None found.</span>'}</div>`)
          + `<div class="button-row"><button class="small" data-action="find-tags">Find</button>${(s.exportTags as string[]).length ? '<button class="small" data-action="clear-tags">Clear Tags</button>' : ''}</div>`)
        + card('Header preview', `<pre class="header-preview">${escape(exportPreview.header)}</pre><p class="dim small">${counted((s.exportColumns as string[]).length, 'column')} and ${counted((s.exportTags as string[]).length, 'tag')}, one row per alignment.</p>`, copyMark('Copy header preview', () => exportPreview.header)) : '')
      + card('Save as', `<div class="save-as"><input id="export-name" placeholder="${escape(exportStem())}" value="${escape(s.exportName)}" spellcheck="false" title="${s.exportName ? '' : 'The view\'s place, as a slice names its file'}" data-sensitive>`
          + (table ? `<select data-setting="exportSuffix">${optionList(['.tsv', '.txt'], s.exportSuffix)}</select>` : '<span class="dim" title="With its index beside it, as .bam.bai">.bam</span>') + '</div>'
          + (hostedServer() ? '<p class="dim small">Downloaded by this browser once written.</p>'
          : `<label class="picker"><span>Where</span><select data-action="export-where">${where.map(folder => `<option${folder === s.exportWhere ? ' selected' : ''}>${escape(folder)}</option>`).join('')}<option value="other">Other...</option></select></label>`))
      + `<div class="line start"><button class="small default" data-action="run-export"${blocked || exportPreview.writing ? ' disabled' : ''}>${table ? 'Export table' : 'Export BAM and BAI'}</button>${blocked ? `<span class="dim small">${escape(blocked)}</span>` : exportPreview.writing ? '<span class="spinner"></span><span class="dim small">Writing…</span>' : ''}</div>`
      + (last ? `<p class="small done-line">${icon('tick')} Wrote ${counted(last.records, 'record')} ${hostedServer()
          ? `to <code data-sensitive>${escape(last.output.split('/').pop() ?? '')}</code>, downloaded`
          : `to <code data-sensitive>${escape(last.output)}</code> <button class="small" data-action="reveal-export">Show in Finder</button>`}</p>`
          + (last.index === null ? '<p class="small amber">Its index could not be written. REX needs one to open it: samtools index makes it.</p>' : '')
          + (last.namesProblem ? `<p class="small amber" data-sensitive>The list of read names could not be written: ${escape(last.namesProblem)}</p>` : '') : '')
      + (!table ? `<details class="samtools" data-setting-open="showSamtools"${s.showSamtools ? ' open' : ''}><summary>EQUIVALENT SAMTOOLS</summary>${exportPreview.samtools ? `<pre data-sensitive>${escape(exportPreview.samtools)}</pre>` : ''}`
          + exportPreview.notes.map((note, at) => `<div class="line"><span class="dim small" data-sensitive>${escape(note)}</span>${!at && exportPreview.samtools ? copyMark('Copy samtools command', () => exportPreview.samtools ?? '') : ''}</div>`).join('') + '</details>' : '') };
}
let previewTimer: ReturnType<typeof setTimeout> | undefined;
/** The samtools command and the table's header for what Export would write now, and the tags the reads carry. */
function refreshExportPreview() {
  clearTimeout(previewTimer);
  previewTimer = setTimeout(() => attempt(async () => {
    if (state.panel !== 'export') return;
    const blocked = exportBlocker(), source = exportSource();
    if (blocked && blocked !== 'Pick at least one column' || !source) { Object.assign(exportPreview, { samtools: null, notes: blocked ? [`${blocked}.`] : [] }); return renderPanel(); }
    if (state.settings.exportScope === 'selection' && state.settings.selectionGrabsMates) await loadSelectedNames();
    const input = exportInput(source), { result } = await rpc<{ samtools: string | null; notes: string[]; header: string }>('export-preview', { ...input, output: exportOutput() });
    Object.assign(exportPreview, result);
    // What the reads are, whatever is written of them.
    const tagsKey = JSON.stringify([source.id, state.locus, exportScope(), rules().filter, input.supplementary, input.secondary]);
    if (state.settings.exportFormat === 'tsv' && tagsKey !== exportPreview.tagsKey) { exportPreview.tagsKey = tagsKey; exportPreview.tags = null; renderPanel(); await findTags(); }
    if (state.panel === 'export') renderPanel();
  }), 120);
}
async function findTags() {
  const source = exportSource(); if (!source) return;
  exportPreview.tags = null; renderPanel();
  exportPreview.tags = (await rpc<string[]>('export-tags', exportInput(source))).result; renderPanel();
}
async function runExport(replace = false) {
  const blocked = exportBlocker(), source = exportSource(); if (blocked || !source) throw new Error(blocked);
  exportPreview.writing = true; exportPreview.last = null; renderPanel();
  try {
    // The names for the list its samtools line reads, and where the mates of reads picked with them are.
    if (state.settings.exportScope === 'selection' && state.settings.selectionGrabsMates) await loadSelectedNames();
    const { result } = await rpc<Written>('export', { ...exportInput(source), format: state.settings.exportFormat, output: exportOutput(), replace });
    exportPreview.last = result; log('info', 'export', `wrote ${counted(result.records, 'record')}`);
    if (hostedServer()) { await downloadWritten(result.output); if (result.index) await downloadWritten(result.index); }
  } catch (error) {
    exportPreview.writing = false;
    // A file already there is replaced only when the person says so.
    if (/already exists/.test(error.message) && confirm(`${error.message}. Do you want to replace it?`)) return await runExport(true);
    throw error;
  } finally { exportPreview.writing = false; renderPanel(); }
}

// Display's More: a texture over the reads, the base colours and how strongly a base's cell is tinted, and the clip band.
// The strand colours sit under Colour by, Strand, and Mark the Selected Base in Hover's menu.
interface BaseSet { id: string; name: string; A: string; C: string; G: string; T: string; strength: number }
let lastBaseSet: string | null = null, renamingSet: string | null = null;
const standardBases = (): BaseSet => ({ id: 'default', name: 'Default', A: defaultColours.A, C: defaultColours.C, G: defaultColours.G, T: defaultColours.T, strength: 0.45 });
const setMatches = (set: BaseSet) => (['A', 'C', 'G', 'T'] as const).every(base => (state.settings.colours[base] ?? defaultColours[base]).toLowerCase() === set[base].toLowerCase()) && state.settings.baseTint === set.strength;
function coloursCards(): { body: string; after: (panel: HTMLElement) => void } {
  const s = state.settings, sets: BaseSet[] = s.baseSets, palette = theme(s), dark = themeMode(s) !== 'light', images: InkTexture[] = s.customTextures;
  const colour = (key: string, label: string) => `<label class="colour-row">${escape(label)}<input type="color" value="${escape(s.colours[key] ?? defaultColours[key])}" data-colour="${key}"></label>`;
  const swatch = (name: string, help: string) => `<button class="swatch${s.texture === name ? ' chosen' : ''}" data-texture="${escape(name)}" title="${escape(help)}" aria-label="${escape(help)}"><canvas data-swatch="${escape(name)}" width="30" height="18"></canvas></button>`;
  const baseChip = (letter: 'A' | 'C' | 'G' | 'T', set: BaseSet) => { const mixed = mixColour(set[letter], palette.background, 1 - set.strength); return `<span class="base-chip" style="background:${mixed};color:${dark ? '#fff' : '#000'}">${letter}</span>`; };
  const setRow = (set: BaseSet, saved: boolean) => `<div class="base-set${setMatches(set) ? ' in-use' : ''}" data-base-set="${escape(set.id)}">${icon(setMatches(set) ? 'radio-on' : 'circle')}`
    + (renamingSet === set.id ? `<input id="rename-set" value="${escape(set.name)}" data-rename-set="${escape(set.id)}">` : `<span>${escape(set.name)}</span>`) + '<span class="spacer"></span>'
    + (['A', 'C', 'G', 'T'] as const).map(letter => baseChip(letter, set)).join('')
    + (saved ? `<button class="plain" data-rename-base-set="${escape(set.id)}" title="Rename" aria-label="Rename ${escape(set.name)}">✎</button><button class="plain" data-remove-base-set="${escape(set.id)}" title="Remove this set" aria-label="Remove ${escape(set.name)}">${icon('xmark')}</button>` : '') + '</div>';
  const last = sets.find(set => set.id === lastBaseSet);
  const named = s.texture.startsWith('image:') ? images.find(image => `image:${image.id}` === s.texture)?.name ?? 'Missing image' : s.texture;
  return { body: card('Texture', `<p class="small" data-sensitive>${escape(named)}</p><div class="swatch-row">${swatch('None', 'None')}${images.map(image => swatch(`image:${image.id}`, image.name)).join('')}<button class="swatch add" data-action="add-texture" title="Add an image as a texture" aria-label="Add an image as a texture">+</button></div>`
        + `<div class="swatch-grid">${patterns.map(([name]) => swatch(name, name)).join('')}</div><p class="dim small">PowerPoint's patterns, drawn darker over each read's own colour. An image is used in grey, so the colours still show. Right-click an image to remove it.</p>`)
      + card('Bases', setRow(standardBases(), false) + sets.map(set => setRow(set, true)).join('')
        + `<div class="line start">${colour('A', 'A')}${colour('C', 'C')}${colour('G', 'G')}${colour('T', 'T')}</div>`
        + `<div class="small">Base background strength</div><input type="range" class="slider" min="0.15" max="0.8" step="0.01" value="${Number(s.baseTint) || 0.45}" data-setting="baseTint" aria-label="Base background strength">`
        + `<div class="line"><span class="button-row"><button class="small" data-action="save-base-set"${sets.length >= 4 ? ' disabled' : ''}>Save as New</button>${last && !setMatches(last) ? `<button class="small" data-action="update-base-set">Update “${escape(last.name)}”</button>` : ''}</span><span class="dim small">${sets.length} of 4 saved</span></div>`
        + '<p class="dim small">Click a row to use its colours. Letters use a pale background for contrast; the slider changes blocks and tinted cells.</p>')
      + card('CIGAR', `<div class="line start cigar-wells">${cigarOperations.map(([operation, label, meaning]) => `<label class="colour-row mono" title="${escape(meaning[0].toUpperCase() + meaning.slice(1))}">${escape(label)}<input type="color" value="${escape((s.cigarColours as Record<string, string>)[operation] ?? defaultCigar[operation][['light', 'dark', 'matrix'].indexOf(themeMode(s))])}" data-cigar="${operation}"></label>`).join('')}</div>`
        + `<code class="cigar-example">${cigarHTML('12S40M2I30M5D20M300N25M1X3H')}</code>`
        + `<div class="line start"><button class="small" data-action="cigar-default"${Object.keys(s.cigarColours).length ? '' : ' disabled'} title="REX's own CIGAR colours, which light, dark and Matrix each draw in their way">Default</button></div>`
        + '<p class="dim small">Every CIGAR REX writes, in cards, the SAM line, MC, SA and XA, and realignments. A colour picked here is used in light, dark and Matrix alike.</p>')
      + card('Clip band', check('clipHighlight', 'Highlight clips') + `<label class="colour-row">Clip highlight<input type="color" value="${escape(s.clipColour)}" data-setting="clipColour"></label>`)
      + '<div class="line start"><button class="small" data-action="reset-colours">Reset Colours</button></div>',
    after: panel => panel.querySelectorAll<HTMLCanvasElement>('canvas[data-swatch]').forEach(canvas => {
      const context = canvas.getContext('2d')!, tile = textureTile(canvas.dataset.swatch!, dark, images);
      context.fillStyle = s.colours.forward ?? defaultColours.forward; context.fillRect(0, 0, 30, 18);
      if (tile) { const fill = context.createPattern(tile, 'repeat'); if (fill) { if (canvas.dataset.swatch!.startsWith('image:')) fill.setTransform(new DOMMatrix().scale(0.5)); context.fillStyle = fill; context.fillRect(0, 0, 30, 18); } }
    }) };
}
const mixColour = (colour: string, background: string, fraction: number) => {
  const parse = (hex: string) => [1, 3, 5].map(at => parseInt(hex.slice(at, at + 2), 16)), a = parse(colour), b = parse(background);
  return `rgb(${a.map((value, index) => Math.round(value * (1 - fraction) + b[index] * fraction)).join(',')})`;
};
/** An image chosen as a texture, kept small and grey: its darkest pixels the most ink. */
async function addTexture(file: File) {
  const bitmap = await createImageBitmap(file), scale = Math.min(1, 128 / Math.max(bitmap.width, bitmap.height));
  const width = Math.max(1, Math.round(bitmap.width * scale)), height = Math.max(1, Math.round(bitmap.height * scale));
  const canvas = document.createElement('canvas'); canvas.width = width; canvas.height = height;
  const context = canvas.getContext('2d')!; context.drawImage(bitmap, 0, 0, width, height);
  const pixels = context.getImageData(0, 0, width, height).data, grey = new Float64Array(width * height);
  for (let at = 0; at < grey.length; at++) grey[at] = 0.299 * pixels[at * 4] + 0.587 * pixels[at * 4 + 1] + 0.114 * pixels[at * 4 + 2];
  const lightest = Math.max(...grey), darkest = Math.min(...grey);
  if (!(lightest > darkest)) throw new Error('That image is one flat colour, which makes no texture');
  const ink = Uint8Array.from(grey, value => Math.round((lightest - value) / (lightest - darkest) * 255));
  const texture: InkTexture = { id: uid(), name: file.name, width, height, ink: btoa(String.fromCharCode(...ink)) };
  state.settings.customTextures = [...state.settings.customTextures, texture]; state.settings.texture = `image:${texture.id}`;
  saveSettings(); renderPanel(); scheduleDraw(true);
}

// Settings: paths, the aligners and other programs, read name indexes, the interface, coordinates, the region box, base quality.
let nameIndexes: { count: number; bytes: number; directory: string } | null = null;
async function refreshNameIndexes() { nameIndexes = (await rpc<{ count: number; bytes: number; directory: string }>('name-indexes')).result; if (state.panel === 'settings') renderPanel(); }
/** What Settings lists of the aligner indexes, as the desktop's: each aligner's of the reference in use, and every one found or built. */
interface IndexEntry { reference: string; tool: string; place: string; prefix: string; bytes: number; built?: string; build?: number | null }
let alignerIndexes: { referenceIndexes: { tool: string; place: string; prefix: string; needsNone: boolean }[]; entries: IndexEntry[]; folder: string; own: boolean } | null = null;
/** The references Settings and BWA look for indexes of: the one in use, the Realign panel's and those added there. */
const knownReferences = () => [...new Set([...state.realign.references.map(reference => reference.path), ...(state.settings.realignReferences as string[])])];
async function refreshAlignerIndexes() {
  if (hostedServer()) return;
  alignerIndexes = (await rpc<NonNullable<typeof alignerIndexes>>('aligner-indexes', { reference: capabilities?.reference?.path ?? '', references: knownReferences() })).result;
  if (state.panel === 'settings') renderPanel();
}
/** Each aligner's index of the reference in use: where it was found, or that there is none, with Build where it can be. */
function referenceIndexes() {
  const rows = alignerIndexes?.referenceIndexes ?? [], reference = capabilities?.reference?.path ?? '';
  if (!rows.length) return '';
  return `<div class="index-rows">${rows.map(row => `<div class="line"><span class="mono small">${escape(row.tool)}</span>`
    + (row.needsNone && row.place === 'none' ? '<span class="dim small">needs none, built as it runs</span>' : row.place === 'none' ? '<span class="amber small">no index</span>' : `<span class="dim small" title="${escape(row.prefix)}" data-sensitive>${escape(row.place)}</span>`)
    + (row.place === 'none' && !row.needsNone ? (state.realign.building.includes(`${reference}|${row.tool}`) ? '<span class="dim small">building…</span>'
      : `<button class="small" data-build-index="${escape(reference)}" data-tool="${escape(row.tool)}" title="Builds it in the index folder: tens of minutes, and over 10 GB for a human genome">Build</button>`) : '') + '</div>').join('')}</div>`;
}
/** Aligner indexes picked by their files, each with its aligner and build and a way to forget it, and a box to pick more. */
function pickedIndexRows() {
  const picked: { prefix: string; tool: string; name: string; build: number | null }[] = state.settings.pickedIndexes;
  return `<div class="path-row"><div class="line"><span class="dim small">Aligner indexes</span></div>`
    + (picked.length ? picked.map(index => `<div class="line"><code class="small" title="${escape(index.prefix)}" data-sensitive>${escape(index.name)}</code><span class="dim small">${escape(index.tool)}${index.build ? `, GRCh${index.build}` : ''}</span><span class="spacer"></span><button class="small" data-forget-index="${escape(index.prefix)}|${escape(index.tool)}">Forget</button></div>`).join('')
      : '<p class="dim small">none picked; one beside a reference is found by itself</p>')
    + `<form class="path-box" data-path-form="pick-index-path"><input id="pick-index-path" placeholder="Any file of a bwa-mem2 or bwa index, or the FASTA beside it" spellcheck="false" autocomplete="off" data-sensitive></form></div>`;
}
/** Every index found beside a reference, picked, in the index folder or built by REX, each with its size; one REX built deletes. */
function indexEntries() {
  const entries = alignerIndexes?.entries ?? [];
  return (entries.length ? entries.map(entry => `<div class="index-entry"><div><b class="small" data-sensitive title="${escape(entry.prefix)}">${escape(shownName(entry.reference))}</b>`
      + `<span class="dim small">${escape(entry.tool)}, ${escape(entry.place)}, ${bytes(entry.bytes)}</span><code class="dim tiny" data-sensitive>${escape(entry.reference.split('/').slice(0, -1).join('/'))}</code></div>`
      + (entry.built ? `<button class="small" data-delete-index="${escape(entry.built)}" title="Delete this index REX built; its reference is not touched">Delete</button>` : '') + '</div>').join('')
    : `<p class="dim small">${alignerIndexes ? 'None found.' : 'Looking…'}</p>`)
    + '<div class="button-row"><button class="small" data-action="reveal-index-folder">Show in Finder</button><button class="small" data-action="look-again-indexes" title="Find the indexes again, as after copying one into a folder">Look Again</button></div>';
}
/** The page's own paths and programs, given to both engines. */
async function configure() {
  const s = state.settings;
  const { result } = await rpc<{ executables: Record<string, string | null> }>('configure', { resourceRoot: s.resourceRoot, ensemblDirectory: s.geneDirectory, driverPanel: s.driverPanel, executables: s.executables,
    alignerIndexFolder: s.alignerIndexFolder, pickedIndexes: s.pickedIndexes, billingProject: s.billingProject });
  if (capabilities) capabilities.executables = result.executables;
}
function settingsPanel(): PanelParts {
  const s = state.settings, reference = capabilities?.reference, bams = state.sources.filter(source => source.kind === 'bam' && !source.demo);
  const pathRow = (label: string, key: string, value: string, missing: string, placeholder: string) => `<div class="path-row"><div class="line"><span class="dim small">${escape(label)}</span>${key ? `<button class="small" data-change-path="${key}">Change</button>` : ''}</div>`
    + (key && editingPath === key ? `<input id="path-${key}" class="mono" value="${escape(value)}" placeholder="${escape(placeholder)}" data-path-setting="${key}" spellcheck="false">` : `<code class="${value ? '' : 'amber'}" data-sensitive>${escape(value || missing)}</code>`) + '</div>';
  const program = (name: string) => {
    const found = capabilities?.executables?.[name] ?? null, chosen = s.executables[name];
    return `<div class="program-row"><b>${escape(name)}</b><span class="spacer"></span><small class="${found ? 'dim' : 'amber'}" title="${escape(found ?? 'Not in /opt/homebrew/bin, /usr/local/bin or the other usual folders')}"><bdi>${escape(found ?? 'not found')}</bdi></small>`
      + (chosen ? `<button class="small" data-forget-program="${name}" title="Find ${name} in the usual folders again">Forget</button>` : '') + `<button class="small" data-choose-program="${name}" title="Choose the ${name} program to run">Choose</button></div>`
      + (editingPath === `program:${name}` ? `<input id="path-program-${name}" class="mono" placeholder="/opt/homebrew/bin/${name}" value="${escape(chosen ?? '')}" data-program="${name}" spellcheck="false">` : '');
  };
  // The project a requester-pays bucket's reads are billed to, as the desktop's Billing box: taken once typing stops.
  const billingRow = (placeholder: string) => `<label class="picker"><span>Billing</span><input type="text" class="mono" value="${escape(s.billingProject)}" placeholder="${escape(placeholder)}" `
    + `data-setting="billingProject" data-take spellcheck="false" autocomplete="off" title="The project a requester-pays bucket's reads are billed to${hostedServer() ? '' : "; empty for gcloud's own"}"></label>`;
  // On a shared server where resources are and what programs run are the server's; a person gives their own token.
  return { body: card('Paths', (hostedServer() ? '' : pathRow('Resource root', 'resourceRoot', s.resourceRoot, 'none, set it to the folder your resources live under', '~/Documents/hartwig'))
        + pathRow('Reference', '', reference ? (hostedServer() ? shownName(reference.path) : reference.path) : '', 'none', '') + referenceIndexes() + (capabilities?.customGenomes
          ? '<div class="line"><p class="dim small">BAMs whose contigs are its own read their bases from it.</p><button class="small" data-action="load-genome" title="A FASTA with its .fai beside it (⇧⌘G)">Load Genome…</button></div>'
          : '<p class="dim small">Fixed for this first web version: BAMs of its build read their bases from it, and GRCh37 or GRCh38 BAMs of the other from HMF\'s reference of their build; other builds show reads without bases.</p>')
        + (hostedServer() ? '' : pathRow('Ensembl', 'geneDirectory', s.geneDirectory || (paneViews.get('main')?.genes?.directory ?? ''), 'none, pick an ensembl_data_cache folder', '/path/to/ensembl_data_cache/38')
          + pathRow('Driver panel', 'driverPanel', s.driverPanel, 'none, optional', '/path/to/DriverGenePanel.38.tsv')
          + pickedIndexRows() + pathRow('Index builds go in', 'alignerIndexFolder', s.alignerIndexFolder || (alignerIndexes?.own === false ? alignerIndexes.folder : ''), 'REX\'s own folder', '/path/to/an/index/folder')
          + (s.alignerIndexFolder ? '<div class="line start"><button class="small" data-action="own-index-folder" title="Look in and build in REX\'s own folder again">Use REX\'s Own</button></div>' : '')),
        infoMark('Remembered by this browser for this page. Each can also be set with an environment variable for the server.'), )
      + card('Aligners', alignerControls() + (hostedServer() ? '' : tools.map(program).join('') + '<p class="dim small">BWA + TARS also runs</p>' + program('samtools') + program('java')),
        infoMark('The aligner the Realign panel and the Read pane\'s Realign run, and what each aligner is given. Further parameters go to every run of it; reporting decides how many other places one read\'s realignment shows. Each program is found where Homebrew and the usual folders put it, or is chosen here.'))
      + (hostedServer() ? '' : card('Aligner indexes', indexEntries(), infoMark('Where bwa-mem2 and bwa find a reference\'s index: beside the reference, then among the indexes picked under Paths, then under its file name in the index folder set under Paths, then one REX built. One REX builds goes in the index folder. minimap2 needs none.')))
      + (hostedServer()
        ? card('Google Cloud', `<label class="picker"><span>Access token</span><input id="google-token" type="password" autocomplete="off" spellcheck="false" placeholder="gcloud auth print-access-token"></label>`
          + `<div class="button-row"><button class="small" data-action="give-token">Use</button>${googleToken ? '<button class="small" data-action="forget-token">Forget</button>' : ''}</div>`
          + `<p class="dim small">In Terminal, run:</p>${tokenCommand}`
          + `<p class="dim small">${googleToken ? `Your gs:// files open with the token given at ${googleToken}; ${googleRenewed ? `the tunnel's window gives a fresh one before it runs out, while it is open` : 'a token lasts about an hour'}.` : 'No token yet: your gs:// files open with your own, and nothing else.'}</p>`
          + billingRow('a project of yours, for requester-pays buckets'),
          infoMark('This server reads buckets only with the Google access token you give, for this session alone: it is never saved, and it goes when the session ends. In Terminal: gcloud auth print-access-token. '
            + "A requester-pays bucket's reads are billed to the Billing project with your token; with none, Cloud Storage refuses them."))
        : card('Google Cloud', program('gcloud') + billingRow("gcloud's own project"), infoMark('Uses your gcloud login for gs:// files. If gcloud is installed elsewhere, choose it here. '
            + "A requester-pays bucket's reads are billed to the Billing project, or gcloud's own when it is empty.")))
      + card('Read name indexes', bams.filter(source => source.meta.nameIndex === 'none').map(source => `<div class="line"><span class="small" data-sensitive>${escape(nameOf(source))}</span><button class="small" data-build-names="${source.id}" title="Reads the whole BAM once, in the background, to find any read in it by name">Build${source.meta.bytes ? `, about ${bytes(source.meta.bytes)}` : ''}</button></div>`).join('')
        + `<p class="dim small">${!nameIndexes ? 'Counting…' : nameIndexes.count === 0 ? 'None yet.' : `${counted(nameIndexes.count, 'index').replace('indexs', 'indexes')}, ${bytes(nameIndexes.bytes)}`}</p>`
        + (hostedServer() ? '' : `<div class="button-row"><button class="small" data-action="reveal-name-indexes">Show in Finder</button><button class="small" data-action="delete-name-indexes"${nameIndexes?.count ? '' : ' disabled'}>Delete All</button></div>`),
        infoMark('Built for each BAM opened, so a read can be found anywhere in it, unasked when it takes under 4 GB; a bigger one, as for a whole genome, waits for a yes here. Kept in REX\'s own folder, never beside a BAM, and built again when a BAM changes.'))
      + card('Interface', `<label class="picker"><span>Theme</span><select data-action="theme">${[['light', 'Light'], ['dark', 'Dark'], ['matrix', 'Matrix']].map(([mode, title]) => `<option value="${mode}"${themeMode(s) === mode ? ' selected' : ''}>${title}</option>`).join('')}</select></label>`
        + `<span class="segmented">${['100%', '115%', '130%'].map(size => `<button class="${s.interfaceSize === size ? 'on' : ''}" data-action="interface-size" data-value="${size}">${size}</button>`).join('')}</span>`,
        infoMark(`Theme colours the whole window, reads too${keyOf('nextTheme') ? `; ${keyOf('nextTheme')} goes round them` : ''}. Size makes panel text, track labels, controls and the space they sit in larger, for a monitor where REX reads small. Read letters follow the read height instead.`))
      + card('Coordinates', `<label class="picker"><span>Count from</span><select data-action="coordinate-base">${optionList(['1-based', '0-based'], s.coordinateBase)}</select></label><p class="dim small">${s.coordinateBase === '1-based' ? 'As SAM, VCF and IGV print them. The first base of a contig is 1.' : 'As BAM and BED store them. The first base of a contig is 0.'}</p>`)
      + card('Region box', check('pasteReplaces', 'Paste replaces what it holds'), infoMark('A region copied from elsewhere, pasted into the gene or region box as it takes the keyboard, takes the place of all it holds, as typing over it selected would; Undo puts it back. Once typing has started, and with this off, a paste goes in at the caret.'))
      + card('Base quality', `<label class="stepper">Low below Q<input type="number" min="1" max="60" value="${Number(s.lowQuality) || 20}" data-setting="lowQuality"></label>`,
        infoMark('Bases below this quality are red in the Read pane\'s quality chart and excluded from coverage allele counts. This does not hide reads or change pileup fading.'))
      + card('Parked panels', check('parkedPanels', 'Trace, Multimap, Homology and Aggregate'),
        infoMark('Panels desktop REX has taken off its rail for now and keeps for their return. Shown, they sit on the rail where the desktop had them.'))
      + card('Performance', '<div class="button-row"><button class="chip" data-action="profile">Record Next Request</button><button class="chip" data-action="browser-trace">Save Browser Timings</button></div>')
      + card('Engine', capabilities ? field('Engine', `${capabilities.engine}, protocol ${capabilities.protocol}`) + field('Threads', capabilities.threads ?? '–') : '<p class="muted">Not connected.</p>') };
}
/** The path or program being typed in Settings, in place of its Change button. */
let editingPath: string | null = null;

function readPanel() {
  return `<div class="panel-empty">Click a read to see it here.<br>⌘-click to select several.</div>${card('Find a read', '<form id="trace-form" class="card-group"><input type="text" name="name" placeholder="read name" required spellcheck="false" data-sensitive><div class="line start"><button class="small">Find</button></div></form><div id="trace-results"></div>')}`;
}

/** What a BAM has of a read looked for by name: what its view holds, or all of it where it has a name index. */
interface NamedIn { source: Source; hash: string; entries: TraceEntry[]; partial: boolean }
/** A read looked for by name in every BAM open. One that cannot be read does not end the search: `unread` counts those. */
async function findNamed(name: string): Promise<{ found: NamedIn[]; unread: number }> {
  const bams = bamSources(); if (!bams.length) throw new Error('Open a BAM to find reads by name');
  const found: NamedIn[] = []; let failure: any;
  for (const source of bams) {
    try { const { result } = await rpc('trace', { ...sourceInput(source), name, sourceID: source.id, pane: 'main' }); found.push({ source, hash: result.hash, entries: result.entries, partial: result.partial.length > 0 }); }
    catch (error) { failure = error; }
  }
  if (!found.length) throw failure;
  return { found, unread: bams.length - found.length };
}
/** Why a read looked for was not found: which BAMs were looked through whole, as the desktop says it. */
function missedNamed(name: string, unread: number) {
  const bams = bamSources(), indexed = bams.filter(source => source.meta.nameIndex === 'ready').length;
  return (bams.some(source => source.meta.nameIndex === undefined) ? `${name} is not in view yet, still indexing` : !indexed ? `${name} is not in view`
    : `No read named ${name} in ${bams.length === 1 ? 'this BAM' : indexed === bams.length ? 'these BAMs' : 'view, or in the BAMs with a read name index'}`)
    + (unread ? `. ${counted(unread, 'BAM')} could not be read` : bams.some(source => source.meta.nameIndex === 'none') ? '. Settings builds a read name index, to search the whole BAM' : '');
}
/** Every place a read aligned, in each BAM that has it, under the Read pane. */
async function traceName(name: string) { const { found, unread } = await findNamed(name); showNamed(name, found, unread); }
function showNamed(name: string, found: NamedIn[], unread: number) {
  const target = $('#trace-results'); if (!target) return;
  const having = found.filter(bam => bam.entries.length), several = bamSources().length > 1;
  target.innerHTML = having.map(bam => card(several ? nameOf(bam.source) : 'Alignments', (bam.partial ? '<p class="muted">No name index: these are the alignments in view and those its mate and SA fields name.</p>' : '')
    + bam.entries.map(entry => `<button class="trace-row" data-trace-locus="${escape(JSON.stringify(entry))}">${escape(entry.contig)}:${shown(entry.start)}<br><small>${escape(entry.kind)} · ${cigarHTML(entry.cigar)} · MAPQ ${entry.mapq}</small></button>`).join(''))
    .replace('<h3>', several ? '<h3 class="name" data-sensitive>' : '<h3>')).join('') || card('Alignments', `<p class="muted" data-sensitive>${escape(missedNamed(name, unread))}</p>`);
}
/**
 * To the next of the open read's supplementary alignments, a press each, as the desktop's: with `ofMate`, its mate's, for a
 * read with no SA tag of its own whose mate is split, as the other read of a fusion's junction read is.
 */
let supplementaryCursor = 0;
function goToNextSupplementary(ofMate: boolean) {
  const read = state.read, record = ofMate ? (read?.mate && read.mate !== 'unmapped' ? read.mate : null) : read, others = record?.supplementary ?? [];
  if (!read || !others.length) return;
  const place = supplementaryCursor % others.length, target = others[place];
  supplementaryCursor++;
  jump({ contig: viewContig(target.contig), start: Math.max(0, target.position - 301), end: target.position + 700 });
  // A supplementary's SA lists the rest of the read, its primary first.
  log('info', 'read', ofMate ? (others.length > 1 ? `Mate's supplementary ${place + 1} of ${others.length}` : 'Mate\'s supplementary alignment')
    : read.flag & 2048 ? (place === 0 ? 'Primary alignment' : `Supplementary ${place} of ${others.length - 1}`)
    : others.length > 1 ? `Supplementary ${place + 1} of ${others.length}` : 'Supplementary alignment');
}
async function goMate(beside: boolean) {
  const read = state.read; if (!read) throw new Error('Open a read first');
  if (read.mateContig && (read.matePosition ?? -1) >= 0 && !(read.flag & 8)) {
    const target = { contig: read.mateContig, start: Math.max(0, read.matePosition! - 300), end: read.matePosition! + 700 };
    // The pair pinned, in both halves when beside, as the desktop pins it: the mate is the read on top where the view lands.
    pinReads([read.hash], read.name ?? null);
    if (beside) { state.compare = clampLocus(target, contigLength(target)); layout(); } else jump(target);
  } else { $('#mates-dialog').showModal(); await collectMates([read]); }
}
function openAlign(useRead = false) {
  if (useRead) { if (!state.read?.sequence) throw new Error('Open a read first'); $('#align-sequence').value = state.read.sequence; $('#align-form').elements.name.value = state.read.name ?? ''; }
  $('#align-dialog').showModal();
}
async function collectMates(reads: InspectedRead[] = [...state.selected.values()]) {
  $('#mates-status').textContent = 'Collecting mates…';
  if (!reads.length) {
    // Without a selection, the unmapped mates of the first 2,000 reads in view, as the desktop collects them.
    const source = activeSource(); if (!source || source.demo) throw new Error('Open a BAM first');
    const { result } = await rpc<ReadDetail[]>('unmapped-mates', { ...sourceInput(source), sourceID: source.id, pane: 'main', ...state.locus });
    for (const mate of result) if (!state.mates.some(row => row.name === mate.name && row.flag === mate.flag)) state.mates.push({ ...mate, offset: 0 });
    renderMates(); $('#mates-status').textContent = counted(state.mates.length, 'unmapped mate'); return;
  }
  for (const read of reads) {
    if (read.source.demo) continue;
    const reply = await rpc('mate', readInput(read.source, read)), mate = reply.result.read;
    if (mate && mate.flag & 4 && !state.mates.some(row => row.name === mate.name && row.flag === mate.flag)) state.mates.push({ ...mate, offset: 0 });
    if (reply.result.stoppedShort) toast('The mate search reached its limit of unplaced reads.');
  }
  renderMates(); $('#mates-status').textContent = counted(state.mates.length, 'unmapped mate');
}
const reverseComplement = (text: string) => [...text].reverse().map(base => ({ A: 'T', T: 'A', C: 'G', G: 'C' }[base] ?? 'N')).join('');
function renderMates() {
  $('#mate-workspace').innerHTML = `<div class="mates-ruler">${Array.from({ length: 22 }, (_, i) => `<span style="left:${155 + i * 40}px">${i * 5 - 30}</span>`).join('')}</div>${state.mates.map((mate, index) => `<div class="mate-row" data-mate="${index}"><span class="mate-label" draggable="true" data-sensitive>⠿ ${escape(mate.name)}</span><span class="mate-bases" style="left:${(mate.offset + 30) * 8}px">${escape(mate.sequence)}</span></div>`).join('')}`;
  for (const row of document.querySelectorAll<HTMLElement>('.mate-row')) {
    row.onpointerdown = event => {
      if ((event.target as HTMLElement).classList.contains('mate-label')) return;
      const mate = state.mates[+row.dataset.mate!], start = event.clientX, offset = mate.offset; row.setPointerCapture(event.pointerId);
      row.onpointermove = move => { mate.offset = offset + Math.round((move.clientX - start) / 8); row.querySelector<HTMLElement>('.mate-bases')!.style.left = (mate.offset + 30) * 8 + 'px'; };
      row.onpointerup = () => row.onpointermove = null;
    };
    // A right click, as in desktop REX's Unmapped Mates window, where double clicks are left to text.
    row.oncontextmenu = event => {
      event.preventDefault();
      const mate = state.mates[+row.dataset.mate!];
      openMenu(event.clientX, event.clientY, [
        { label: mate.reversed ? 'Use stored orientation' : 'Reverse complement', run: () => { mate.sequence = reverseComplement(mate.sequence); mate.reversed = !mate.reversed; renderMates(); } },
        { label: 'Reset horizontal position', run: () => { mate.offset = 0; renderMates(); } }], row.closest('dialog') ?? document.body);
    };
    row.ondragstart = event => event.dataTransfer!.setData('text/plain', row.dataset.mate!);
    row.ondragover = event => event.preventDefault();
    row.ondrop = event => { event.preventDefault(); const from = Number(event.dataTransfer!.getData('text/plain')); if (!Number.isInteger(from) || !state.mates[from]) return; state.mates.splice(+row.dataset.mate!, 0, state.mates.splice(from, 1)[0]); renderMates(); };
  }
}
// The Read and Selection panes' copy buttons, copied within their click rather than through action.
const copyActions = new Map<string, () => string>([
  ['copy-fasta', () => state.read?.fasta ?? ''],
  ['copy-sam', () => state.read?.sam ?? ''],
  ['copy-sequenced', () => state.read?.sequenced ?? state.read?.sequence ?? ''],
  ['copy-selection', () => [...state.selected.values()].map(read => read.name ?? read.hash).join('\n')],
]);
async function action(name: string, element?: HTMLElement) {
  const source = activeSource();
  switch (name) {
    case 'mate': return goMate(false);
    case 'split-mate': return goMate(true);
    case 'next-supplementary': return goToNextSupplementary(element!.dataset.of === 'mate');
    case 'trace': return traceName(state.read!.name!);
    case 'trace-read': return buildTrace(state.read!.name!);
    case 'multimap-refresh': return loadMultimap();
    case 'multimap-clear': state.selected.clear(); state.multimap.names = []; state.multimap.rows = []; if (multimapIsolated) isolateMultimap(false); updateChrome(); renderPanel(); return scheduleDraw(true);
    case 'multimap-isolate': return isolateMultimap(!multimapIsolating());
    case 'multimap-differences': state.multimap.differences = !state.multimap.differences; return renderPanel();
    case 'multimap-alternatives': state.multimap.alternatives = !state.multimap.alternatives; return loadMultimap();
    case 'homology-analyse': return analyseHomology();
    case 'aggregate-compute': return computeAggregate();
    case 'clear-ghost': state.ghost = null; updateChrome(); return scheduleDraw(true);
    case 'load-genome': return loadGenome();
    case 'align-read': return openAlign(true);
    case 'align-sequence': return openAlign();
    case 'tars-read': { openAlign(true); $('#align-form details').open = true; return; }
    // BWA alone runs at once on the read where the dialog names a reference, as the desktop's button does.
    // BWA alone runs at once on the read, a picked index of the BAM's build first, as the desktop's button does.
    case 'bwa-read': { openAlign(true); $('#align-form details').open = true; $('#bwa-run').click(); return; }
    case 'clear-selection': state.selected.clear(); renderPanel(); updateChrome(); return scheduleDraw(true);
    case 'collect-mates': $('#mates-dialog').showModal(); return collectMates();
    case 'nameindex': if (!source || source.demo) throw new Error('Open a local BAM first'); return buildNames(source);
    // No tag of its own: an empty rule picks nothing, where the NM it was given coloured nearly every read at once.
    case 'add-rule': setting('tagRules', [...state.settings.tagRules, { tag: '', condition: 'present', value: '', upperValue: '', red: 0.85, green: 0.45, blue: 0.10, enabled: true, whenExpression: '', colourExpression: '' }]); return renderPanel();
    case 'profile': state.profile = true; for (const view of trackViews.values()) view.held = undefined; return scheduleDraw();
    case 'browser-trace': return download('rex-browser.trace.json', JSON.stringify({ traceEvents: browserTrace }), 'application/json');
    case 'clear-problems': logs = logs.filter(item => !problems().includes(item)); log('info', 'problems', 'Problems cleared'); return renderPanel();
    case 'sort-again': return resort();
    case 'strands-info': {
      const box = element!.getBoundingClientRect(), rows = [['Read', 'Strand', 'Fragment strand'], ['R1 forward', 'Forward', 'Forward'], ['R1 reverse', 'Reverse', 'Reverse'],
        ['R2 forward, mate (R1) reverse', 'Forward', '<b>Reverse</b>'], ['R2 reverse, mate (R1) forward', 'Reverse', '<b>Forward</b>'],
        ['R2 with its mate unplaced', 'own strand', 'opposite of own'], ['Unpaired read', 'own strand', 'own strand']];
      openCard(box.left, box.top, `<p class="small">Strand colours each read by its own strand. Fragment strand colours it by its fragment's, which is R1's, so both mates of a pair are one colour. The two share these colours.</p>`
        + `<table class="strands-table">${rows.map((row, index) => `<tr>${row.map(cell => index ? `<td>${cell}</td>` : `<th>${cell}</th>`).join('')}</tr>`).join('')}</table>`);
      return;
    }
    // Display: Height's sizes and its stepper a point up or down, and Clips and Insertions each as one menu.
    case 'row-height': { const points = Number((element as HTMLSelectElement).value); if (points > 0) setting('rowHeight', points); return; }
    case 'row-step': setting('rowHeight', Math.max(4, Math.min(40, state.settings.rowHeight + Number(element!.dataset.value)))); return renderPanel();
    case 'clips-choice': {
      const value = (element as HTMLSelectElement).value;
      if (value !== 'hidden') state.settings.clipBases = value as Settings['clipBases'];
      return setting('clips', value !== 'hidden');
    }
    case 'insertions-choice': insertionChoices.clear(); return setting('expandInsertions', (element as HTMLSelectElement).value === 'open');
    case 'flip-strand': state.settings.referenceMinus = !state.settings.referenceMinus; saveSettings(); return layout();
    case 'reset-colours': Object.assign(state.settings, { colours: { ...defaultColours }, texture: 'None', baseTint: defaults.baseTint, cigarColours: {} }); saveSettings(); applyCigarColours(); renderPanel(); return scheduleDraw(true);
    case 'cigar-default': state.settings.cigarColours = {}; saveSettings(); applyCigarColours(); return renderPanel();
    // Structural variants and fusions.
    case 'open-variants': return chooseFile('#variants-file', async file => { const path = await uploaded(file); uploads.add(path); await openVariants(path); });
    case 'colour-groups': return setting('colourBy', state.settings.colourBy === 'Group' ? colourBeneath : 'Group'), renderPanel();
    case 'sv-pass': state.svPass = !state.svPass; return renderPanel();
    case 'fusion-pass': state.fusionPass = !state.fusionPass; return renderPanel();
    case 'table-show-all': { const table = element!.dataset.tableName === 'sv' ? state.svTable : state.fusionTable; table.hidden = []; saveTableColumns(); return renderPanel(); }
    case 'table-clear-filters': { const table = element!.dataset.tableName === 'sv' ? state.svTable : state.fusionTable; table.only = {}; table.least = {}; return renderPanel(); }
    case 'new-fusion': state.making = !state.making; return renderPanel();
    case 'cancel-fusion': state.making = false; return renderPanel();
    case 'add-fusion': return addFabricatedFusion();
    case 'open-fusions': return chooseFile('#fusions-file', async file => { const path = await uploaded(file); uploads.add(path); await loadFusions(path); });
    case 'pin-fusion-read': { const name = state.activeFusion?.readId; if (name) await focusOnRead(name); return; }
    case 'unpin-fusion-read': return clearFocus();
    case 'open-table': return chooseTrack();
    // Coverage.
    case 'survey-coverage': return surveyCoverage();
    case 'coverage-gene': pickedGene = (element as HTMLSelectElement).value; coverageData.key = ''; return refreshCoveragePanel();
    case 'sashimi-strand': return setting('sashimiStrand', element!.dataset.value), renderPanel();
    // Selection.
    case 'grab-mates': return setGrabsMates((element as HTMLInputElement).checked);
    case 'pin-selection': return pinReads([...new Set([...state.selected.values()].map(read => read.hash))]);
    // Realign.
    case 'clear-realign':
      state.realign.outcomes = []; state.realign.verdicts = {}; state.realign.status = '';
      if (state.settings.colourBy === 'Realignment verdict') setting('colourBy', colourBeneath);
      renderPanel(); return scheduleDraw(true);
    case 'run-realign': return runRealign();
    case 'run-read-realign': return runReadRealign();
    case 'clear-read-realign': if (state.read) Object.assign(realignOf(state.read), { result: null, error: '' }); return renderPanel();
    case 'read-realign-style': setting('realignStyle', element!.dataset.value); return renderPanel();
    case 'read-reference': setting('realignReference', (element as HTMLSelectElement).value); return renderPanel();
    case 'aligner-profile': {
      const value = (element as HTMLSelectElement).value;
      if (value.startsWith('default:')) { state.settings.alignerProfile = ''; state.settings.alignerTool = value.slice(8); } else state.settings.alignerProfile = value;
      saveSettings(); renderPanel(); return refreshReferences();
    }
    case 'profile-tool': { const profile = activeProfile(); if (profile) profile.tool = (element as HTMLSelectElement).value; saveSettings(); renderPanel(); return refreshReferences(); }
    case 'delete-profile': state.settings.alignerProfiles = state.settings.alignerProfiles.filter((profile: { id: string }) => profile.id !== state.settings.alignerProfile); state.settings.alignerProfile = ''; saveSettings(); return renderPanel();
    case 'save-profile': {
      const profile = { id: uid(), name: `${realignTool()} profile ${state.settings.alignerProfiles.length + 1}`, tool: realignTool() };
      state.settings.alignerArguments = { ...state.settings.alignerArguments, [profile.id]: extraArguments() };
      state.settings.alignerProfiles = [...state.settings.alignerProfiles, profile]; state.settings.alignerProfile = profile.id; saveSettings(); return renderPanel();
    }
    case 'bwa-defaults': state.settings.reporting = { allAlignments: false, xaHitLimit: 5, xaHitLimitLowScore: 200, maxSeedOccurrence: 500, minimumScore: 30, expandTags: state.settings.reporting.expandTags }; saveSettings(); return renderPanel();
    case 'rex-defaults': state.settings.reporting = structuredClone(defaults.reporting); saveSettings(); return renderPanel();
    // Export.
    case 'export-format': setting('exportFormat', element!.dataset.value); renderPanel(); return refreshExportPreview();
    case 'clear-names': setting('exportNames', ''); renderPanel(); return refreshExportPreview();
    case 'columns-all': setting('exportColumns', [...exportColumnNames]); renderPanel(); return refreshExportPreview();
    case 'columns-default': setting('exportColumns', [...defaultExportColumns]); renderPanel(); return refreshExportPreview();
    case 'columns-none': setting('exportColumns', []); renderPanel(); return refreshExportPreview();
    case 'find-tags': return findTags();
    case 'clear-tags': setting('exportTags', []); renderPanel(); return refreshExportPreview();
    case 'export-where': {
      const select = element as HTMLSelectElement;
      const folder = select.value === 'other' ? prompt('Save in which folder?', state.settings.exportWhere)?.trim() : select.value;
      if (folder) setting('exportWhere', folder);
      renderPanel(); return refreshExportPreview();
    }
    case 'run-export': return runExport();
    case 'reveal-export': return exportPreview.last && rpc('reveal', { path: exportPreview.last.output });
    case 'give-token': {
      const box = $('#google-token') as HTMLInputElement, value = box.value.trim(); box.value = '';
      await giveGoogleToken(value);
      return renderPanel();
    }
    case 'forget-token': await rpc('credentials', { accessToken: '' }); await server('/api/browser-token', { forget: true }).catch(() => {}); googleToken = null; googleRenewed = false; return renderPanel();
    // Colours.
    case 'add-texture': return chooseFile('#texture-file', addTexture);
    case 'save-base-set': {
      const sets: BaseSet[] = state.settings.baseSets, names = new Set(sets.map(set => set.name));
      let number = 1; while (names.has(`Colours ${number}`)) number++;
      const c = state.settings.colours, set: BaseSet = { id: uid(), name: `Colours ${number}`, A: c.A ?? defaultColours.A, C: c.C ?? defaultColours.C, G: c.G ?? defaultColours.G, T: c.T ?? defaultColours.T, strength: state.settings.baseTint };
      state.settings.baseSets = [...sets, set]; lastBaseSet = set.id; renamingSet = set.id; saveSettings(); return renderPanel();
    }
    case 'update-base-set': {
      const c = state.settings.colours;
      state.settings.baseSets = state.settings.baseSets.map((set: BaseSet) => set.id === lastBaseSet ? { ...set, A: c.A, C: c.C, G: c.G, T: c.T, strength: state.settings.baseTint } : set); saveSettings(); return renderPanel();
    }
    // Settings.
    case 'reveal-name-indexes': return nameIndexes && rpc('reveal', { path: nameIndexes.directory });
    case 'reveal-index-folder': return alignerIndexes && rpc('reveal', { path: alignerIndexes.folder });
    case 'look-again-indexes': return refreshAlignerIndexes();
    case 'own-index-folder': setting('alignerIndexFolder', ''); await configure(); return refreshAlignerIndexes();
    case 'delete-name-indexes':
      if (!confirm('Delete every read name index?\n\nEach is built again the next time its BAM is opened, which reads the whole BAM. Nothing beside any BAM is touched.')) return;
      await rpc('delete-name-indexes'); for (const source of state.sources) if (source.meta.nameIndex === 'ready') source.meta.nameIndex = 'none';
      return refreshNameIndexes();
    case 'interface-size': setting('interfaceSize', element!.dataset.value); applyInterfaceSize(); return renderPanel();
    case 'coordinate-base': setting('coordinateBase', (element as HTMLSelectElement).value); return applyCoordinateBase();
    case 'theme': return applyTheme((element as HTMLSelectElement).value);
  }
}
function download(name: string, data: string, type = 'text/plain') {
  const url = URL.createObjectURL(new Blob([data], { type })), link = document.createElement('a'); link.href = url; link.download = name; link.click(); setTimeout(() => URL.revokeObjectURL(url), 1000);
}
/**
 * The view as a picture, saved and copied, as the desktop's Take Screenshot: every half and every track as drawn, the
 * names that could name a sample covered, files' and reads' alike, and those among the words drawn on a track. What it
 * covers is a best effort, worth a look before the picture goes anywhere.
 */
async function screenshot() {
  const panes = [...paneViews.values()]; if (!panes.length) throw new Error('Open a BAM first');
  const ratio = devicePixelRatio || 1, palette = theme(state.settings), area = $('#panes').getBoundingClientRect();
  const canvas = document.createElement('canvas'); canvas.width = Math.round(area.width * ratio); canvas.height = Math.round(area.height * ratio);
  const ctx = canvas.getContext('2d')!; ctx.scale(ratio, ratio);
  ctx.fillStyle = palette.panel; ctx.fillRect(0, 0, area.width, area.height);
  const at = (element: Element) => { const box = element.getBoundingClientRect(); return { x: box.left - area.left, y: box.top - area.top, w: box.width, h: box.height }; };
  let covered = 0;
  const written: (Word & { within: { y: number; h: number } })[] = [];
  const cover = (x: number, y: number, w: number, h: number) => { ctx.fillStyle = '#000'; ctx.fillRect(x - 2, y - 1, w + 4, h + 2); covered++; };
  for (const pane of panes) {
    // Each track's body as drawn, then its name, a sample's covered.
    for (const body of pane.element.querySelectorAll<HTMLElement>('.track-body')) {
      const box = at(body); ctx.fillStyle = palette.background; ctx.fillRect(box.x, box.y, box.w, box.h);
      for (const picture of body.querySelectorAll('canvas')) {
        const part = at(picture), clip = { y: Math.max(part.y, box.y), bottom: Math.min(part.y + part.h, box.y + box.h) };
        if (clip.bottom <= clip.y || !picture.width) continue;
        const scale = picture.width / part.w;
        ctx.drawImage(picture, 0, (clip.y - part.y) * scale, picture.width, (clip.bottom - clip.y) * scale, part.x, clip.y, part.w, clip.bottom - clip.y);
        for (const word of wordsOn(picture)) written.push({ ...word, x: part.x + word.x, y: part.y + word.y, within: box });
      }
      for (const line of body.querySelectorAll('.marker-line')) { const mark = at(line); ctx.fillStyle = palette.marker; ctx.fillRect(mark.x + mark.w / 2 - 0.75, box.y, 1.5, box.h); }
    }
    for (const gutter of pane.element.querySelectorAll<HTMLElement>('.gutter')) {
      const box = at(gutter); ctx.fillStyle = palette.panel; ctx.fillRect(box.x, box.y, box.w, box.h);
      for (const label of gutter.querySelectorAll<HTMLElement>('strong, small')) {
        const text = label.textContent ?? '', place = at(label); if (!text.trim()) continue;
        ctx.font = getComputedStyle(label).font; ctx.textBaseline = 'top';
        const width = Math.min(place.w, ctx.measureText(text).width);
        if (label.matches('[data-sensitive]')) cover(place.x, place.y, width, place.h);
        else { ctx.fillStyle = label.matches('small') ? palette.dim : palette.text; ctx.fillText(text, place.x, place.y + 1, place.w); }
      }
    }
    const header = pane.element.querySelector<HTMLInputElement>('.split-header input');
    if (header) { const box = at(header); ctx.fillStyle = palette.text; ctx.font = `11px ${fonts.mono}`; ctx.textBaseline = 'middle'; ctx.fillText(header.value, box.x + 6, box.y + box.h / 2); }
  }
  // The engine tells which of the words drawn could name a sample, as desktop REX does. With no answer, all are covered.
  if (written.length) {
    const paths = [...state.tracks.map(track => track.path), ...(state.fusionsFile ? [state.fusionsFile] : [])];
    const found = await rpc<boolean[]>('cover', { texts: written.map(word => word.text), bams: bamSources().map(sourceInput), paths }).then(reply => reply.result, () => written.map(() => true));
    written.forEach((word, index) => {
      const top = Math.max(word.y, word.within.y), bottom = Math.min(word.y + word.height, word.within.y + word.within.h);
      if (found[index] && bottom > top) cover(word.x, top, word.width, bottom - top);
    });
  }
  const blob = await new Promise<Blob | null>(resolve => canvas.toBlob(resolve, 'image/png')); if (!blob) throw new Error('Could not take a screenshot');
  const name = `REX ${new Date().toISOString().slice(0, 19).replace('T', ' at ').replace(/:/g, '.')}.png`;
  const url = URL.createObjectURL(blob), link = document.createElement('a'); link.href = url; link.download = name; link.click(); setTimeout(() => URL.revokeObjectURL(url), 1000);
  try { await navigator.clipboard.write([new ClipboardItem({ 'image/png': blob })]); } catch {}
  log('info', 'screenshot', `${name}, ${covered} covered`);
  toast(`Screenshot saved and copied, ${counted(covered, 'name')} covered. Check it before sharing`);
}

// Chrome: the toolbar, the rail and the status bar follow the state.
const shownHTML = new WeakMap<Element, string>();
function setHTML(element: Element, html: string) { if (shownHTML.get(element) !== html) { element.innerHTML = html; shownHTML.set(element, html); } }
/** What follows the view as it moves: the region box, its width and the history buttons. */
function updateRegionChrome() {
  const open = state.sources.length > 0, view = state.locus;
  if (document.activeElement !== $('#locus')) { const value = open ? displayLocus(view, baseOffset()) : ''; if ($('#locus').value !== value) $('#locus').value = value; }
  $('#locus-clear').hidden = !open || $('#locus').value === displayLocus(view, baseOffset());
  setText($('#span'), open ? `${grouped(view.end - view.start)} bp` : '');
  $('#back').disabled = state.cursor <= 0; $('#forward').disabled = state.cursor >= state.history.length - 1;
  $('#compare-locus').hidden = !state.compare; if (state.compare) setText($('#compare-locus span'), displayLocus(state.compare, baseOffset()));
  for (const pane of paneViews.values()) {
    const input = pane.element.querySelector<HTMLInputElement>('.split-header input');
    if (input && document.activeElement !== input) input.value = displayLocus(region(pane.pane), baseOffset());
  }
  drawZoomSlider();
}
// The toolbar's zoom, as the desktop's ZoomSlider: out on the left, in on the right, and between them a track from the
// whole chromosome to 40 bp, each tenfold marked and the stretch where reads show darker, so how far out reads still
// show is seen before zooming there; its knob, a grey pill, says the view's width.
const ZOOM_TRACK = 196, ZOOM_KNOB = 48, ZOOM_HEIGHT = 18;
/** How near an end of the track, in its points, a drag goes all the way to it, as the desktop's. */
const ZOOM_END_SNAP = 3;
const zoomScale = () => { const length = contigLength(state.locus); return new ZoomScale(length < Number.MAX_SAFE_INTEGER ? length : state.locus.end - state.locus.start); };
/** The knob's middle for a place on the scale: from half its width in from one end to as far in from the other, so the pill stays on the track. */
const knobX = (position: number) => ZOOM_KNOB / 2 + (ZOOM_TRACK - ZOOM_KNOB) * position;
function drawZoomSlider() {
  const track = $('#zoom-track'), scale = zoomScale(), width = state.locus.end - state.locus.start, mid = ZOOM_HEIGHT / 2;
  const at = (value: number) => Math.round(value * 100) / 100, x = knobX(scale.position(width)), reads = knobX(scale.readsFrom);
  const pill = `x="${at(x - ZOOM_KNOB / 2)}" y="${mid - 8}" width="${ZOOM_KNOB}" height="16" rx="8"`;
  setHTML(track, `<svg width="${ZOOM_TRACK}" height="${ZOOM_HEIGHT}" viewBox="0 0 ${ZOOM_TRACK} ${ZOOM_HEIGHT}" aria-hidden="true">`
    + `<rect class="zoom-bar" x="0" y="${mid - 1.5}" width="${ZOOM_TRACK}" height="3" rx="1.5"/>`
    // Where reads show, and a mark at each tenfold: 100 bp, 1 kb, 10 kb and on.
    + `<rect class="zoom-reads" x="${at(reads)}" y="${mid - 1.5}" width="${at(ZOOM_TRACK - reads)}" height="3" rx="1.5"/>`
    + scale.tenfolds.map(mark => `<rect class="zoom-tick" x="${Math.round(knobX(mark)) - 0.5}" y="${mid - 3}" width="1" height="6"/>`).join('')
    // The knob, grey between the bar's ground and its track, the width on it.
    + `<rect class="zoom-knob" ${pill}/><rect class="zoom-knob-edge" ${pill}/><text class="zoom-label" x="${at(x)}" y="${mid}">${ZoomScale.label(width)}</text></svg>`);
  track.setAttribute('aria-valuenow', String(Math.round(scale.position(width) * 1000)));
  track.setAttribute('aria-valuetext', `${grouped(width)} bp`);
}
/** A drag along the zoom: the view where it began, which every step zooms from, and where on the knob it took hold, kept under the pointer, 0 for a press off the knob. */
let zoomDrag: { from: Locus; grabbed: number; id: number } | null = null;
function slideZoom(event: PointerEvent) {
  if (!zoomDrag) return;
  // Interface size zooms the toolbar, so the track's pixels on screen are that many of its own.
  const box = $('#zoom-track').getBoundingClientRect(), x = (event.clientX - box.left) * ZOOM_TRACK / Math.max(1, box.width);
  const run = ZOOM_TRACK - ZOOM_KNOB;
  zoomToWidth(zoomScale().width(ZoomScale.held((x - zoomDrag.grabbed - ZOOM_KNOB / 2) / run, ZOOM_END_SNAP / run)), zoomDrag.from);
  readOnceRested('main');
}
/**
 * The track only where the toolbar has room for it, its buttons always, as the desktop's ViewThatFits: put back, then
 * taken out again if the bar no longer fits, whenever the window or what the bar holds changes.
 */
function fitZoomTrack() {
  const bar = $('.toolbar'), control = $('#zoom-control');
  control.classList.remove('narrow');
  if (bar.scrollWidth > bar.clientWidth) control.classList.add('narrow');
}
function attachZoomSlider() {
  new ResizeObserver(fitZoomTrack).observe($('.toolbar'));
  const track = $('#zoom-track');
  track.title = `Zoom: drag the knob, or click where to go, from the whole chromosome at the left to ${MINIMUM_SPAN} bp at the right. `
    + `The knob says the view's width. Reads show in the darker stretch, below ${grouped(READ_SPAN_LIMIT)} bp.`;
  track.addEventListener('pointerdown', (event: PointerEvent) => {
    if (event.button || !state.sources.length) return;
    // Kept from taking the keyboard, so the arrows still pan once the drag is done.
    event.preventDefault();
    const box = track.getBoundingClientRect(), x = (event.clientX - box.left) * ZOOM_TRACK / Math.max(1, box.width);
    const held = x - knobX(zoomScale().position(state.locus.end - state.locus.start));
    zoomDrag = { from: { ...state.locus }, grabbed: Math.abs(held) <= ZOOM_KNOB / 2 ? held : 0, id: event.pointerId };
    track.setPointerCapture(event.pointerId);
    slideZoom(event);
  });
  track.addEventListener('pointermove', (event: PointerEvent) => { if (zoomDrag?.id === event.pointerId) slideZoom(event); });
  // Let go, the view is where the button came up, which a step of the drag may not have reached, and is read at once.
  const letGo = (event: PointerEvent, up: boolean) => {
    if (zoomDrag?.id !== event.pointerId) return;
    if (up) slideZoom(event);
    zoomDrag = null; readNow('main');
  };
  track.addEventListener('pointerup', event => letGo(event, true)); track.addEventListener('pointercancel', event => letGo(event, false));
  // With the keyboard on it, as VoiceOver adjusts the desktop's: right or up zooms in, left or down out.
  track.addEventListener('keydown', (event: KeyboardEvent) => {
    const factor = ['ArrowRight', 'ArrowUp'].includes(event.key) ? 0.5 : ['ArrowLeft', 'ArrowDown'].includes(event.key) ? 2 : 0;
    if (!factor || !state.sources.length) return;
    event.preventDefault(); event.stopPropagation(); zoomInPlace(factor);
  });
}
/**
 * An empty window's ways to open a file, each with its key as Keybindings has it now, as the desktop's: a shared server
 * opens files by their address alone, so there it lists that way under a heading of its own.
 */
function drawWelcome() {
  const hosted = hostedServer();
  const ways: [string, string][] = hosted ? [['openURL', 'A BAM or CRAM in a bucket or at an https address']]
    : [['open', 'A BAM or CRAM, its index beside it'], ['openTrack', 'Variants, BEDs or tables'], ['openURL', 'A file in a bucket or at a URL']];
  setText($('#welcome-heading'), hosted ? 'Open a file by its address' : 'Drop a file here');
  setHTML($('#open-ways'), ways.map(([id, what]) => `<div class="open-way"><kbd>${escape(keyOf(id))}</kbd><span>${escape(what)}</span></div>`).join(''));
}
function updateChrome() {
  sayHolds();
  const mode = themeMode(state.settings);
  document.body.classList.toggle('dark', mode !== 'light'); document.body.classList.toggle('matrix', mode === 'matrix');
  // The wrapper draws its terminal pane in the page's theme.
  if (wrapper && themeTold !== mode) { themeTold = mode; wrapper.postMessage({ theme: mode }); }
  statusRunner().redraw();
  const open = state.sources.length > 0, bams = state.sources.filter(source => source.kind === 'bam');
  setText($('#workspace-name'), bams.length === 1 ? trackTitle(bams[0]) : bams.length ? `${bams.length} BAMs` : 'No file');
  $('#workspace-name').classList.toggle('empty', !bams.length); $('#workspace-name').title = bams.map(source => trackTitle(source)).join('\n');
  $('#welcome').hidden = open; if (!open) drawWelcome();
  updateRegionChrome();
  $('#copy-region').hidden = !open;
  for (const id of ['zoom-in', 'zoom-out', 'split', 'hover', 'hover-menu', 'screenshot', 'reload-view']) $('#' + id).disabled = !open;
  $('#zoom-control').classList.toggle('off', !open); $('#zoom-track').setAttribute('aria-disabled', String(!open));
  $('#split').classList.toggle('on', !!state.compare);
  $('#hover').classList.toggle('on', !!state.settings.readCard);
  if (!state.settings.readCard && readCardElement()) hideReadCard();
  setHTML($('#wheel-mode'), state.settings.scrollZooms ? `${icon('zoom-in')}<span>Wheel zooms</span>` : `${icon('updown')}<span>Wheel scrolls</span>`);
  $('#wheel-mode').title = state.settings.scrollZooms ? 'Scrolling up and down zooms; hold ⌘ to scroll the reads' : 'Scrolling up and down scrolls the reads; hold ⌘ to zoom';
  if (capabilities?.threads) setHTML($('#thread-count'), `${icon('bolt')}<span>${capabilities.threads} threads</span>`);
  const meta = bams[0]?.meta;
  $('#build').hidden = !meta?.build; setText($('#build'), meta?.build ? `V${meta.build}` : '');
  $('#clear-focus').hidden = !state.pinned.length;
  $('#selected-chip').hidden = !state.selected.size; setText($('#selected-chip'), `${grouped(pickedCount())} selected`);
  $('#ghost-chip').hidden = !state.ghost;
  setHTML($('#ghost-chip'), state.ghost ? `${icon('square-dashed')}<span class="mono">ghost ${escape(state.ghost.origin)} ${escape(state.ghost.cigar)}</span><button data-action="clear-ghost" title="Stop drawing the candidate placement" aria-label="Stop drawing the candidate placement">${icon('xmark')}</button>` : '');
  document.querySelectorAll<HTMLElement>('.rail [data-parked]').forEach(button => button.hidden = !state.settings.parkedPanels);
  if (!state.settings.parkedPanels && parked.includes(state.panel) && !$('#inspector').hidden) { state.panel = 'settings'; renderPanel(); }
  // As the desktop's Multimap gathers again when the selection grows or shrinks.
  if (state.panel === 'multimap' && !$('#inspector').hidden && state.settings.parkedPanels && multimapCount !== state.selected.size) attempt(loadMultimap);
  $('#selection-badge').hidden = !state.selected.size; setText($('#selection-badge'), String(pickedCount()));
  const reference = $('#reference-state');
  reference.classList.toggle('missing', !!bams.length && !meta?.reference);
  setHTML(reference, !bams.length ? '' : meta?.reference ? `${icon('seal')}<span>${escape(meta.reference.split('/').pop())}</span>` : `${icon('warning')}<span>No reference for this genome build</span>`);
  reference.title = meta?.reference ?? meta?.referenceProblem ?? meta?.referenceMismatch ?? 'The web version reads bases for GRCh38 BAMs only, for now';
  // A greyed panel's tip says why, as the desktop's; the name shows at once beside the rail.
  document.querySelectorAll<HTMLButtonElement>('.rail [data-panel]').forEach(button => { if (['filter', 'coverage', 'selection', 'export'].includes(button.dataset.panel!)) { button.disabled = !open; button.title = open ? '' : 'Open a BAM first'; } });
  // Last, once the bar holds what it now says.
  fitZoomTrack();
}

// Opening: a path or address goes to the engine; files chosen in the browser are copied for it first.
async function openSource(spec: SourceSpec, at?: string) {
  const path = spec.path.trim(); if (!path) return;
  if (openingPaths.has(path) || state.sources.some(source => source.path === path)) { log('info', 'open', 'That BAM is already open'); return; }
  openingPaths.add(path); sayHolds();
  try {
    const started = performance.now();
    const { result } = await rpc('open', { path, ...(spec.index?.trim() ? { index: spec.index.trim() } : {}), ...(at ? { at, base: state.settings.coordinateBase } : {}) });
    state.sources = state.sources.filter(source => !source.demo && source.kind !== 'track');
    const source: Source = { id: uid(), kind: 'bam', path, ...(spec.index?.trim() ? { index: spec.index.trim() } : {}),
      label: spec.label?.trim() || (path.split('?')[0].split('/').pop() ?? 'Alignment'), meta: result };
    state.sources.push(source);
    log('info', 'open', `${counted(result.contigs.length, 'contig')} in ${Math.round(performance.now() - started)} ms${result.reference ? '' : ', no reference'}${result.billedTo ? ', its reads billed, as it is requester pays' : ''}`);
    // A BAM without bases is an error to see, not a quiet note: why goes to Problems, a toast and the Reference row.
    const missing = result.reference ? null : result.referenceProblem ?? result.referenceMismatch ?? 'No reference for this BAM, so its reads show without bases';
    if (missing) { log('error', 'reference', 'A BAM opened without its reference, in the Problems panel', `${source.label}: ${missing}`); toast(missing); }
    if ((at || state.sources.filter(s => s.kind === 'bam').length === 1) && result.first && !state.tracks.length && !state.fusions.length) jump(result.first);
    layout(); renderPanel();
    // Built unasked under 4 GB, as the desktop builds it; a bigger one waits for a yes in Settings.
    if (result.nameIndex === 'none' && (result.bytes ?? Infinity) < 4 * 1024 ** 3) attempt(() => buildNames(source));
    if (state.panel === 'coverage') attempt(surveyCoverage);
  } finally { openingPaths.delete(path); sayHolds(); }
}
/** Text from a locus box: a region as the engine parses it for this BAM, else a gene name. */
async function resolveRegion(text: string): Promise<Locus> {
  const source = state.sources.find(s => s.kind === 'bam' && !s.demo);
  if (!source) return parseLocus(text, state.sources[0]?.meta?.contigs, baseOffset());
  const { result } = await rpc<Locus | null>('locus', { ...sourceInput(source), text, base: state.settings.coordinateBase });
  if (result) return result;
  // A locus wins when it parses, as on the desktop; then a gene by its name.
  return geneLocus((await rpc<GeneInfo>('gene', { ...geneOptions(), name: text.trim() })).result);
}

let openMode: 'local' | 'url' = 'local';
function updateOpenDialog() {
  const path = $('#open-path').value.trim(), cloud = path.startsWith('gs://'), http = /^https?:\/\//.test(path), remote = cloud || http;
  $('#open-title').textContent = openMode === 'url' ? 'Open a BAM or CRAM by URL' : 'Open a BAM or CRAM';
  $('#open-path-label').textContent = openMode === 'url' ? 'BAM OR CRAM URL' : 'BAM OR CRAM';
  $('#open-path').placeholder = openMode === 'url' ? 'gs://bucket/path.bam or .cram, or a signed https:// URL' : '/path/to/sample.bam';
  $('#choose-alignment').hidden = openMode === 'url';
  // A shared server reads a bucket only with the person's own token: the box for it, and the command that prints it, while
  // the session has none. On one person's Mac their gcloud login opens it.
  const asksToken = cloud && hostedServer() && !googleToken;
  $('#cloud-open-note').hidden = !cloud || hostedServer(); $('#open-token').hidden = !asksToken; $('#url-index-field').hidden = !http;
  $('#remote-open-notes').hidden = !(remote || openMode === 'url');
  $('#local-open-options').hidden = remote || openMode === 'url'; $('#local-file-options').hidden = openMode === 'url';
  let signed = false;
  try { signed = http && new URL(path).searchParams.size > 0; } catch {}
  $('#signed-index-note').hidden = !signed; $('#suggest-index').disabled = signed; $('#open-index').required = signed;
  $('#open-submit').disabled = !path || (openMode === 'url' && !remote) || (signed && !$('#open-index').value.trim());
}
function showOpenDialog(mode: 'local' | 'url') {
  // A shared server opens a BAM by address only: it takes no uploads, and its own disk is not for patient data.
  openMode = hostedServer() ? 'url' : mode; $('#open-form').reset(); $('#local-open-options').open = false;
  $('#upload-status').textContent = ''; $('#folder-files').replaceChildren(); chosenFiles.clear();
  updateOpenDialog(); $('#open-dialog').showModal(); $('#open-path').focus();
}
const chosenFiles = new Map<string, File>();
const fileKey = (file: File) => file.webkitRelativePath || file.name;
function indexFor(file: File): File | undefined {
  const key = fileKey(file), folder = key.slice(0, key.length - file.name.length);
  return alignmentIndexNames(file.name).map(name => chosenFiles.get(folder + name)).find(Boolean);
}
async function uploadAlignment(file: File) {
  const index = indexFor(file);
  $('#upload-status').hidden = false;
  if (!index) { $('#upload-status').textContent = `Choose the index for ${file.name} as well (.${/\.cram$/i.test(file.name) ? 'crai' : 'bai or .csi'}).`; return false; }
  const batch = uid(), uploaded = new Map<string, string>();
  for (const selected of [file, index]) {
    $('#upload-status').textContent = `Copying ${selected.name}…`;
    const response = await fetch(`/api/upload?batch=${batch}&name=${encodeURIComponent(selected.name)}`, { method: 'POST', headers: { 'X-REX-Token': token }, body: selected });
    const data = await response.json(); if (!response.ok) throw new Error(data.error); uploaded.set(selected.name, data.path); uploads.add(data.path);
    originalNames.set(data.path, [file.name, index.name]);
  }
  await openSource({ path: uploaded.get(file.name)!, index: uploaded.get(index.name) });
  chosenFiles.delete(fileKey(file)); return true;
}
function startDemo() {
  state.sources = [{ id: uid(), kind: 'bam', demo: true, label: 'Synthetic demo', meta: { contigs: [{ name: 'chr17', length: 83257441 }] } }];
  state.history = []; state.cursor = -1; state.selected.clear(); state.read = null;
  jump({ contig: 'chr17', start: 7668000, end: 7670000 }); layout(); renderPanel();
}

// Files a panel opens: chosen in the browser they are copied for the engine first, as alignments are.
async function uploaded(file: File) {
  const response = await fetch(`/api/upload?batch=${uid()}&name=${encodeURIComponent(file.name)}`, { method: 'POST', headers: { 'X-REX-Token': token }, body: file });
  const data = await response.json(); if (!response.ok) throw new Error(data.error);
  originalNames.set(data.path, [file.name]);
  return data.path as string;
}
function chooseFile(id: string, then: (file: File) => Promise<unknown>) {
  // A texture or a session is read in the page; anything else would be uploaded, which a shared server does not take.
  if (hostedServer() && !['#texture-file', '#session-file'].includes(id)) throw new Error('On a shared server, give the file\'s gs:// or https address in the box');
  const input = $(id) as HTMLInputElement;
  input.onchange = () => { const file = input.files?.[0]; input.value = ''; if (file) attempt(() => then(file)); };
  input.click();
}
const isVariantFile = (path: string) => /\.(vcf|vcf\.gz|bcf)$/i.test(path.split('?')[0]);
/** Without a BAM, a track or table is still shown, on the reference's contigs, where its first entry is. */
async function showWithoutBam(at?: Locus) {
  if (state.sources.length) return;
  const reference = capabilities?.reference;
  const contigs = reference ? (await rpc<{ name: string; length: number }[]>('reference', { reference: reference.path, ...(reference.index ? { referenceIndex: reference.index } : {}) })).result : [];
  state.sources = [{ id: uid(), kind: 'track', label: 'Tracks', meta: { contigs, build: 38 } }];
  if (at) jump(clampLocus(at, contigs.find(contig => contig.name === at.contig)?.length ?? Number.MAX_SAFE_INTEGER));
}

// Structural variants.
async function openVariants(path: string) {
  path = path.trim(); if (!path) return;
  if (state.variantFiles.some(file => file.path === path)) { log('info', 'variants', 'That VCF is already open'); return; }
  const { result } = await rpc<{ structural: boolean; count: number; variants: StructuralVariant[]; first: Locus | null; damagedAfter: number | null }>('structural-variants', { path });
  for (const variant of result.variants) variant.file = path;
  state.variantFiles.push({ path, structural: result.structural, count: result.count, variants: result.variants });
  if (!state.tracks.some(track => track.path === path)) state.tracks.push({ path, kind: 'variants' });
  askTracksAgain();
  log('info', 'variants', `opened, ${counted(result.count, result.structural ? 'SV' : 'variant')}`);
  if (result.damagedAfter !== null) {
    const damaged = `${shownName(path)} is damaged part way, so the rest of it is missing. Read before that: ${counted(result.damagedAfter, 'record')}. Copy or make the file again, then open it again.`;
    log('warning', 'variants', 'A warning, in the Problems panel', damaged); toast(damaged);
  }
  await showWithoutBam(result.first ?? undefined);
  layout(); renderPanel();
}
function closeVariants(path: string) {
  state.variantFiles = state.variantFiles.filter(file => file.path !== path);
  const index = state.tracks.findIndex(track => track.path === path);
  if (index >= 0) removeTrack(index);
  if (state.activeVariant && !state.variantFiles.some(file => file.variants.includes(state.activeVariant!))) { state.activeVariant = null; state.version++; }
  log('info', 'variants', 'closed'); forgetTrackOnlyView(); layout(); renderPanel();
}
function removeTrack(index: number) {
  const [track] = state.tracks.splice(index, 1);
  if (track) attempt(() => rpc('close-track', { path: track.path }));
  if (track && isVariantTrack(track)) state.variantFiles = state.variantFiles.filter(file => file.path !== track.path);
  if (state.selectedFeature?.track === index) { state.selectedFeature = null; selectedFeatureRow = null; }
  else if (state.selectedFeature && state.selectedFeature.track > index) state.selectedFeature = { ...state.selectedFeature, track: state.selectedFeature.track - 1 };
  askTracksAgain();
}
/** With every file closed and no BAM, there is nothing to show. */
function forgetTrackOnlyView() {
  if (state.sources.every(source => source.kind === 'track') && !state.tracks.length && !state.fusions.length) { state.sources = []; state.compare = null; }
}

// Fusions.
async function loadFusions(path: string) {
  path = path.trim(); if (!path) return;
  const found = (await rpc<Fusion[]>('fusions', { path })).result.sort((a, b) => b.total - a.total);
  state.fusions = found; state.fusionsFile = path; state.activeFusion = null; state.fusionSupport = null;
  log('info', 'fusions', `${counted(found.length, 'fusion')} read`);
  await showWithoutBam(found[0] ? around(found[0].up.edge, viewContig(found[0].up.chromosome), 1200) : undefined);
  layout(); renderPanel();
}
function closeFusions() {
  Object.assign(state, { fusions: [], fusionsFile: null, activeFusion: null, fusionSupport: null, fusionPending: false, fusionOnlyCounts: false });
  log('info', 'fusions', 'closed'); forgetTrackOnlyView(); layout(); renderPanel();
}
/** A fusion opened across the split: its up end on the left, its down end on the right, each junction pinned. */
function showFusion(fusion: Fusion) {
  state.activeFusion = fusion; state.fusionSupport = null; state.fusionOnlyCounts = false;
  state.fusionPending = state.sources.some(source => source.kind === 'bam' && !source.demo);
  const up = around(fusion.up.edge, viewContig(fusion.up.chromosome), 1200), down = around(fusion.down.edge, viewContig(fusion.down.chromosome), 1200);
  state.markers = [{ contig: up.contig, position: fusion.up.edge }, { contig: down.contig, position: fusion.down.edge }];
  if (state.pinned.length) { state.pinned = []; state.focusName = null; state.version++; }
  jump(up); state.compare = clampLocus(down, contigLength(down));
  log('info', 'fusions', 'showing one');
  layout(); renderPanel(); updateChrome();
}
/**
 * Once both halves hold the reads around their breakends, every fragment with a read at each, counted per BAM, then
 * pinned and the rest greyed, so they take the top rows on both sides.
 */
let supportSerial = 0;
async function checkFusionSupport() {
  const fusion = state.activeFusion, bams = state.sources.filter(source => source.kind === 'bam' && !source.demo);
  if (!state.fusionPending || !fusion || !state.compare || !bams.length) return;
  const upContig = viewContig(fusion.up.chromosome), downContig = viewContig(fusion.down.chromosome);
  const holds = (view: TrackView | undefined, contig: string, edge: number) => !!view?.data && !view.pending && view.data.locus.contig === contig && view.data.locus.start <= edge && edge < view.data.locus.end;
  if (!bams.every(source => holds(trackViews.get(`${source.id}:main`), upContig, fusion.up.edge) && holds(trackViews.get(`${source.id}:compare`), downContig, fusion.down.edge))) return;
  state.fusionPending = false;
  const serial = ++supportSerial, support: Record<string, number> = {}, shared = new Set<string>();
  for (const source of bams) {
    const { result } = await rpc<{ count: number; hashes: string[] } | null>('fusion-support', { ...sourceInput(source), sourceID: source.id, upContig, upEdge: fusion.up.edge, downContig, downEdge: fusion.down.edge });
    if (serial !== supportSerial || state.activeFusion !== fusion) return;
    // The engine moved on to another window meanwhile: asked again once the halves settle.
    if (!result) { state.fusionPending = true; return; }
    support[source.id] = result.count; for (const hash of result.hashes) shared.add(hash);
  }
  state.fusionSupport = support; renderPanel();
  if (!shared.size || state.fusionOnlyCounts) return;
  state.pinned = [...shared]; state.focusMode = 'isolate'; state.focusName = null; state.version++;
  updateChrome(); scheduleDraw(true);
}
function addFabricatedFusion() {
  const up = typedPlace(madeDraft.upPlace), down = typedPlace(madeDraft.downPlace); if (!up || !down) return;
  state.making = false; state.madeFusions++;
  const fusion = fabricated(state.madeFusions, { gene: madeDraft.upGene.trim(), chromosome: up[0], position: up[1], orientation: madeDraft.upOrientation },
    { gene: madeDraft.downGene.trim(), chromosome: down[0], position: down[1], orientation: madeDraft.downOrientation });
  state.fusions.unshift(fusion);
  attempt(async () => { await showWithoutBam(around(fusion.up.edge, viewContig(fusion.up.chromosome), 1200)); showFusion(fusion); });
}

// Tables: staged with the columns their headings suggest, laid out as the column picker says, then drawn as a track.
async function openTable(path: string) {
  path = path.trim(); if (!path) return;
  if (isVariantFile(path)) return openVariants(path);
  const { result } = await rpc<{ name: string; columns: string[]; rows: number; preview: string[][]; guess: FeatureLayout | null }>('table', { path });
  state.stagedTable = { path, name: result.name, columns: result.columns, rows: result.rows, preview: result.preview,
    layout: result.guess ?? { contig: 0, start: Math.min(1, result.columns.length - 1), end: null, label: null, zeroBased: /\.bed$/i.test(path) } };
  showColumnPicker();
}
function showColumnPicker() {
  const staged = state.stagedTable; if (!staged) return;
  const options = (chosen: number | null, none?: string) => (none ? `<option value=""${chosen === null ? ' selected' : ''}>${escape(none)}</option>` : '')
    + staged.columns.map((column, index) => `<option value="${index}"${chosen === index ? ' selected' : ''}>${escape(column)}</option>`).join('');
  $('#table-title').textContent = `Make a track of ${staged.name}`;
  $('#table-about').textContent = `${counted(staged.rows, 'row')}, ${counted(staged.columns.length, 'column')}. Chromosome and start place each row; an end makes it a range rather than a point. The label is drawn beside each, and a click shows the whole row.`;
  $('#table-contig').innerHTML = options(staged.layout.contig); $('#table-start').innerHTML = options(staged.layout.start);
  $('#table-end').innerHTML = options(staged.layout.end, 'None, a point'); $('#table-label').innerHTML = options(staged.layout.label, 'None');
  $('#table-base').value = staged.layout.zeroBased ? '0' : '1'; $('#table-name').value = staged.name;
  updateColumnPicker(); $('#table-dialog').showModal();
}
function updateColumnPicker() {
  const staged = state.stagedTable; if (!staged) return;
  const number = (id: string) => $(id).value === '' ? null : Number($(id).value);
  staged.layout = { contig: Number($('#table-contig').value), start: Number($('#table-start').value), end: number('#table-end'), label: number('#table-label'), zeroBased: $('#table-base').value === '0' };
  $('#table-start-label').firstChild.textContent = staged.layout.end === null ? 'POSITION' : 'START';
  const shownColumns = [staged.layout.contig, staged.layout.start, staged.layout.end, staged.layout.label].filter((column): column is number => column !== null);
  $('#table-preview').innerHTML = `<table><thead><tr>${shownColumns.map(column => `<th>${escape(staged.columns[column])}</th>`).join('')}</tr></thead><tbody>${staged.preview.map(row => `<tr>${shownColumns.map(column => `<td data-sensitive>${escape(row[column] ?? '')}</td>`).join('')}</tr>`).join('')}</tbody></table>`;
}
function addStagedTrack() {
  const staged = state.stagedTable; if (!staged) return;
  const name = $('#table-name').value.trim() || staged.name;
  state.tracks.push({ path: staged.path, kind: 'features', layout: staged.layout, name, count: staged.rows, columns: staged.columns,
    labelHeading: staged.layout.label !== null ? staged.columns[staged.layout.label] : undefined });
  state.stagedTable = null; askTracksAgain();
  log('info', 'tracks', 'added a table');
  attempt(async () => { await showWithoutBam(); layout(); renderPanel(); });
}

// Focus: reads pinned to the top rows, highlighted or the rest greyed, as searching a read, Pin All or a fusion pins them.
function pinReads(hashes: string[], name: string | null = null) {
  state.pinned = hashes; state.focusName = name;
  if (state.focusMode === 'normal') state.focusMode = 'highlight';
  state.version++; for (const view of trackViews.values()) view.scroll.scrollTop = 0;
  updateChrome(); scheduleDraw(true); renderPanel();
}
function clearFocus() { state.pinned = []; state.focusMode = 'normal'; state.focusName = null; state.version++; updateChrome(); scheduleDraw(true); renderPanel(); }

// The theme, the interface size and the coordinate base.
const nextTheme = () => { const order = ['light', 'dark', 'matrix'], next = order[(order.indexOf(themeMode(state.settings)) + 1) % 3]; applyTheme(next); };
function applyTheme(mode: string) {
  state.settings.themeMode = mode; state.settings.dark = mode !== 'light'; saveSettings();
  for (const key of [...Object.keys(state.settings.colours)]) void key;
  updateChrome(); renderPanel(); scheduleDraw(true);
}
function applyInterfaceSize() { document.documentElement.style.setProperty('--ui-scale', String(Number.parseInt(state.settings.interfaceSize) / 100 || 1)); scheduleDraw(true); }
/** The side panel's width, as desktop REX's PanelDivider sets it: between 260 and 700 points, kept by this browser and in sessions. */
const panelWidthOf = (width: number) => Math.min(700, Math.max(260, Math.round(width) || 360));
function applyPanelWidth() { document.documentElement.style.setProperty('--panel-width', `${panelWidthOf(state.settings.panelWidth)}px`); }
$('#panel-divider').addEventListener('pointerdown', (event: PointerEvent) => {
  const divider = event.currentTarget as HTMLElement, startX = event.clientX, start = panelWidthOf(state.settings.panelWidth);
  // Interface size zooms the page, so a pointer's pixels are that many of the panel's.
  const zoom = Number.parseInt(state.settings.interfaceSize) / 100 || 1;
  divider.setPointerCapture(event.pointerId); divider.classList.add('dragging'); event.preventDefault();
  const move = (moved: PointerEvent) => { state.settings.panelWidth = panelWidthOf(start + (startX - moved.clientX) / zoom); applyPanelWidth(); scheduleDraw(true); };
  const end = () => { divider.classList.remove('dragging'); divider.removeEventListener('pointermove', move); saveSettings(); layout(); };
  divider.addEventListener('pointermove', move); divider.addEventListener('pointerup', end, { once: true }); divider.addEventListener('pointercancel', end, { once: true });
});
function applyCoordinateBase() { setCoordinateBase(state.settings.coordinateBase); setRulerBase(state.settings.coordinateBase); paint++; for (const pane of paneViews.values()) drawMarkers(pane); updateChrome(); renderPanel(); scheduleDraw(true); }
/** What positions a person reads and types are counted from: 0 or 1, as Settings, Coordinates says. */
function baseOffset() { return state.settings.coordinateBase === '0-based' ? 0 : 1; }

// Sessions, as desktop REX writes them (.rexsession): each tab's files, where it stood and how it drew its reads, so
// one saved here opens on the desktop and the other way round. Recent ones are remembered by this browser.
const sortCases: Record<string, string> = { 'Start position': 'start', 'Strand': 'strand', 'Fragment strand': 'fragmentStrand', 'Soft clip': 'softClip', 'Pair orientation': 'pairOrientation', 'Junction evidence': 'junction',
  'Base at the line': 'base', 'Mapping quality': 'mappingQuality', 'Insert size': 'insertSize', 'Tag': 'tag' };
const groupCases: Record<string, string> = { 'None': 'none', 'Junction evidence': 'junction', 'Clipped side': 'clips', 'Strand': 'strand', 'Pair orientation': 'pairOrientation' };
const colourCases: Record<string, string> = { 'None': 'none', 'Strand': 'strand', 'Fragment strand': 'fragmentStrand', 'Insert size': 'insertSize', 'Pair orientation': 'pairOrientation', 'Realignment verdict': 'realignment', 'Group': 'group' };
const shadeCases: Record<string, string> = { 'None': 'none', 'Mapping quality': 'mappingQuality', 'Mapping quality, low stands out': 'mappingQualityLow' };
const baseCases: Record<string, string> = { none: 'off', mismatch: 'mismatches', all: 'all' }, styleCases: Record<string, string> = { both: 'both', letter: 'letterOnly', colour: 'backgroundOnly' };
const panelCases: Record<string, string> = { realign: 'library' };
const titleOf = (cases: Record<string, string>, name: unknown) => Object.entries(cases).find(([, value]) => value === name)?.[0];
/** A file a session can keep: never a signed URL, whose query is a credential, nor a copy the server removes when it stops. */
const keepable = (path?: string) => !!path && !/^https?:\/\/[^?]*\?/.test(path) && !uploads.has(path);
const uploads = new Set<string>();
function currentSession() {
  const s = state.settings, bams = state.sources.filter(source => source.kind === 'bam' && !source.demo && keepable(source.path) && (!source.index || keepable(source.index)));
  const variants = state.tracks.filter(track => isVariantTrack(track) && keepable(track.path)), tables = state.tracks.filter(track => !isVariantTrack(track) && keepable(track.path) && track.layout && track.columns);
  const heading = (track: TrackSpec, column: number | null | undefined) => column === null || column === undefined ? undefined : track.columns![column];
  const tab: any = {
    bams: bams.map(source => ({ path: source.path, ...(source.index ? { index: source.index } : {}), ...(source.label !== shownName(source.path!) ? { label: source.label } : {}) })),
    ...(bams.length ? { locus: state.locus } : {}), ...(state.compare ? { compare: state.compare } : {}),
    variants: variants.map(track => ({ path: track.path })),
    tables: tables.map(track => ({ file: { path: track.path }, name: trackName(track), contig: heading(track, track.layout!.contig), start: heading(track, track.layout!.start),
      ...(track.layout!.end !== null ? { end: heading(track, track.layout!.end) } : {}), ...(track.layout!.label !== null ? { label: heading(track, track.layout!.label) } : {}), zeroBased: track.layout!.zeroBased })),
    ...(state.fusionsFile && keepable(state.fusionsFile) ? { fusions: { path: state.fusionsFile } } : {}),
    ...(state.activeVariant ? { structuralVariant: { id: state.activeVariant.id, contig: state.activeVariant.start.contig, position: state.activeVariant.start.position } } : {}),
    ...(state.activeFusion && state.activeFusion.filter !== FABRICATED ? { fusion: { id: state.activeFusion.id, contig: state.activeFusion.up.chromosome, position: state.activeFusion.up.position } } : {}),
    markers: state.markers,
    tracks: [...bams.flatMap((_, index) => [`coverage ${index}`, `alignments ${index}`]), 'sequence', 'genes', ...variants.map((_, index) => `variants ${index}`), ...tables.map((_, index) => `table ${index}`)],
    display: { bases: baseCases[s.bases], mismatches: styleCases[s.mismatchStyle], shadeByQuality: s.shadeQuality, shadeBy: shadeCases[s.shadeBy] ?? 'mappingQuality',
      // For a REX from before Shade by, whose shading was a switch.
      shadeByMappingQuality: s.shadeBy !== 'None', inspectsOnHover: s.hoverInspect,
      readCard: s.readCard, depthCounts: s.hoverCounts, expandsInsertions: s.expandInsertions, expandsVdjGenes: s.expandVdj, colourBy: colourCases[s.colourBy] ?? 'strand', rowHeight: String(s.rowHeight), focus: state.focusMode, pairs: s.pairs,
      softClips: s.clips, clipDetail: s.clipBases, cursorLine: s.cursorLine, reverseStrand: s.referenceMinus },
    rules: { filter: rules().filter, sortKey: sortCases[s.sortKey] ?? 'start', sortTag: s.sortTag, sortDescending: !!s.sortDescending, groupBy: groupCases[s.groupBy] ?? 'none', tagRules: s.tagRules },
    highlighted: state.pinned, selectionGrabsMates: !!s.selectionGrabsMates,
    selection: [...state.selected.values()].filter(read => read.name).map(read => ({ name: read.name, locus: `${read.contig}:${read.position + 1}`, bam: nameOf(read.source), ...(s.selectionGrabsMates ? {} : { position: read.position, flag: read.flag, ...(read.cigarHash ? { cigar: read.cigarHash } : {}) }) })),
    selected: [...new Set([...state.selected.values()].map(read => read.hash))],
    ...(state.read?.name && bams.includes(state.read.source) ? { read: { bam: bams.indexOf(state.read.source), name: state.read.name, position: state.read.position, flag: state.read.flag, ...(state.read.cigarHash ? { cigar: state.read.cigarHash } : {}) } } : {}),
    ...(!$('#inspector').hidden ? { panel: panelCases[state.panel] ?? state.panel } : {}), panelWidth: panelWidthOf(state.settings.panelWidth),
  };
  return { version: 1, activeTab: 0, tabs: [tab] };
}
interface RecentSession { name: string; saved: string; session: any }
function recentSessions(): RecentSession[] { try { return JSON.parse(localStorage.getItem('rex-web-recent') ?? '[]'); } catch { return []; } }
function rememberSession(name: string, session: any) {
  const recent = [{ name, saved: new Date().toISOString(), session }, ...recentSessions().filter(entry => entry.name !== name)].slice(0, 8);
  try { localStorage.setItem('rex-web-recent', JSON.stringify(recent)); } catch {}
  renderRecent();
}
function renderRecent() {
  const recent = recentSessions();
  $('#recent-sessions').innerHTML = recent.length ? `<small class="menu-heading">Open Recent Session</small>${recent.map((entry, index) => `<button data-recent="${index}" data-sensitive>${escape(entry.name)}</button>`).join('')}<button data-recent="clear">Clear Menu</button><hr>` : '';
}
let sessionName = '';
function saveSession(askName: boolean) {
  const name = askName || !sessionName ? prompt('Save the session as', sessionName || 'workspace')?.trim() : sessionName;
  if (!name) return;
  sessionName = name.replace(/\.(rexsession|rexwebsession|json)$/i, '');
  const session = currentSession(), left = state.sources.filter(source => source.kind === 'bam' && !source.demo).length - session.tabs[0].bams.length;
  download(`${sessionName}.rexsession`, JSON.stringify(session, null, 2), 'application/json');
  rememberSession(sessionName, session); log('info', 'session', 'saved');
  if (left > 0) toast(`${counted(left, 'BAM')} left out: a signed URL is a credential, and a copy chosen in the browser is gone when the server stops`);
}
/** A read a session picked, in the BAM of the name it gives: none for a BAM not open, or a record it does not tell from its mate. */
function sessionPick(pick: any): InspectedRead | null {
  const bams = bamSources(), source = bams.find(candidate => nameOf(candidate) === pick?.bam) ?? bams.find(candidate => candidate.label === pick?.bam);
  const [, contig, first] = /^(.+):([\d,]+)$/.exec(String(pick?.locus ?? '')) ?? [], position = pick?.position ?? Number(first?.replaceAll(',', '')) - 1;
  if (!source || !contig || typeof pick.name !== 'string' || !Number.isInteger(position) || !state.settings.selectionGrabsMates && !Number.isInteger(pick.flag)) return null;
  return { source, contig, position, end: position + 1, flag: pick.flag ?? 0, hash: nameHash(pick.name), name: pick.name, ...(pick.cigar ? { cigarHash: pick.cigar } : {}) };
}
/** A desktop session's first tab, or the tab it had in front, opened here as far as the web version has the same things. */
async function loadDesktopSession(session: any) {
  const tab = session.tabs?.[session.activeTab ?? 0] ?? session.tabs?.[0];
  if (!tab) throw new Error('This session has no tabs');
  for (const source of state.sources) if (source.path) attempt(() => rpc('close', { ...sourceInput(source), sourceID: source.id }));
  Object.assign(state, { sources: [], tracks: [], variantFiles: [], fusions: [], fusionsFile: null, activeFusion: null, activeVariant: null, read: null, history: [], cursor: -1, mates: [], compare: null, pinned: [], focusName: null });
  state.selected.clear();
  const s = state.settings, display = tab.display ?? {}, rulesIn = tab.rules ?? {}, filter = rulesIn.filter ?? {};
  const take = (key: string, value: unknown) => { if (value !== undefined && value !== null && typeof value === typeof defaults[key]) s[key] = value; };
  take('bases', titleOf(baseCases, display.bases)); take('mismatchStyle', titleOf(styleCases, display.mismatches)); take('shadeQuality', display.shadeByQuality);
  take('hoverInspect', display.inspectsOnHover); take('readCard', display.readCard); take('hoverCounts', display.depthCounts); take('expandVdj', display.expandsVdjGenes); take('expandInsertions', display.expandsInsertions);
  const sessionColour = titleOf(colourCases, display.colourBy); if (sessionColour) colourBy(sessionColour);
  // Mapping quality was a Colour by until Shade by took it over: the strand colours, shaded, as it drew. A session from
  // before Shade by opens shaded as it was drawn.
  const colouredByQuality = display.colourBy === 'mappingQuality', shade = titleOf(shadeCases, display.shadeBy);
  if (colouredByQuality) s.colourBy = 'Strand';
  if (shade) s.shadeBy = shade; else if (typeof display.shadeByMappingQuality === 'boolean') s.shadeBy = display.shadeByMappingQuality || colouredByQuality ? 'Mapping quality' : 'None';
  const height = ({ expanded: 13, collapsed: 8, squished: 4, large: 21 } as Record<string, number>)[String(display.rowHeight).toLowerCase()] ?? Number(display.rowHeight);
  if (Number.isFinite(height)) s.rowHeight = Math.max(4, Math.min(40, Math.round(height)));
  take('pairs', display.pairs); take('clips', display.softClips); if (['band', 'mismatches', 'all'].includes(display.clipDetail)) s.clipBases = display.clipDetail;
  take('cursorLine', display.cursorLine); take('referenceMinus', display.reverseStrand);
  for (const key of ['minimumMappingQuality', 'hideDuplicates', 'hideSecondary', 'hideSupplementary', 'requireSoftClip', 'minimumInsertSize', 'downsample', 'downsampleDepth']) take(key, filter[key]);
  take('sortKey', titleOf(sortCases, rulesIn.sortKey)); take('sortTag', rulesIn.sortTag); take('sortDescending', rulesIn.sortDescending); take('groupBy', titleOf(groupCases, rulesIn.groupBy));
  if (Array.isArray(rulesIn.tagRules)) s.tagRules = rulesIn.tagRules;
  take('selectionGrabsMates', tab.selectionGrabsMates);
  saveSettings(); state.version++;
  if (['normal', 'highlight', 'isolate'].includes(display.focus)) state.focusMode = display.focus;
  state.pinned = (tab.highlighted ?? []).filter((hash: unknown) => typeof hash === 'string' && /^[0-9a-f]{1,16}$/i.test(hash)).map((hash: string) => hash.padStart(16, '0'));
  state.markers = (tab.markers ?? []).filter((marker: any) => typeof marker?.contig === 'string' && Number.isInteger(marker.position));
  try {
    for (const bam of tab.bams ?? []) if (typeof bam?.path === 'string') await openSource({ path: bam.path, ...(bam.index ? { index: bam.index } : {}), ...(typeof bam.label === 'string' ? { label: bam.label } : {}) }).catch(error => failed('session', new Error(`${shownName(bam.path)}: ${error.message}`)));
    for (const variant of tab.variants ?? []) if (typeof variant?.path === 'string') await openVariants(variant.path).catch(error => failed('session', error));
    for (const table of tab.tables ?? []) {
      if (typeof table?.file?.path !== 'string') continue;
      try {
        const { result } = await rpc<{ name: string; columns: string[]; rows: number }>('table', { path: table.file.path });
        const at = (heading: unknown) => typeof heading === 'string' ? result.columns.indexOf(heading) : -1, contig = at(table.contig), start = at(table.start), end = at(table.end), label = at(table.label);
        if (contig < 0 || start < 0 || (table.end && end < 0)) { failed('session', new Error(`${table.name ?? result.name}: its columns moved`)); continue; }
        state.tracks.push({ path: table.file.path, kind: 'features', name: table.name ?? result.name, count: result.rows, columns: result.columns,
          layout: { contig, start, end: end >= 0 ? end : null, label: label >= 0 ? label : null, zeroBased: !!table.zeroBased }, labelHeading: label >= 0 ? result.columns[label] : undefined });
      } catch (error) { failed('session', error); }
    }
    if (typeof tab.fusions?.path === 'string') await loadFusions(tab.fusions.path).catch(error => failed('session', error));
    if (tab.locus?.contig) jump(tab.locus);
    if (tab.compare?.contig) state.compare = clampLocus(tab.compare, contigLength(tab.compare));
    const sv = eventKept(state.variantFiles.flatMap(file => file.variants), tab.structuralVariant);
    if (sv) { state.activeVariant = sv; state.version++; }
    const fusion = state.fusions.find(candidate => candidate.id === tab.fusion?.id && candidate.up.chromosome === tab.fusion.contig && candidate.up.position === tab.fusion.position);
    if (fusion) state.activeFusion = fusion;
    // The reads picked, each in the BAM it was picked in, and the read open: its first base and the half nearest it name its place.
    for (const pick of tab.selection ?? []) { const read = sessionPick(pick); if (read) state.selected.set(selectionKey(read), read); }
    const reading = tab.read, source = bamSources().find(candidate => candidate.path === tab.bams?.[reading?.bam]?.path);
    const away = (view: Locus) => Math.max(view.start - reading.position, reading.position - view.end + 1, 0);
    const near = [tab.locus, tab.compare].filter(view => view?.contig).sort((a, b) => away(a) - away(b))[0];
    if (source && near && typeof reading.name === 'string') {
      inspectDescriptor({ source, contig: near.contig, position: reading.position, end: reading.position + 1, flag: reading.flag, hash: nameHash(reading.name), ...(reading.cigar ? { cigarHash: reading.cigar } : {}) }, false)
        .catch(() => {});
      if (typeof tab.panel !== 'string') $('#inspector').hidden = true;
    }
    if (typeof tab.panelWidth === 'number' && Number.isFinite(tab.panelWidth)) { state.settings.panelWidth = panelWidthOf(tab.panelWidth); applyPanelWidth(); }
    // Colours is Display's More since Display took it in.
    if (typeof tab.panel === 'string') { state.panel = tab.panel === 'colours' ? 'display' : titleOf(panelCases, tab.panel) ?? tab.panel; $('#inspector').hidden = !(state.panel in titles) || parked.includes(state.panel) && !state.settings.parkedPanels; }
  } finally { layout(); renderPanel(); updateChrome(); }
}
// Links from another page: this page's address with #view= and a session of one tab of gs:// BAMs
// (link.ts). The first in this tab shows what it opens, with a box for the Google token a shared server's session does
// not have yet; later ones open at once, and BAMs already open only move the view, so stepping from one difference to
// the next reopens nothing. The link leaves the address as it is read, so following the same one again is heard too.
let pendingLink: ViewLink | null = null, linkTaken = false, linksReady = false;
/** The COMPAR row the last link came from, and its BAMs: its card shows while they are open. */
let linkCompar: { row: ComparRow; bams: string[] } | null = null;
function comparCard() {
  const open = state.sources.filter(source => source.kind === 'bam' && !source.demo).map(source => source.path);
  return linkCompar && linkCompar.bams.every(path => open.includes(path)) ? comparCardHTML(linkCompar.row) : '';
}
function takeViewLink() {
  if (!linksReady || !location.hash.startsWith('#view=')) return;
  const payload = location.hash.slice('#view='.length);
  history.replaceState(null, '', location.pathname + location.search);
  let link: ViewLink;
  try { link = readViewLink(payload); } catch (error) { failed('link', error); return toast(error.message); }
  if (linkTaken && (!hostedServer() || googleToken)) return void attempt(() => openViewLink(link));
  pendingLink = link;
  const tab = link.tabs[0], asksToken = hostedServer() && !googleToken;
  $('#link-files').innerHTML = tab.bams.map(bam => `<div class="link-file">${bam.label ? `<b>${escape(bam.label)}</b>` : ''}`
    + `<span class="mono" data-sensitive title="${escape(bam.path)}">${escape(bam.path)}</span></div>`).join('');
  const places = [tab.locus, tab.compare].filter((place): place is Locus => !!place).map(place => displayLocus(place, baseOffset()));
  $('#link-where').textContent = places.length ? `At ${places.join(' and ')}` : '';
  $('#link-token').hidden = !asksToken; $('#link-google-token').required = asksToken; $('#link-google-token').value = '';
  if (!$('#link-dialog').open) $('#link-dialog').showModal();
  (asksToken ? $('#link-google-token') : $('#link-open')).focus();
}
window.addEventListener('hashchange', takeViewLink);
// A Share step's code that reaches a tab already open, as a browser can hand an address to one.
window.addEventListener('hashchange', () => {
  const code = /^#claim=([A-Za-z0-9_-]{16,128})$/.exec(location.hash)?.[1];
  if (!code) return;
  history.replaceState(null, '', location.pathname + location.search);
  if (hostedServer()) attempt(() => takeBrowserToken(code));
});
$('#link-dialog').addEventListener('close', () => { pendingLink = null; });
$('#link-form').addEventListener('submit', (event: SubmitEvent) => {
  event.preventDefault();
  attempt(async () => {
    const link = pendingLink, box = $('#link-google-token') as HTMLInputElement, value = box.value.trim(); box.value = '';
    if (!link) return;
    if (hostedServer() && !googleToken) await giveGoogleToken(value);
    linkTaken = true; $('#link-dialog').close();
    await openViewLink(link);
  });
});
/** A link's BAMs, or, when they are the ones open, only its place, its lines and the split's other half. Then the
 *  COMPAR row it came from at the top of the Read panel, and with one line, the reads sorted by the base on it, as
 *  Sort by Base Here sorts them. */
async function openViewLink(link: ViewLink) {
  const tab = link.tabs[0], open = state.sources.filter(source => source.kind === 'bam' && !source.demo);
  const same = open.length === tab.bams.length && tab.bams.every(bam => open.some(source => source.path === bam.path));
  linkCompar = tab.compar ? { row: tab.compar, bams: tab.bams.map(bam => bam.path) } : null;
  if (same) {
    for (const source of open) source.label = tab.bams.find(bam => bam.path === source.path)?.label ?? shownName(source.path!);
    state.markers = tab.markers;
    state.compare = tab.compare ? clampLocus(tab.compare, contigLength(tab.compare)) : null;
    if (tab.locus) jump(tab.locus);
    layout(); renderPanel(); updateChrome();
  } else {
    await loadDesktopSession(link);
    // A session's failed opens go to Problems alone; a link was clicked just now, so it says so where it was clicked.
    const missed = tab.bams.filter(bam => !state.sources.some(source => source.path === bam.path)).length;
    if (missed) toast(`${counted(missed, 'BAM')} from this link did not open: Problems says why`);
  }
  if (tab.markers.length === 1) sortByBase('main', tab.markers[0].position);
  if (linkCompar) showPanel('read', true);
}
// Keybindings: the desktop's defaults, each rebindable and kept in this browser.
const commands: { id: string; title: string; key: string; run: () => void }[] = [
  { id: 'newTab', title: 'New Tab', key: '⌘T', run: () => newTab() },
  { id: 'open', title: 'Open BAM or CRAM…', key: '⌘O', run: () => showOpenDialog('local') },
  { id: 'openTrack', title: 'Open Track…', key: '⌥⌘O', run: () => chooseTrack() },
  { id: 'openURL', title: 'Open URL…', key: '⇧⌘O', run: () => showOpenDialog('url') },
  { id: 'loadGenome', title: 'Load Genome…', key: '⇧⌘G', run: () => attempt(loadGenome) },
  { id: 'saveSession', title: 'Save Session', key: '⌘S', run: () => saveSession(false) },
  { id: 'saveSessionAs', title: 'Save Session As…', key: '⇧⌘S', run: () => saveSession(true) },
  { id: 'exportReads', title: 'Export Reads…', key: '⇧⌘E', run: () => showPanel('export', true) },
  { id: 'closeTab', title: 'Close Tab', key: '⌘W', run: () => window.close() },
  { id: 'clearSelection', title: 'Clear Selected Reads', key: '⇧⌘K', run: () => attempt(() => action('clear-selection')) },
  { id: 'goToRegion', title: 'Go to Region', key: '⌘L', run: () => { $('#locus').focus(); $('#locus').select(); } },
  { id: 'back', title: 'Back', key: '⌘[', run: () => $('#back').click() },
  { id: 'reload', title: 'Reload', key: '⌘R', run: () => attempt(reloadView) },
  { id: 'forward', title: 'Forward', key: '⌘]', run: () => $('#forward').click() },
  { id: 'zoomIn', title: 'Zoom In', key: '⌘=', run: () => zoomInPlace(0.5) },
  { id: 'zoomOut', title: 'Zoom Out', key: '⌘-', run: () => zoomInPlace(2) },
  { id: 'sortAgain', title: 'Sort Again', key: '⇧⌘R', run: () => resort() },
  { id: 'split', title: 'Split', key: '', run: () => $('#split').click() },
  { id: 'nextTheme', title: 'Next Theme', key: '⇧⌘D', run: () => nextTheme() },
  { id: 'settings', title: 'Settings…', key: '⌘,', run: () => showPanel('settings', true) },
];
const keyOf = (id: string) => (state.settings.keybindings as Record<string, string>)[id] ?? commands.find(command => command.id === id)!.key;
/** A key press as the desktop writes a shortcut: ⌃⌥⇧⌘ then the key. */
function keyName(event: KeyboardEvent) {
  const key = event.key.length === 1 ? event.key.toUpperCase() : ({ ArrowLeft: '←', ArrowRight: '→', ArrowUp: '↑', ArrowDown: '↓', Enter: '↩', Escape: '⎋', Backspace: '⌫', Tab: '⇥', ' ': 'Space' } as Record<string, string>)[event.key] ?? event.key;
  const base = event.code.startsWith('Key') ? event.code.slice(3) : event.code.startsWith('Digit') ? event.code.slice(5) : key;
  return (event.ctrlKey && event.metaKey ? '⌃' : '') + (event.altKey ? '⌥' : '') + (event.shiftKey ? '⇧' : '') + (event.metaKey || event.ctrlKey ? '⌘' : '') + (base === '+' ? '=' : base);
}
let rebinding: string | null = null;
function renderKeys() {
  $('#keys-list').innerHTML = commands.map(command => `<div class="key-row"><span>${escape(command.title)}</span><button class="key${rebinding === command.id ? ' listening' : ''}" data-rebind="${command.id}">${escape(rebinding === command.id ? 'Press keys…' : keyOf(command.id) || '—')}</button></div>`).join('');
}
function newTab() { window.open(`${location.origin}/?token=${encodeURIComponent(token)}`, '_blank', 'noopener'); }
function chooseTrack() { chooseFile('#table-file', async file => openTable(await uploaded(file))); }

// Slicing: a few regions of a BAM, with each read's mate and other alignments, into a small indexed BAM.
function showSlice() {
  const bams = state.sources.filter(source => source.kind === 'bam' && !source.demo);
  if (!bams.length) throw new Error('Open a BAM first');
  $('#slice-source').innerHTML = bams.map(source => `<option value="${source.id}">${escape(nameOf(source))}</option>`).join('');
  $('#slice-regions').value = displayLocus(state.locus, baseOffset());
  $('#slice-output').value = $('#slice-output').placeholder = ''; suggestSlice();
  $('#slice-status').textContent = ''; $('#slice-dialog').showModal();
}
/** SAVE TO follows the BAM and the regions, as on the desktop, until a path is typed there. Emptied, it shows where the slice goes. */
function suggestSlice() {
  const output = $('#slice-output'), bam = state.sources.find(source => source.id === $('#slice-source').value);
  const regions = $('#slice-regions').value.trim() || displayLocus(state.locus, baseOffset());
  const suggested = `~/Downloads/${(bam?.label ?? 'slice').replace(/\.(bam|cram)$/i, '')}.${placeName(regions)}.bam`;
  if (output.value === output.placeholder) output.value = suggested;
  output.placeholder = suggested;
}

// Saved locations: base addresses the Open URL sheet joins a path to.
interface SavedLocation { id: string; label: string; base: string }
function savedLocations(): SavedLocation[] { try { return JSON.parse(localStorage.getItem('rex-web-locations') ?? '[]'); } catch { return []; } }
function saveLocations(locations: SavedLocation[]) { try { localStorage.setItem('rex-web-locations', JSON.stringify(locations)); } catch {} renderLocations(); }
function renderLocations() {
  const locations = savedLocations();
  $('#locations-list').innerHTML = locations.length ? locations.map(location => `<div class="location-row"><div><b>${escape(location.label)}</b><br><code data-sensitive>${escape(location.base)}</code></div><button class="panel-close" data-remove-location="${location.id}" aria-label="Remove">${icon('xmark')}</button></div>`).join('') : '<p class="muted">Nothing saved yet.</p>';
  $('#saved-location').innerHTML = `<option value="">None</option>${locations.map(location => `<option value="${location.id}">${escape(location.label)}</option>`).join('')}`;
}
/** A path joined onto a base, an absolute address left alone. */
const resolveLocation = (location: SavedLocation, entry: string) => /^(gs|https?):\/\//.test(entry.trim()) ? entry.trim() : `${location.base.replace(/\/+$/, '')}/${entry.trim().replace(/^\/+/, '')}`;

// Name indexes: built unasked for a local BAM under 4 GB, as the desktop builds them; a bigger one waits for a yes.
async function buildNames(source: Source) {
  if (!source.path) return;
  source.meta.nameIndex = undefined; renderPanel();
  log('info', 'nameindex', 'building a read name index');
  try { await rpc('nameindex', sourceInput(source)); source.meta.nameIndex = 'ready'; log('info', 'nameindex', 'a read name index is ready'); }
  catch (error) { source.meta.nameIndex = 'none'; throw error; }
  finally { await refreshNameIndexes(); renderPanel(); }
}

/** The panel that follows the view, worked out again as it moves. */
let followedKey = '';
function panelFollowsView() {
  if ($('#inspector').hidden) return;
  const key = `${state.panel}|${formatLocus(state.locus)}|${state.compare ? formatLocus(state.compare) : ''}|${[...trackViews.values()].map(view => view.held?.seq ?? -1).join(',')}`
    // What is picked and pinned, which Export writes.
    + (state.panel === 'export' ? `|${state.selected.size}|${state.settings.selectionGrabsMates}|${state.pinned.join()}` : '');
  if (key === followedKey) return;
  followedKey = key;
  if (state.panel === 'coverage') refreshCoveragePanel();
  if (state.panel === 'export') refreshExportPreview();
  if (state.panel === 'display' || state.panel === 'filter') refreshInView();
}

// Events.
document.addEventListener('click', event => {
  const button = (event.target as HTMLElement).closest('button'); if (!button) return;
  if (button.dataset.move) {
    const from = state.sources.findIndex(s => s.id === button.dataset.move), to = from + Number(button.dataset.direction);
    if (from >= 0 && to >= 0 && to < state.sources.length) { [state.sources[from], state.sources[to]] = [state.sources[to], state.sources[from]]; layout(); }
  }
  if (button.dataset.panel) showPanel(button.dataset.panel);
  // A submit button in a form acts through the form's submit; any other button acts here.
  if (button.dataset.action && !(button.type === 'submit' && button.form)) {
    const copying = copyActions.get(button.dataset.action);
    if (copying) copyToClipboard(copying); else attempt(() => action(button.dataset.action!, button));
  }
  if (button.classList.contains('dismiss')) button.closest('dialog')!.close();
  if (button.dataset.remove) {
    const removed = state.sources.find(s => s.id === button.dataset.remove);
    if (state.read?.source.id === button.dataset.remove) state.read = null;
    for (const [key, read] of state.selected) if (read.source.id === button.dataset.remove) state.selected.delete(key);
    if (removed?.path) attempt(() => rpc('close', { ...sourceInput(removed), sourceID: removed.id }));
    state.sources = state.sources.filter(s => s.id !== button.dataset.remove);
    if (!state.sources.some(s => s.kind === 'bam')) { state.compare = null; state.history = []; state.cursor = -1; }
    layout(); renderPanel();
  }
  if (button.dataset.toggle) { setting(button.dataset.toggle, !state.settings[button.dataset.toggle]); renderPanel(); }
  if (button.dataset.removeRule) { const rules = [...state.settings.tagRules]; rules.splice(+button.dataset.removeRule, 1); setting('tagRules', rules); renderPanel(); }
  if (button.dataset.removeSelection) { state.selected.delete(button.dataset.removeSelection); renderPanel(); updateChrome(); scheduleDraw(true); }
  if (button.dataset.removeTrack) {
    const track = state.tracks[+button.dataset.removeTrack];
    if (track && isVariantTrack(track)) closeVariants(track.path); else { removeTrack(+button.dataset.removeTrack); forgetTrackOnlyView(); layout(); renderPanel(); }
  }
  if (button.dataset.moveTrack) {
    const from = +button.dataset.moveTrack, to = from + Number(button.dataset.direction);
    if (to >= 0 && to < state.tracks.length) { [state.tracks[from], state.tracks[to]] = [state.tracks[to], state.tracks[from]]; state.selectedFeature = null; askTracksAgain(); layout(); }
  }
  if (button.dataset.closeFile) {
    const [kind, ...rest] = button.dataset.closeFile.split(':'), what = rest.join(':');
    if (kind === 'variants') closeVariants(what);
    if (kind === 'fusions') closeFusions();
    if (kind === 'track') { removeTrack(+what); forgetTrackOnlyView(); layout(); renderPanel(); }
  }
  // A tick in place of the copy icon a moment, as a copy button in a README gives one.
  if (button.dataset.copyCommand) { const command = button.dataset.copyCommand, glyph = button.querySelector('use'); copyToClipboard(() => command).then(copied => { if (!copied) return; button.classList.add('done'); glyph?.setAttribute('href', '/icons.svg#tick'); setTimeout(() => { button.classList.remove('done'); glyph?.setAttribute('href', '/icons.svg#copy'); }, 1200); }); }
  if (button.dataset.copyId) { const value = copyValues.get(button.dataset.copyId); if (value) copyToClipboard(value).then(copied => { if (!copied) return; button.classList.add('done'); setTimeout(() => button.classList.remove('done'), 1200); }); }
  // Where a BAM is: its bucket path, its path on this computer, or its URL without a signed URL's signature.
  if (button.dataset.copyPath) {
    const path = state.sources.find(source => source.id === button.dataset.copyPath)?.path, glyph = button.querySelector('use');
    if (path) copyToClipboard(() => locationOf(path)).then(copied => { if (!copied) return; button.classList.add('done'); glyph?.setAttribute('href', '/icons.svg#tick'); setTimeout(() => { button.classList.remove('done'); glyph?.setAttribute('href', '/icons.svg#copy'); }, 1200); });
  }
  if (button.dataset.stopReading) stopReading(button.dataset.stopReading);
  if (button.dataset.table && button.dataset.column) {
    const table = button.dataset.table === 'sv' ? state.svTable : state.fusionTable, columns: Column<any>[] = button.dataset.table === 'sv' ? svColumns(themeMode(state.settings)) : fusionColumns();
    const column = columns.find(candidate => candidate.key === button.dataset.column);
    if (column && event.detail <= 1) { sortBy(table, column); renderPanel(); }
  }
  if (button.dataset.reference) {
    const path = button.dataset.reference, enabled: string[] = state.settings.realignEnabled;
    setting('realignEnabled', enabled.includes(path) ? enabled.filter(other => other !== path) : [...enabled, path]); renderPanel();
  }
  if (button.dataset.removeReference) { const path = button.dataset.removeReference; setting('realignReferences', state.settings.realignReferences.filter((other: string) => other !== path)); attempt(refreshReferences); }
  if (button.dataset.buildIndex) {
    const path = button.dataset.buildIndex, tool = button.dataset.tool ?? realignTool(), key = `${path}|${tool}`;
    state.realign.building.push(key); renderPanel();
    attempt(async () => { try { await rpc('build-index', { reference: path, tool }); log('info', 'library', `${tool} index of ${shownName(path)} ready`); } finally { state.realign.building = state.realign.building.filter(other => other !== key); await refreshReferences(); await refreshAlignerIndexes(); } });
  }
  if (button.dataset.forgetIndex) {
    const [prefix, tool] = button.dataset.forgetIndex.split('|');
    setting('pickedIndexes', state.settings.pickedIndexes.filter((index: { prefix: string; tool: string }) => index.prefix !== prefix || index.tool !== tool));
    attempt(async () => { await configure(); await refreshAlignerIndexes(); });
  }
  if (button.dataset.deleteIndex && confirm('Delete this aligner index?\n\nBuilding it again takes tens of minutes for a human genome. The reference is not touched.')) {
    const built = button.dataset.deleteIndex;
    attempt(async () => { await rpc('delete-aligner-index', { built }); await refreshAlignerIndexes(); });
  }
  if (button.dataset.realignSource) {
    const sources: string[] = state.settings.realignSources, piece = button.dataset.realignSource;
    setting('realignSources', sources.includes(piece) ? sources.filter(other => other !== piece) : [...sources, piece]); renderPanel();
  }
  const readHits = button.dataset.readHit && state.read ? realignOf(state.read).result?.hits : undefined;
  if (readHits) {
    const hit = readHits[+button.dataset.readHit!], contig = viewContig(hit.contig);
    jump({ contig, start: Math.max(0, hit.position - 1 - 300), end: hit.end + 300 });
  }
  if (button.dataset.hit) {
    const hit = JSON.parse(button.dataset.hit), contig = viewContig(hit.contig);
    jump({ contig, start: Math.max(0, hit.position - 1 - 300), end: hit.position - 1 + 300 });
    log('info', 'library', 'went to a hit');
  }
  if (button.dataset.exportColumn) { const columns: string[] = state.settings.exportColumns, column = button.dataset.exportColumn; setting('exportColumns', columns.includes(column) ? columns.filter(other => other !== column) : [...columns, column]); renderPanel(); refreshExportPreview(); }
  if (button.dataset.exportTag) { const tags: string[] = state.settings.exportTags, tag = button.dataset.exportTag; setting('exportTags', tags.includes(tag) ? tags.filter(other => other !== tag) : [...tags, tag]); renderPanel(); refreshExportPreview(); }
  if (button.dataset.texture) { state.settings.texture = button.dataset.texture; saveSettings(); renderPanel(); scheduleDraw(true); }
  if (button.dataset.renameBaseSet) { renamingSet = button.dataset.renameBaseSet; renderPanel(); }
  if (button.dataset.removeBaseSet) { const id = button.dataset.removeBaseSet; state.settings.baseSets = state.settings.baseSets.filter((set: BaseSet) => set.id !== id); if (lastBaseSet === id) lastBaseSet = null; saveSettings(); renderPanel(); }
  if (button.dataset.changePath) { editingPath = button.dataset.changePath; renderPanel(); (document.getElementById(`path-${editingPath}`) as HTMLInputElement | null)?.focus(); }
  if (button.dataset.chooseProgram) { editingPath = `program:${button.dataset.chooseProgram}`; renderPanel(); (document.getElementById(`path-program-${button.dataset.chooseProgram}`) as HTMLInputElement | null)?.focus(); }
  if (button.dataset.forgetProgram) { const executables = { ...state.settings.executables }; delete executables[button.dataset.forgetProgram]; setting('executables', executables); attempt(async () => { await configure(); renderPanel(); }); }
  if (button.dataset.buildNames) { const source = state.sources.find(candidate => candidate.id === button.dataset.buildNames); if (source) attempt(() => buildNames(source)); }
  if (button.dataset.bar && button.dataset.kind === 'chromosome') { const bar = button.dataset.bar, length = contigLength({ contig: bar, start: 0, end: 1 }); jump({ contig: bar, start: 0, end: length === Number.MAX_SAFE_INTEGER ? 1_000_000 : length }); }
  if (button.dataset.exon) {
    const gene = exonGene(), exon = gene?.transcript.exons.find(([rank]) => rank === Number(button.dataset.exon));
    if (exon) { const pad = Math.max(20, Math.floor((exon[2] - exon[1]) / 10)); jump({ contig: state.locus.contig, start: Math.max(0, exon[1] - 1 - pad), end: exon[2] + pad }); }
  }
  if (button.dataset.junction) {
    const list = button.closest<HTMLElement>('[data-sashimi-list]'), view = coverageData.views.filter(candidate => candidate.junctions.length)[Number(list?.dataset.sashimiList)];
    const strand = state.settings.sashimiStrand as SashimiStrand, minimum = Math.max(1, state.settings.sashimiMinimum);
    const junction = view?.junctions.filter(candidate => junctionReads(candidate, strand) >= minimum)[Number(button.dataset.junction)];
    if (junction) { const pad = Math.max(50, Math.floor((junction[1] - junction[0]) / 10)); jump({ contig: view.view.contig, start: Math.max(0, junction[0] - pad), end: junction[1] + pad }); }
  }
  if (button.dataset.rebind) { rebinding = button.dataset.rebind; renderKeys(); }
  if (button.dataset.removeLocation) saveLocations(savedLocations().filter(location => location.id !== button.dataset.removeLocation));
  if (button.dataset.recent) {
    $('.file-menu').open = false;
    if (button.dataset.recent === 'clear') { try { localStorage.removeItem('rex-web-recent'); } catch {} renderRecent(); }
    else { const entry = recentSessions()[+button.dataset.recent]; if (entry) { sessionName = entry.name; attempt(() => loadSession(entry.session)); } }
  }
  if (button.dataset.go) { const place = JSON.parse(button.dataset.go); jump({ contig: place.contig, start: place.start, end: place.end }); }
  if (button.dataset.beside) { const place = JSON.parse(button.dataset.beside), target = { contig: viewContig(place.contig), start: place.start, end: place.end }; state.compare = clampLocus(target, contigLength(target)); layout(); }
  if (button.dataset.copyMate && state.read?.mate && state.read.mate !== 'unmapped') {
    const mate = state.read.mate, kind = button.dataset.copyMate;
    copyToClipboard(() => kind === 'sequenced' ? mate.sequenced ?? mate.sequence : kind === 'stored' ? mate.sequence : kind === 'fasta' ? mate.fasta : mate.fastq ?? '');
  }
  if (button.dataset.traceLocus) { const row = JSON.parse(button.dataset.traceLocus); jump({ contig: row.contig, start: Math.max(0, row.start - 300), end: row.end + 300 }); }
  if (button.dataset.traceGo) { const at = button.dataset.traceGo.lastIndexOf(':'); goTrace(button.dataset.traceGo.slice(0, at), Number(button.dataset.traceGo.slice(at + 1))); }
  if (button.dataset.multimapGo) { const [hash, index] = button.dataset.multimapGo.split(':'); goMultimap(hash, Number(index)); }
  if (button.dataset.multimapToggle) { const hash = button.dataset.multimapToggle, open = state.multimap.expanded; state.multimap.expanded = open.includes(hash) ? open.filter(other => other !== hash) : [...open, hash]; renderPanel(); }
  if (button.dataset.multimapRemove) {
    const hash = button.dataset.multimapRemove, mm = state.multimap, row = mm.rows.find(candidate => candidate.hash === hash);
    mm.rows = mm.rows.filter(candidate => candidate.hash !== hash); mm.names = mm.names.filter(name => name !== row?.name);
    for (const [key, read] of state.selected) if (read.hash === hash) state.selected.delete(key);
    multimapCount = state.selected.size;
    if (multimapIsolated && multimapIsolating()) isolateMultimap(true); else { updateChrome(); renderPanel(); scheduleDraw(true); }
  }
  if (button.dataset.contig) jump({ contig: button.dataset.contig, start: 0, end: 100_000 });
});
document.addEventListener('click', event => {
  const target = event.target as HTMLElement, row = target.closest<HTMLElement>('[data-table-row]');
  if (row) {
    const id = row.dataset.rowId;
    if (row.dataset.tableRow === 'sv') { const variant = state.variantFiles.flatMap(file => file.variants).find(candidate => eventKey(candidate) === id); if (variant) showStructuralVariant(variant); }
    if (row.dataset.tableRow === 'fusions') { const fusion = state.fusions.find(candidate => candidate.id === id); if (fusion) showFusion(fusion); }
  }
  const bar = target.closest<HTMLElement>('.chart-row[data-kind=chromosome]');
  if (bar) { const contig = bar.dataset.bar!, length = contigLength({ contig, start: 0, end: 1 }); jump({ contig, start: 0, end: length === Number.MAX_SAFE_INTEGER ? 1_000_000 : length }); }
  const set = target.closest<HTMLElement>('[data-base-set]');
  if (set && !target.closest('button, input')) {
    const chosen = set.dataset.baseSet === 'default' ? standardBases() : (state.settings.baseSets as BaseSet[]).find(candidate => candidate.id === set.dataset.baseSet);
    if (chosen) {
      state.settings.colours = { ...state.settings.colours, A: chosen.A, C: chosen.C, G: chosen.G, T: chosen.T }; state.settings.baseTint = chosen.strength;
      lastBaseSet = set.dataset.baseSet === 'default' ? null : chosen.id; saveSettings(); renderPanel(); scheduleDraw(true);
    }
  }
});
// A disclosure that keeps its state between renders, as the samtools one does.
document.addEventListener('toggle', event => {
  const details = event.target as HTMLDetailsElement;
  if (details.dataset?.settingOpen && state.settings[details.dataset.settingOpen] !== details.open) { state.settings[details.dataset.settingOpen] = details.open; saveSettings(); }
}, true);
// The chromosome chart says what the bar under the pointer is, the others fading.
document.addEventListener('mouseover', event => {
  const chart = (event.target as HTMLElement).closest<HTMLElement>('.chart'); if (!chart) return;
  const name = (event.target as HTMLElement).closest<HTMLElement>('[data-bar]')?.dataset.bar ?? null, bars = state.coverage[chart.dataset.chart!] ?? [];
  chart.querySelector('.chart-body')!.classList.toggle('hovering', !!name);
  chart.querySelectorAll<HTMLElement>('.chart-row').forEach(row => row.classList.toggle('hovered', row.dataset.bar === name));
  chart.querySelector('.chart-readout')!.textContent = chartReadout(bars, name);
});
document.addEventListener('mouseout', event => {
  const chart = (event.target as HTMLElement).closest<HTMLElement>('.chart'); if (!chart || chart.contains(event.relatedTarget as Node)) return;
  chart.querySelector('.chart-body')!.classList.remove('hovering'); chart.querySelector('.chart-readout')!.textContent = chartReadout(state.coverage[chart.dataset.chart!] ?? [], null);
});
document.addEventListener('contextmenu', event => {
  const heading = (event.target as HTMLElement).closest<HTMLElement>('.table-heading');
  const swatch = (event.target as HTMLElement).closest<HTMLElement>('[data-texture^="image:"]');
  if (swatch) {
    event.preventDefault();
    const name = swatch.dataset.texture!;
    openMenu(event.clientX, event.clientY, [{ label: 'Remove This Image', run: () => {
      if (state.settings.texture === name) state.settings.texture = 'None';
      state.settings.customTextures = state.settings.customTextures.filter((texture: InkTexture) => `image:${texture.id}` !== name); forgetTexture(name);
      saveSettings(); renderPanel(); scheduleDraw(true);
    } }]);
    return;
  }
  if (!heading) return;
  event.preventDefault();
  const sv = heading.dataset.table === 'sv', table = sv ? state.svTable : state.fusionTable, columns: Column<any>[] = sv ? svColumns(themeMode(state.settings)) : fusionColumns();
  const rows: any[] = sv ? state.variantFiles.flatMap(file => file.variants) : state.fusions, column = columns.find(candidate => candidate.key === heading.dataset.column)!;
  const redraw = () => renderPanel(), items: MenuItem[] = [
    { label: 'Sort Ascending', checked: table.sortKey === column.key && !table.descending, run: () => { table.sortKey = column.key; table.descending = false; redraw(); } },
    { label: 'Sort Descending', checked: table.sortKey === column.key && table.descending, run: () => { table.sortKey = column.key; table.descending = true; redraw(); } }, 'separator'];
  if (column.showOnly) {
    const chosen = table.only[column.key] ?? [];
    for (const value of commonest(rows, column)) items.push({ label: `Show Only: ${value || '(none)'}`, checked: chosen.includes(value), run: () => { table.only[column.key] = chosen.includes(value) ? chosen.filter(other => other !== value) : [...chosen, value]; redraw(); } });
    items.push({ label: 'Show All', run: () => { delete table.only[column.key]; redraw(); } }, 'separator');
  }
  if (column.atLeast) {
    for (const value of column.atLeast) items.push({ label: `At Least ${grouped(value)}`, checked: table.least[column.key] === value, run: () => { table.least[column.key] = value; redraw(); } });
    items.push({ label: 'Any', checked: table.least[column.key] === undefined, run: () => { delete table.least[column.key]; redraw(); } }, 'separator');
  }
  items.push({ label: 'Hide Column', disabled: columns.length - table.hidden.length <= 1, run: () => { table.hidden = [...table.hidden, column.key]; saveTableColumns(); redraw(); } },
    { label: 'Show All Columns', run: () => { table.hidden = []; saveTableColumns(); redraw(); } });
  openMenu(event.clientX, event.clientY, items);
});
/** Hidden columns are kept between visits, as the desktop keeps them. */
function saveTableColumns() { state.settings.svHidden = [...state.svTable.hidden]; state.settings.fusionHidden = [...state.fusionTable.hidden]; saveSettings(); }
document.addEventListener('change', event => {
  const target = event.target as HTMLInputElement;
  if (target.dataset.take !== undefined) clearTimeout(takeTimer);
  if (target.dataset.setting) {
    const key = target.dataset.setting;
    let value: any = target.type === 'checkbox' ? (target.dataset.invert ? !target.checked : target.checked) : ['number', 'range'].includes(target.type) ? +target.value : target.value;
    if (target.dataset.take !== undefined && value === state.settings[key]) return;
    if (key === 'rowHeight') value = Math.max(4, Math.min(40, Math.round(value) || 13));
    if (key === 'lowQuality') value = Math.max(1, Math.min(60, Math.round(value) || 20));
    if (key === 'expandInsertions') insertionChoices.clear();
    // A number typed in a text box: its digits, as the desktop's boxes take them, an empty one none.
    if (typeof defaults[key] === 'number' && typeof value === 'string') value = Number.parseInt(value.replace(/\D/g, ''), 10) || 0;
    if (key === 'downsampleDepth' && !(value > 0)) value = state.settings.downsampleDepth;
    if (key === 'insertionReads') value = Math.max(1, value);
    if (key === 'insertionPercent') value = Math.min(100, value);
    if (key === 'allelePercent') value = Math.max(1, Math.min(100, value || 20));
    if (key === 'realignMinScore') value = Math.max(10, Math.min(200, value || 20));
    if (typeof defaults[key] === 'number' && !Number.isFinite(value)) value = defaults[key];
    if (key === 'billingProject') {
      value = String(value).trim();
      if (value && !isProjectID(value)) { toast(`${value} is not a Google Cloud project ID: letters, digits and hyphens`); renderPanel(); return; }
    }
    setting(key, value); renderPanel();
    // The engines bill requester-pays buckets to it at once, those in use too.
    if (key === 'billingProject') attempt(configure);
    if (key.startsWith('export') || key.startsWith('include')) refreshExportPreview();
  }
  if (target.dataset.colour) { state.settings.colours[target.dataset.colour] = target.value; saveSettings(); scheduleDraw(true); if (state.panel === 'display') renderPanel(); }
  if (target.dataset.cigar) { state.settings.cigarColours = { ...state.settings.cigarColours, [target.dataset.cigar]: target.value }; saveSettings(); applyCigarColours(); renderPanel(); }
  // Where Shade by's strip ends, its digits taken: 60 for BWA's MAPQs, typed over to 255 for STAR's, its range brought within it.
  if (target.dataset.mapqShade === 'top') {
    const typed = Number.parseInt(target.value.replace(/\D/g, ''), 10);
    if (typed > 0) { const top = Math.min(255, typed), now = state.settings.mapqShade, high = Math.min(now.high, top); setting('mapqShade', { low: Math.min(now.low, Math.max(0, high - 1)), high, top }); }
    renderPanel();
  }
  if (target.dataset.mapqEnd) renderPanel();
  // MAPQ at least, typed: to 255, past the slider's 60, for STAR's unique reads.
  if (target.dataset.mapqFilter !== undefined) {
    const typed = Math.min(255, Number.parseInt(target.value.replace(/\D/g, ''), 10) || 0);
    if (typed !== state.settings.minimumMappingQuality) setting('minimumMappingQuality', typed);
    renderPanel();
  }
  if (target.dataset.homologyWindow !== undefined) { state.homology.window = Math.min(200, Math.max(10, Math.round(+target.value / 10) * 10 || 40)); renderPanel(); }
  if (target.dataset.ruleField) {
    const row = target.closest<HTMLElement>('[data-rule]');
    if (row) changeRule(Number(row.dataset.rule), target.dataset.ruleField === 'colour' ? 'colour' : target.dataset.ruleField, target.type === 'checkbox' ? target.checked : target.value);
  }
  if (target.dataset.reporting) {
    state.settings.reporting = { ...state.settings.reporting, [target.dataset.reporting]: target.type === 'checkbox' ? target.checked : Math.round(+target.value) || defaults.reporting[target.dataset.reporting] };
    saveSettings();
  }
  if (target.dataset.made) {
    const key = target.dataset.made as keyof typeof madeDraft;
    (madeDraft as any)[key] = key.endsWith('Orientation') ? Number(target.value) : target.value;
  }
  if (target.id === 'coverage-depths') {
    const asked = target.value.split(/[\s,]+/).map(Number).filter(value => Number.isInteger(value) && value > 0);
    if (asked.length) setting('coverageDepths', asked);
    coverageData.key = ''; refreshCoveragePanel(); renderPanel();
  }
  if (target.id === 'sashimi-minimum') { setting('sashimiMinimum', Math.max(1, Math.min(100000, Math.round(+target.value) || 1))); renderPanel(); }
  if (target.id === 'exon-depth') { setting('exonDepth', Math.max(1, Math.min(10000, Math.round(+target.value) || 20))); measureExons(); }
  // Checkboxes and radios that act rather than hold a setting: MAPQ 0 reads, the theme.
  if (target.dataset.action && ['INPUT', 'SELECT'].includes(target.tagName)) attempt(async () => { await action(target.dataset.action!, target); renderPanel(); });
});
/** A box marked data-take is taken once typing stops, as on the desktop, as well as on Return or leaving it: taken at each
 * character, half an expression coloured the reads as it went, and each read the view again. */
let takeTimer: ReturnType<typeof setTimeout> | undefined;
document.addEventListener('input', event => {
  // The MAPQ slider is taken when let go, as on the desktop; its number follows the thumb meanwhile.
  const target = event.target as HTMLInputElement;
  if (target.dataset.take !== undefined) { clearTimeout(takeTimer); takeTimer = setTimeout(() => { if (target.isConnected) target.dispatchEvent(new Event('change', { bubbles: true })); }, 600); }
  // MAPQ's slider is taken when let go, as on the desktop: its box and what it hides follow the thumb meanwhile.
  if (target.classList.contains('slider') && target.dataset.setting === 'minimumMappingQuality') { const box = $('#mapq-box'); if (box) box.value = target.value; setText($('#mapq-note'), mapqNote(Number(target.value))); }
  // Shade by's range on its strip, moved live as the desktop's sliders move it, the range kept the right way round.
  if (target.dataset.mapqEnd) {
    const end = target.dataset.mapqEnd as 'low' | 'high', now = state.settings.mapqShade, value = Math.round(Number(target.value));
    const next = end === 'low' ? { ...now, low: Math.max(0, Math.min(value, now.high - 1)) } : { ...now, high: Math.min(now.top, Math.max(value, now.low + 1)) };
    state.settings.mapqShade = next; saveSettings(); scheduleDraw(true);
    target.value = String(next[end]); setText(document.querySelector(`[data-mapq-value="${end}"]`), String(next[end]));
    drawMapqStrip();
  }
  // Searches narrow their tables as they are typed.
  if (target.id === 'sv-search') { state.svSearch = target.value; renderPanel(); }
  if (target.id === 'fusion-search') { state.fusionSearch = target.value; renderPanel(); }
  if (target.dataset.made) {
    const key = target.dataset.made as keyof typeof madeDraft;
    if (!key.endsWith('Orientation')) (madeDraft as any)[key] = target.value;
    const unreadable = [madeDraft.upPlace, madeDraft.downPlace].some(text => text && !typedPlace(text));
    $('#made-hint').hidden = !unreadable; $('#add-fusion').disabled = !typedPlace(madeDraft.upPlace) || !typedPlace(madeDraft.downPlace);
  }
  if (target.id === 'aligner-arguments') { state.settings.alignerArguments = { ...state.settings.alignerArguments, [state.settings.alignerProfile || `default:${realignTool()}`]: target.value }; saveSettings(); }
  if (target.id === 'profile-name') { const profile = activeProfile(); if (profile) { profile.name = target.value; saveSettings(); } }
  if (target.id === 'export-names') { state.settings.exportNames = target.value; saveSettings(); refreshExportPreview(); }
  if (target.id === 'export-name') { state.settings.exportName = target.value; saveSettings(); refreshExportPreview(); }
  if (target.id === 'location-base') $('#location-add').disabled = !target.value.trim();
});
document.addEventListener('submit', event => {
  const form = event.target as HTMLFormElement;
  if (form.dataset.pathForm) {
    event.preventDefault();
    const input = form.querySelector('input') as HTMLInputElement, path = input.value.trim(); if (!path) return;
    input.value = '';
    if (form.dataset.pathForm === 'sv-path') attempt(() => openVariants(path));
    if (form.dataset.pathForm === 'fusion-path') attempt(() => loadFusions(path));
    if (form.dataset.pathForm === 'table-path') attempt(() => openTable(path));
    // An index picked by any of its files, or the FASTA it sits beside, whatever that is called.
    if (form.dataset.pathForm === 'pick-index-path') attempt(async () => {
      const { result } = await rpc<{ prefix: string; tool: string; name: string; build: number | null }>('pick-index', { file: path });
      setting('pickedIndexes', [...state.settings.pickedIndexes.filter((index: { prefix: string; tool: string }) => index.prefix !== result.prefix || index.tool !== result.tool), result]);
      await configure(); await refreshAlignerIndexes();
    });
    if (form.dataset.pathForm === 'reference-path') {
      const references: string[] = state.settings.realignReferences;
      if (!references.includes(path)) setting('realignReferences', [...references, path]);
      setting('realignEnabled', [...new Set([...state.settings.realignEnabled, path])]); attempt(refreshReferences);
    }
  }
  if (form.id === 'trace-form') { event.preventDefault(); attempt(() => traceName(String(new FormData(form).get('name')))); }
});
$('#open').onclick = $('#welcome-open').onclick = () => showOpenDialog('local');
$('#open-url').onclick = () => showOpenDialog('url');
$('#open-path').oninput = $('#open-index').oninput = updateOpenDialog;
$('#suggest-index').onclick = () => { const url = new URL($('#open-path').value.trim()); url.pathname += /\.cram$/i.test(url.pathname) ? '.crai' : '.bai'; $('#open-index').value = url.toString(); updateOpenDialog(); };
$('#choose-alignment').onclick = () => $('#file-upload').click();
$('#choose-folder').onclick = () => $('#folder-upload').click();
$('#open-form').onsubmit = event => {
  event.preventDefault(); const button = $('#open-submit'); if (button.disabled) return;
  button.disabled = true; button.textContent = 'Opening…';
  attempt(async () => {
    try {
      // A token pasted here is the session's, as Settings' and a link's are, given before the BAM opens with it.
      const token = ($('#open-google-token') as HTMLInputElement).value.trim();
      if (!$('#open-token').hidden && token) { await giveGoogleToken(token); ($('#open-google-token') as HTMLInputElement).value = ''; }
      await openSource({ path: $('#open-path').value, index: $('#open-index').value || $('#local-index').value }, $('#open-at').value.trim() || undefined); $('#open-dialog').close();
    }
    catch (error) { $('#upload-status').hidden = false; $('#upload-status').textContent = error.message; }
    finally { button.textContent = 'Open'; updateOpenDialog(); }
  });
};
$('#file-upload').onchange = event => attempt(async () => {
  for (const file of event.target.files as FileList) chosenFiles.set(fileKey(file), file);
  const alignments = [...chosenFiles.values()].filter(file => /\.(bam|cram)$/i.test(file.name));
  $('#upload-status').hidden = false;
  if (!alignments.length) { $('#upload-status').textContent = 'Choose a BAM or CRAM with its index.'; return; }
  let complete = true;
  for (const file of alignments) if (!await uploadAlignment(file)) complete = false;
  if (complete) { $('#upload-status').textContent = ''; $('#open-dialog').close(); }
  event.target.value = '';
});
$('#folder-upload').onchange = event => {
  $('#upload-status').hidden = false; chosenFiles.clear();
  for (const file of event.target.files as FileList) chosenFiles.set(fileKey(file), file);
  const alignments = [...chosenFiles.values()].filter(file => /\.(bam|cram)$/i.test(file.name));
  $('#folder-files').innerHTML = alignments.map((file, i) => `<button type="button" data-folder-file="${i}">${escape(fileKey(file))}${indexFor(file) ? '' : ' — index missing'}</button>`).join('');
  $('#upload-status').textContent = alignments.length ? 'Choose a BAM below.' : 'No BAM or CRAM files in this folder.';
  $('#folder-files').onclick = click => { const button = click.target.closest('[data-folder-file]'); if (button) attempt(async () => { if (await uploadAlignment(alignments[+button.dataset.folderFile])) $('#open-dialog').close(); }); };
};
$('#demo').onclick = $('#demo-menu').onclick = () => { $('.file-menu').open = false; startDemo(); };
$('#locus-form').onsubmit = event => { event.preventDefault(); attempt(async () => { const target = await resolveRegion($('#locus').value); $('#locus').blur(); jump(target); }); };
// Suggestions: genes under the region box, reads in view under the read box, worked with ↑, ↓, Return and Escape.
type Suggestion = { label: string; detail: string; choose: () => void };
let suggested: { input: HTMLInputElement; items: Suggestion[]; chosen: number } | null = null, suggestTimer: ReturnType<typeof setTimeout>, suggestSerial = 0;
function showSuggestions(input: HTMLInputElement, items: Suggestion[]) {
  document.querySelector('.suggestions')?.remove(); suggested = null;
  if (!items.length || document.activeElement !== input) return;
  const list = document.createElement('div'), box = input.closest('form')!.getBoundingClientRect(); list.className = 'suggestions';
  items.forEach((item, index) => {
    const button = document.createElement('button'); button.type = 'button';
    button.innerHTML = `<span>${escape(item.label)}</span><small>${escape(item.detail)}</small>`;
    button.onpointerdown = event => { event.preventDefault(); hideSuggestions(); item.choose(); };
    button.onmouseenter = () => markSuggestion(index);
    list.append(button);
  });
  list.style.left = box.left + 'px'; list.style.top = box.bottom + 3 + 'px'; list.style.minWidth = box.width + 'px';
  document.body.append(list); suggested = { input, items, chosen: -1 };
}
function markSuggestion(index: number) {
  if (!suggested) return;
  suggested.chosen = index;
  document.querySelectorAll('.suggestions button').forEach((button, at) => button.classList.toggle('chosen', at === index));
}
function hideSuggestions() { document.querySelector('.suggestions')?.remove(); suggested = null; }
function suggestionKeys(event: KeyboardEvent) {
  if (!suggested || suggested.input !== event.target) return false;
  const count = suggested.items.length;
  if (event.key === 'ArrowDown') { markSuggestion((suggested.chosen + 1) % count); return true; }
  if (event.key === 'ArrowUp') { markSuggestion((suggested.chosen - 1 + count) % count); return true; }
  if (event.key === 'Enter' && suggested.chosen >= 0) { const item = suggested.items[suggested.chosen]; hideSuggestions(); item.choose(); return true; }
  if (event.key === 'Escape') { hideSuggestions(); return false; }
  return false;
}
for (const id of ['#locus', '#toolbar-read']) {
  $(id).addEventListener('keydown', (event: KeyboardEvent) => { if (suggestionKeys(event)) event.preventDefault(); });
  $(id).addEventListener('blur', () => setTimeout(hideSuggestions, 100));
}
$('#locus').oninput = () => {
  updateChrome(); clearTimeout(suggestTimer);
  const text = $('#locus').value.trim(), serial = ++suggestSerial;
  if (text.length < 2 || !/^[A-Za-z][A-Za-z0-9-.]*$/.test(text) || !state.sources.some(s => s.kind === 'bam' && !s.demo)) { hideSuggestions(); return; }
  suggestTimer = setTimeout(() => attempt(async () => {
    const { result } = await rpc<GeneInfo[]>('gene-suggestions', { ...geneOptions(), prefix: text });
    if (serial !== suggestSerial) return;
    showSuggestions($('#locus'), result.map(gene => ({ label: gene.name, detail: `${gene.contig.replace(/^(?!chr)/, 'chr')}:${shown(gene.start - 1)}`,
      choose: () => { $('#locus').blur(); jump(geneLocus(gene)); } })));
  }), 120);
};
$('#toolbar-read').oninput = () => {
  clearTimeout(suggestTimer);
  const text = $('#toolbar-read').value.trim(), serial = ++suggestSerial, source = state.sources.find(s => s.kind === 'bam' && !s.demo);
  if (text.length < 2 || !source) { hideSuggestions(); return; }
  suggestTimer = setTimeout(() => attempt(async () => {
    const { result } = await rpc<string[]>('read-names', { ...sourceInput(source), sourceID: source.id, pane: 'main', prefix: text });
    if (serial !== suggestSerial) return;
    showSuggestions($('#toolbar-read'), result.map(name => ({ label: name, detail: 'in view', choose: () => { $('#toolbar-read').value = name; $('#toolbar-read-form').requestSubmit(); } })));
  }), 150);
};
// A first click selects the region to type over; Escape puts it back, as in the desktop's box.
$('#locus').addEventListener('focus', () => setTimeout(() => $('#locus').select(), 0));
$('#locus').addEventListener('keydown', (event: KeyboardEvent) => { if (event.key === 'Escape') { $('#locus').value = displayLocus(state.locus, baseOffset()); $('#locus').blur(); } });
$('#locus').onblur = () => updateChrome();
/**
 * A region pasted into a region box as it takes the keyboard, while it still holds where the view is, takes the place of
 * all of it, as on the desktop; once typing has started, and with Settings' Paste replaces off, a paste goes in at the caret.
 */
function pasteReplacing(input: HTMLInputElement, pane: string) {
  input.addEventListener('paste', (event: ClipboardEvent) => {
    if (!state.settings.pasteReplaces || input.value !== displayLocus(region(pane), baseOffset())) return;
    const text = event.clipboardData?.getData('text')?.trim(); if (!text) return;
    event.preventDefault();
    // Typed over, so Undo puts back what it held.
    input.select(); document.execCommand('insertText', false, text);
  });
}
pasteReplacing($('#locus'), 'main');
$('#locus-clear').onclick = () => { $('#locus').value = ''; $('#locus').focus(); updateChrome(); };
$('#zoom-in').onclick = () => zoomInPlace(0.5); $('#zoom-out').onclick = () => zoomInPlace(2); attachZoomSlider();
$('#back').onclick = () => { if (state.cursor > 0) jump(state.history[--state.cursor], 'main', false); };
$('#forward').onclick = () => { if (state.cursor < state.history.length - 1) jump(state.history[++state.cursor], 'main', false); };
$('#split').onclick = () => { state.compare = state.compare ? null : { ...state.locus }; layout(); };
$('#hover').onclick = () => setting('readCard', !state.settings.readCard);
/** What the pointer does beside Hover's card, in the menu beside it and on its right click, as the desktop's. */
const pointerItems = (): MenuItem[] => [
  { label: 'Read Pane Follows the Pointer', checked: !!state.settings.hoverInspect, run: () => setting('hoverInspect', !state.settings.hoverInspect) },
  { label: 'Depth Counts at the Pointer', checked: !!state.settings.hoverCounts, run: () => setting('hoverCounts', !state.settings.hoverCounts) },
  { label: 'Pointer Line', checked: !!state.settings.cursorLine, run: () => setting('cursorLine', !state.settings.cursorLine) },
  'separator',
  { label: 'Mark the Selected Base', checked: !!state.settings.selectedBase, run: () => setting('selectedBase', !state.settings.selectedBase) },
];
$('#hover-menu').onclick = () => { const box = ($('#hover-menu') as HTMLElement).getBoundingClientRect(); openMenu(box.left, box.bottom + 3, pointerItems()); };
$('#hover').oncontextmenu = (event: MouseEvent) => { event.preventDefault(); openMenu(event.clientX, event.clientY, pointerItems()); };
$('#log-toggle').onclick = () => { $('#log').hidden = !$('#log').hidden; $('#log-controls').hidden = $('#log').hidden; document.body.classList.toggle('log-open', !$('#log').hidden); if (!$('#log').hidden) renderLog(); scheduleDraw(); };
$('#log-level').onchange = () => renderLog();
$('#log-copy').onclick = () => copyToClipboard(() => shownLogs().map(item => `${item.time}\t${item.level}\t${item.method}\t${item.message}`).join('\n'));
$('#log-clear').onclick = () => { logs = []; $('#log-latest').textContent = ''; $('#log-errors').hidden = true; $('#problem-badge').hidden = true; $('#health').classList.remove('failing'); renderLog(); };
$('#reopen-session').onclick = () => { $('.file-menu').open = false; const last = recentSessions()[0]; if (!last) { toast('No session saved or opened yet'); return; } sessionName = last.name; attempt(() => loadSession(last.session)); };
$('#health').onclick = () => showPanel('problems');
$('#rail-toggle').onclick = () => { document.body.classList.toggle('rail-expanded'); $('#rail-toggle').textContent = document.body.classList.contains('rail-expanded') ? '>' : '<'; scheduleDraw(); };
// The rail lights the panel under the pointer and names it beside it at once, as the desktop's, while it shows no names
// of its own.
const railTip = document.createElement('div'); railTip.className = 'rail-tip'; railTip.hidden = true; railTip.setAttribute('aria-hidden', 'true'); document.body.append(railTip);
document.querySelectorAll<HTMLButtonElement>('.rail [data-panel]').forEach(button => {
  button.addEventListener('mouseenter', () => {
    if (document.body.classList.contains('rail-expanded')) return;
    const box = button.getBoundingClientRect(), rail = $('.rail').getBoundingClientRect();
    railTip.textContent = button.getAttribute('aria-label') ?? ''; railTip.hidden = false;
    railTip.style.right = `${innerWidth - rail.left + 4}px`; railTip.style.top = `${box.top + box.height / 2 - railTip.offsetHeight / 2}px`;
  });
  button.addEventListener('mouseleave', () => { railTip.hidden = true; });
});
$('#wheel-mode').onclick = () => { state.settings.scrollZooms = !state.settings.scrollZooms; saveSettings(); updateChrome(); };
$('#copy-region').onclick = () => copyToClipboard(() => `${state.locus.contig}:${state.locus.start + 1}-${state.locus.end}`).then(copied => {
  if (!copied) return;
  $('#copy-region').classList.add('done'); $('#copy-region').innerHTML = icon('tick'); setTimeout(() => { $('#copy-region').classList.remove('done'); $('#copy-region').innerHTML = icon('copy'); }, 1200);
});
$('#toolbar-read-form').onsubmit = event => { event.preventDefault(); attempt(() => focusOnRead($('#toolbar-read').value.trim())); };
/**
 * As the desktop's read box: the read looked for in every BAM open, pinned to the top of the pile, exempt from
 * downsampling, and the view centred on it, or on the pair when both fit a view of reads.
 */
async function focusOnRead(name: string) {
  // Spaces and newlines a paste brings are dropped: a SAM read name holds none.
  name = name.trim();
  if (!name) return;
  const { found, unread } = await findNamed(name), having = found.filter(bam => bam.entries.length);
  if (!having.length) {
    const missed = missedNamed(name, unread);
    log('warning', 'focus', 'the read was not found'); toast(missed);
    // An index holds aligned records alone, so a read it has not got may be in its BAM all the same.
    for (const source of bamSources().filter(source => source.meta.nameIndex === 'ready')) {
      const { result } = await rpc<boolean>('unaligned', { ...sourceInput(source), name });
      if (!result) continue;
      log('info', 'focus', 'found among the unaligned reads');
      return toast(`${name} is in ${nameOf(source)} but did not align, so it has no place to show`);
    }
    return;
  }
  // Records already in view come first, in any BAM.
  const inView = (bam: NamedIn) => { const held = trackViews.get(`${bam.source.id}:main`)?.data?.locus; return bam.entries.filter(entry => held && entry.contig === held.contig && entry.start < held.end && entry.end > held.start); };
  const holding = having.find(bam => inView(bam).length), entries = holding ? holding.entries : having[0].entries, near = holding ? inView(holding) : entries;
  const isPrimary = (entry: TraceEntry) => !/supplementary|secondary/i.test(entry.kind), contig = (near.find(isPrimary) ?? near[0]).contig;
  const here = entries.filter(entry => entry.contig === contig), primary = here.filter(isPrimary), records = (primary.length ? primary : here).sort((a, b) => a.start - b.start);
  const start = records[0].start, end = Math.max(...records.map(record => record.end)), target = end - start + 600 <= 20_000 ? { start, end } : records[0];
  const span = Math.min(Math.max(1200, target.end - target.start + 600), READ_SPAN_LIMIT), centre = Math.round((target.start + target.end) / 2);
  pinReads([having[0].hash], name);
  jump({ contig, start: Math.max(0, centre - span / 2), end: centre + span / 2 });
  log('info', 'focus', `pinned a read, ${entries.length > here.length ? `${grouped(here.length)} here, ${grouped(entries.length - here.length)} on other contigs` : counted(here.length, 'alignment')}`);
  updateChrome(); scheduleDraw(true);
  // With the parked panels shown, every place it aligned in every BAM goes to Trace, as on the desktop.
  if (state.settings.parkedPanels) { showPanel('trace', true); await buildTrace(name); return; }
  state.panel = 'read'; state.read = null; $('#inspector').hidden = false; renderPanel(); showNamed(name, found, unread);
}
$('#clear-focus').onclick = () => clearFocus();
$('#unmapped').onclick = () => { $('.file-menu').open = false; $('#mates-dialog').showModal(); renderMates(); };
$('#add-track').onclick = () => { $('.file-menu').open = false; chooseTrack(); };
$('#new-tab').onclick = () => { $('.file-menu').open = false; newTab(); };
$('#reload-view').onclick = () => { $('.file-menu').open = false; attempt(reloadView); };
$('#export-reads').onclick = () => { $('.file-menu').open = false; showPanel('export', true); };
$('#slice-bam').onclick = () => { $('.file-menu').open = false; attempt(showSlice); };
$('#take-screenshot').onclick = () => { $('.file-menu').open = false; attempt(screenshot); };
$('#keybindings').onclick = () => { $('.file-menu').open = false; rebinding = null; renderKeys(); $('#keys-dialog').showModal(); };
$('#saved-locations').onclick = () => { $('.file-menu').open = false; renderLocations(); $('#locations-dialog').showModal(); };
$('#keys-reset').onclick = () => { setting('keybindings', {}); rebinding = null; renderKeys(); };
$('#load-genome').onclick = () => { $('.file-menu').open = false; attempt(loadGenome); };
$('#open-terminal').hidden = !wrapper;
$('#open-terminal').onclick = () => { $('.file-menu').open = false; wrapper?.postMessage({ terminal: 'open' }); };

$('#check-updates').onclick = () => { $('.file-menu').open = false; attempt(checkForUpdates); };
$('#about').onclick = () => {
  $('.file-menu').open = false;
  $('#about-fields').innerHTML = field('Version', serverInfo?.version ? `${serverInfo.version}, web` : 'Web, development') + (capabilities ? field('Engine', `${capabilities.engine}, protocol ${capabilities.protocol}`) + field('Threads', capabilities.threads ?? '–')
    + (capabilities.reference ? field('Reference', shownName(capabilities.reference.path)) : '') : field('Engine', 'not connected'));
  $('#about-dialog').showModal();
};
$('#location-form').onsubmit = (event: SubmitEvent) => {
  event.preventDefault();
  const base = $('#location-base').value.trim(), label = $('#location-label').value.trim() || base;
  // Only a base is kept, never a signed URL's query.
  if (!base) return;
  saveLocations([...savedLocations(), { id: uid(), label, base: base.split('?')[0] }]);
  $('#location-base').value = ''; $('#location-label').value = ''; $('#location-add').disabled = true;
};
$('#saved-location').onchange = () => { $('#saved-location-path').hidden = !$('#saved-location').value; $('#saved-location-path').focus(); };
$('#saved-location-path').oninput = () => {
  const location = savedLocations().find(candidate => candidate.id === $('#saved-location').value); if (!location) return;
  $('#open-path').value = resolveLocation(location, $('#saved-location-path').value); updateOpenDialog();
};
// The column picker.
for (const id of ['#table-contig', '#table-start', '#table-end', '#table-label', '#table-base']) $(id).onchange = updateColumnPicker;
$('#table-form').onsubmit = (event: SubmitEvent) => { event.preventDefault(); $('#table-dialog').close(); addStagedTrack(); };
$('#table-cancel').onclick = () => { state.stagedTable = null; };
// Slicing.
$('#slice-source').onchange = $('#slice-regions').oninput = suggestSlice;
$('#slice-form').onsubmit = (event: SubmitEvent) => {
  event.preventDefault();
  const source = state.sources.find(candidate => candidate.id === $('#slice-source').value); if (!source) return;
  $('#slice-run').disabled = true; $('#slice-status').textContent = 'Slicing…';
  attempt(async () => {
    const send = (replace: boolean) => rpc<{ records: number; reads: number; output: string; index: string | null; followedByNameIndex: boolean }>('slice', { ...sourceInput(source), ...state.locus, regions: $('#slice-regions').value, base: state.settings.coordinateBase,
      output: $('#slice-output').value.trim() || $('#slice-output').placeholder, replace, protecting: protectedPaths(), protectingNames: protectedNames() });
    try {
      let reply;
      try { reply = await send(false); }
      catch (error) { if (!/already exists/.test(error.message) || !confirm(`${error.message}. Do you want to replace it?`)) throw error; reply = await send(true); }
      const done = reply.result;
      $('#slice-status').textContent = `Wrote ${counted(done.records, 'record')} for ${counted(done.reads, 'read')}${done.followedByNameIndex ? ', mates found with the name index' : ', mates followed from the mate fields and SA tags'}.${done.index ? '' : ' Its index could not be written. REX needs one to open it: samtools index makes it.'}`;
      // On a shared server the slice and its index, written beside it as Slicer writes them, come down to this browser.
      if (hostedServer()) for (const file of [done.output, done.index]) if (file) await downloadWritten(file);
    } catch (error) { $('#slice-status').textContent = error.message; throw error; }
    finally { $('#slice-run').disabled = false; }
  });
};
$('#collect-mates').onclick = () => attempt(() => collectMates()); $('#clear-mates').onclick = () => { state.mates = []; renderMates(); };
$('#copy-mates').onclick = () => copyToClipboard(() => state.mates.map(row => `>${row.name}\n${row.sequence}\n`).join(''));
$('#close-panel').onclick = () => { $('#inspector').hidden = true; renderPanel(); scheduleDraw(); };
$('#panel-reset').onclick = () => {
  if (state.panel === 'display') return resetDisplay();
  for (const key of filterKeys) state.settings[key] = structuredClone(defaults[key]);
  saveSettings(); state.version++; renderPanel(); scheduleDraw(true);
};
// One look in every tab, as desktop REX holds one: what another tab sets in Filter and Display, and the pointer's settings,
// reach this one at once, as a new tab starts with them. A tab's grouping stays its own, as it follows its own junction.
const sharedLook = [...filterKeys, 'showsUnmappedMates', ...displayChoices.flat(), 'readCard', 'hoverInspect', 'hoverCounts', 'cursorLine', 'selectedBase'];
window.addEventListener('storage', event => {
  if (event.key !== 'rex-web-settings' || !event.newValue) return;
  let taken: Settings; try { taken = loadSettings(JSON.parse(event.newValue)); } catch { return; }
  // A tab's own Group or Realignment verdict stays, over what every tab shares.
  if (staysInItsTab(state.settings.colourBy)) { colourBeneath = taken.colourBy; taken.colourBy = state.settings.colourBy; }
  const changed = sharedLook.filter(key => JSON.stringify(taken[key]) !== JSON.stringify(state.settings[key]));
  if (!changed.length) return;
  for (const key of changed) state.settings[key] = taken[key];
  if (changed.includes('expandInsertions')) insertionChoices.clear();
  if (changed.some(key => fetched.has(key))) state.version++;
  if (changed.includes('allelePercent')) retitleCoverage();
  if (changed.includes('cigarColours')) applyCigarColours();
  updateChrome(); renderPanel(); scheduleDraw(true);
});
$('#screenshot').onclick = () => attempt(screenshot);
$('#align-form').onsubmit = event => { event.preventDefault(); attempt(async () => {
  const form = Object.fromEntries(new FormData(event.target as HTMLFormElement)); $('#align-status').textContent = 'Aligning…';
  const { result } = await rpc('align', form);
  $('#align-results').innerHTML = `<table><thead><tr><th>Contig</th><th>Position</th><th>MAPQ</th><th>CIGAR</th><th>Strand</th><th>NM</th></tr></thead><tbody>${result.hits.map(hit => `<tr data-start="${hit.start}" data-contig="${escape(hit.contig)}"><td>${escape(hit.contig)}</td><td>${shown(hit.start)}</td><td>${hit.mapq}</td><td>${cigarHTML(hit.cigar)}</td><td>${hit.reverse ? '−' : '+'}</td><td>${hit.nm ?? '—'}</td></tr>`).join('')}</tbody></table>${result.failures.map(failure => `<p class="muted">${escape(failure)}</p>`).join('')}`;
  $('#align-status').textContent = counted(result.hits.length, 'alignment');
}); };
$('#align-results').onclick = event => { const row = event.target.closest('tr[data-start]'); if (row) { $('#align-dialog').close(); jump({ contig: row.dataset.contig, start: Math.max(0, +row.dataset.start - 300), end: +row.dataset.start + 700 }); } };
$('#clear-align').onclick = () => { $('#align-results').replaceChildren(); $('#align-status').textContent = ''; };
$('#copy-align').onclick = () => copyToClipboard(() => $('#align-results').innerText);
$('#build-index').onclick = () => attempt(async () => { $('#align-status').textContent = 'Building an index…'; await rpc('build-index', Object.fromEntries(new FormData($('#align-form')))); $('#align-status').textContent = 'Index ready'; });
/** The read through bwa-mem2 alone, as DNA is aligned, or then TARS, as RNA is, against the dialog's reference. */
function runRoute(route: 'bwa' | 'tars') {
  return attempt(async () => {
    const data = Object.fromEntries(new FormData($('#align-form'))); $('#align-status').textContent = route === 'bwa' ? 'Running BWA…' : 'Running BWA + TARS…';
    // A picked index of the BAM's build first, then the references known here, as the desktop's BWA takes them.
    const build = state.sources.find(source => source.kind === 'bam' && !source.demo)?.meta.build;
    const { result } = await rpc<{ report: string; aligner: string; reference: string | null; sidecar: string | null; index: { prefix: string; place: string } | null }>('tars',
      { ...data, route, zeroBased: baseOffset() === 0, references: knownReferences(), ...(build ? { build } : {}), sidecars: String(data.sidecars).split('\n').map(line => line.trim()).filter(Boolean) });
    // Which reference, aligner, index and sidecar the run used, and where the index was.
    const used = [result.reference ? `reference ${shownName(result.reference)}` : '', result.aligner, result.index ? `its index ${result.index.place}` : '', result.sidecar ? `sidecar ${shownName(result.sidecar)}` : ''].filter(Boolean).join(' · ');
    $('#align-results').innerHTML = `<p class="dim small" data-sensitive title="${escape(result.index?.prefix ?? '')}">${escape(used)}</p><pre>${escape(result.report)}</pre>`; $('#align-status').textContent = 'Finished';
  });
}
$('#bwa-run').onclick = () => runRoute('bwa');
$('#tars-run').onclick = () => runRoute('tars');
$('#save-session').onclick = () => { $('.file-menu').open = false; attempt(() => saveSession(false)); };
$('#save-session-as').onclick = () => { $('.file-menu').open = false; attempt(() => saveSession(true)); };
$('#load-session').onclick = () => { $('.file-menu').open = false; $('#session-file').click(); };
$('#session-file').onchange = event => attempt(async () => {
  const file = event.target.files[0]; event.target.value = '';
  const session = JSON.parse(await file.text());
  sessionName = file.name.replace(/\.(rexsession|rexwebsession|json)$/i, '');
  await loadSession(session); rememberSession(sessionName, session);
});
/**
 * What a session may set: how its view draws and filters its reads, as a desktop session's display and rules. The
 * programs REX runs, its paths, the aligner and where exports go stay the person's own, whoever saved the session.
 */
const sessionSettings = new Set(['rowHeight', 'bases', 'clips', 'clipBases', 'mismatchStyle', 'showsUnmappedMates', 'pairs', 'shadeBy', 'shadeMapq', 'cursorLine', 'colourBy', 'insertSmall',
  'insertLarge', 'minimumMappingQuality', 'hideDuplicates', 'hideSecondary', 'hideSupplementary', 'requireSoftClip', 'downsample', 'downsampleDepth', 'minimumInsertSize',
  'sortKey', 'sortTag', 'sortDescending', 'groupBy', 'tagRules', 'shadeQuality', 'hoverCounts', 'hoverInspect', 'readCard', 'expandVdj', 'expandInsertions', 'referenceMinus', 'selectionGrabsMates']);
async function loadSession(session: any) {
  if (Array.isArray(session?.tabs)) return loadDesktopSession(session);
  if (![1, 2].includes(session.version) || !Array.isArray(session.sources)) throw new Error('This is not a REX session');
  for (const source of state.sources) if (source.path) attempt(() => rpc('close', { ...sourceInput(source), sourceID: source.id }));
  state.sources = []; state.selected.clear(); state.read = null; state.history = []; state.cursor = -1; state.mates = []; state.compare = null;
  const taken: Record<string, any> = Object.fromEntries(Object.entries(session.settings ?? {}).filter(([key]) => sessionSettings.has(key)));
  // Shading was a switch before Shade by.
  if (typeof taken.shadeMapq === 'boolean' && !('shadeBy' in taken)) taken.shadeBy = taken.shadeMapq || taken.colourBy === 'Mapping quality' ? 'Mapping quality' : 'None';
  delete taken.shadeMapq;
  state.settings = loadSettings({ ...state.settings, ...taken }); saveSettings(); state.version++;
  state.tracks = (session.tracks ?? []).filter(track => typeof track?.path === 'string').map(track => ({ path: track.path, ...(track.kind === 'variants' ? { kind: 'variants' as const } : {}) }));
  try {
    for (const source of session.sources) if (source.kind === 'bam' && typeof source.path === 'string') await openSource({ path: source.path, index: source.index });
    if (session.locus) jump(session.locus);
    if (session.compare) state.compare = clampLocus(session.compare, contigLength(session.compare));
  } finally { layout(); renderPanel(); }
}
// The wrapper opens paths through here; timings are for performance checks.
document.addEventListener('dragover', event => { if (event.dataTransfer?.types.includes('Files')) { event.preventDefault(); document.body.classList.add('dropping'); } });
document.addEventListener('dragleave', event => { if (!event.relatedTarget) document.body.classList.remove('dropping'); });
document.addEventListener('drop', event => {
  if (!event.dataTransfer?.files.length) return;
  event.preventDefault(); document.body.classList.remove('dropping');
  attempt(async () => {
    const files = [...event.dataTransfer!.files];
    const session = files.find(file => /\.(rexsession|rexwebsession|json)$/i.test(file.name));
    if (session) return loadSession(JSON.parse(await session.text()));
    // Variants, fusions and tables dropped open as the panels open them.
    for (const file of files.filter(file => /\.(vcf|vcf\.gz|bcf)$/i.test(file.name))) { const path = await uploaded(file); uploads.add(path); await openVariants(path); }
    for (const file of files.filter(file => /fusion.*\.(tsv|csv)$/i.test(file.name))) { const path = await uploaded(file); uploads.add(path); await loadFusions(path); }
    chosenFiles.clear(); for (const file of files) chosenFiles.set(fileKey(file), file);
    for (const file of files.filter(file => /\.(bam|cram)$/i.test(file.name))) {
      if (!await uploadAlignment(file)) { showOpenDialog('local'); $('#upload-status').hidden = false; $('#upload-status').textContent = `Drop ${file.name} with its index.`; return; }
    }
    for (const file of files.filter(file => /\.(bed|tsv|csv|txt)$/i.test(file.name) && !/fusion/i.test(file.name))) { const path = await uploaded(file); uploads.add(path); await openTable(path); }
    layout(); renderPanel();
  });
});
window.rex = { openPath: path => attempt(() => openSource({ path })), timings: () => browserTrace.slice() };
document.addEventListener('keydown', event => {
  const target = event.target as HTMLInputElement;
  if (event.key === 'Escape' && (target.dataset.pathSetting || target.dataset.program || target.dataset.renameSet)) { editingPath = null; renamingSet = null; renderPanel(); return; }
  if (event.key !== 'Enter') return;
  if (target.dataset.pathSetting) {
    event.preventDefault(); setting(target.dataset.pathSetting, target.value.trim()); editingPath = null;
    attempt(async () => { await configure(); resetGenes(); await refreshReferences(); await refreshAlignerIndexes(); renderPanel(); });
  }
  if (target.dataset.program) {
    event.preventDefault(); setting('executables', { ...state.settings.executables, [target.dataset.program]: target.value.trim() }); editingPath = null;
    attempt(async () => { await configure(); await refreshReferences(); renderPanel(); });
  }
  if (target.dataset.renameSet) {
    event.preventDefault(); const name = target.value.trim(), id = target.dataset.renameSet;
    if (name) state.settings.baseSets = state.settings.baseSets.map((set: BaseSet) => set.id === id ? { ...set, name } : set);
    renamingSet = null; saveSettings(); renderPanel();
  }
}, true);
window.addEventListener('keydown', event => {
  if (picking && event.key === 'Escape') { event.preventDefault(); stopPicking(); return; }
  // A shortcut being rebound takes the next keys pressed.
  if (rebinding) {
    event.preventDefault(); event.stopPropagation();
    if (event.key === 'Escape') { rebinding = null; renderKeys(); return; }
    if (['Meta', 'Shift', 'Alt', 'Control'].includes(event.key)) return;
    const name = event.key === 'Backspace' || event.key === 'Delete' ? '' : keyName(event);
    setting('keybindings', { ...state.settings.keybindings, [rebinding]: name }); rebinding = null; renderKeys(); return;
  }
  const typing = ['INPUT', 'TEXTAREA', 'SELECT'].includes(document.activeElement?.tagName ?? '') || !!document.querySelector('dialog[open]');
  const command = event.metaKey || event.ctrlKey, key = event.key.toLowerCase();
  const take = (run: () => void) => { event.preventDefault(); run(); };
  // Tabs by number, as the desktop's Go to Tab: this browser's tabs are the page's own windows.
  if (event.altKey && !command && /^Digit[1-9]$/.test(event.code)) return;
  const pressed = command || event.altKey ? keyName(event) : '';
  const bound = pressed ? commands.find(candidate => keyOf(candidate.id) === pressed) : undefined;
  // Opening, the region box and the session go whatever has the focus; the rest wait for no box being typed in.
  // Reload too, so ⌘R never reloads the page from a box, as the browser's would.
  if (bound && (['open', 'openURL', 'openTrack', 'goToRegion', 'saveSession', 'saveSessionAs', 'newTab', 'reload'].includes(bound.id) || !typing)) return take(bound.run);
  if (typing) return;
  // Escape stops a read of the view under way, as the Stop on its card does.
  if (event.key === 'Escape' && !command && [...paneViews.keys()].map(stopReading).some(Boolean)) return event.preventDefault();
  if (!command && !state.sources.length) return;
  const span = state.locus.end - state.locus.start;
  if (!command && event.key === 'ArrowLeft') return take(() => pan('main', -Math.max(1, Math.round(span / 4))));
  if (!command && event.key === 'ArrowRight') return take(() => pan('main', Math.max(1, Math.round(span / 4))));
  if (!command && (event.key === '+' || event.key === '=')) return take(() => zoomInPlace(0.5));
  if (!command && event.key === '-') return take(() => zoomInPlace(2));
});
applyInterfaceSize(); applyPanelWidth(); applyCigarColours(); renderRecent(); renderLocations(); renderPanel(); updateChrome();
attempt(async () => {
  capabilities = (await rpc<Capabilities>('capabilities')).result;
  serverInfo = await server<ServerInfo>('/api/info').catch(() => undefined);
  // Before any link is read, so a link's dialog asks for no token the tunnel already shared.
  if (serverInfo?.hosted) await takeBrowserToken(claimCode).catch(error => log('warning', 'token', 'A warning, in the Problems panel', error.message));
  $('#check-updates').disabled = !serverInfo?.updates;
  $('#check-updates').title = serverInfo?.updates ? 'Checks the release feed this copy names, and nothing else' : 'This copy names no update feed: start the server with REX_UPDATE_FEED set';
  await configure();
  log('detail', 'engine', `${capabilities.engine} ready, ${capabilities.threads ?? '?'} threads`); updateChrome(); renderPanel();
}).then(() => { linksReady = true; takeViewLink(); });
