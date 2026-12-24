import AppKit
import SwiftUI
import GBCore

/// The reference sequence, drawn as coloured letters when there is room for
/// them, as coloured ticks when there is not, and as a flat bar when zoomed out.
final class SequenceView: NSView {
    // A strip of bases laid on the reference compares itself with what is
    // under it, so it is told when that moves.
    var locus = Locus(contig: "chr1", start: 0, end: 1000) { didSet {
        needsDisplay = true
        if locus != oldValue { BaseStrip.refreshAll() }
    } }
    var bases: [UInt8]? { didSet {
        needsDisplay = true
        if bases != oldValue { BaseStrip.refreshAll() }
    } }
    /// Showing the negative strand, as IGV's flipped sequence track does:
    /// each base drawn as its complement.
    var isReverseStrand = false { didSet { needsDisplay = true } }
    /// Shown in place of bases when there are none to draw.
    var note = "" { didSet { if note != oldValue { needsDisplay = true } } }
    var markers: [Int] = [] { didSet { if markers != oldValue { needsDisplay = true } } }

    private static let complement: [UInt8] = {
        var table = [UInt8](0...255)
        for (from, to) in [("A", "T"), ("T", "A"), ("C", "G"), ("G", "C"),
                           ("a", "t"), ("t", "a"), ("c", "g"), ("g", "c")] {
            table[Int(UInt8(ascii: Character(from).unicodeScalars.first!))] =
                UInt8(ascii: Character(to).unicodeScalars.first!)
        }
        return table
    }()

    override var isFlipped: Bool { true }

    let panning = DragPan()
    override func mouseDown(with event: NSEvent) { panning.press(at: convert(event.locationInWindow, from: nil)) }
    override func mouseDragged(with event: NSEvent) {
        panning.drag(to: convert(event.locationInWindow, from: nil), locus: locus, in: self)
    }
    override func scrollWheel(with event: NSEvent) {
        if !panning.scroll(event, locus: locus, in: self) { super.scrollWheel(with: event) }
    }
    override func mouseUp(with event: NSEvent) { _ = panning.release() }

    // A strip laid on the reference finds it where it is once it has a frame,
    // as after a switch of tab rebuilds the tracks.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        BaseStrip.refreshAll()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        BaseStrip.refreshAll()
    }

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        BaseStrip.refreshAll()
    }

    /// The reference as this track draws it, from a position on, for a strip
    /// of bases laid on it: complemented while it shows the other strand.
    func referenceBases(from position: Int, count: Int) -> [UInt8]? {
        guard let bases, !bases.isEmpty else { return nil }
        return (0..<count).map { offset in
            let index = position + offset - locus.start
            guard index >= 0, index < bases.count else { return UInt8(ascii: "N") }
            return isReverseStrand ? Self.complement[Int(bases[index])] : bases[index]
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        defer { drawMarkers(markers, on: locus) }
        Theme.background.setFill()
        bounds.fill()
        guard let bases, !bases.isEmpty else {
            drawMessage(note)
            return
        }

        let scale = Scale(locus: locus, in: self)
        let pointsPerBase = 1.0 / scale.basesPerPoint

        // Below two points a base, individual colours stop being readable
        // and turn into noise, so a neutral bar is drawn instead. Five held
        // them back longer than the reads', which show from one.
        guard pointsPerBase >= 2 else {
            Theme.gridLine.setFill()
            NSRect(x: 0, y: bounds.height / 2 - 2.5, width: bounds.width, height: 5).fill()
            drawMessage("Zoom in to read bases")
            return
        }

        let showLetters = scale.showsLetters
        let font = Self.letterFont(across: CGFloat(pointsPerBase), height: bounds.height - 2)
        let inset: CGFloat = 0

        for offset in 0..<bases.count {
            let x = scale.x(locus.start + offset)
            if x < -pointsPerBase || x > bounds.width { continue }
            let raw = bases[offset]
            let base = isReverseStrand ? SequenceView.complement[Int(raw)] : raw
            // Lowercase means soft-masked: a repeat that RepeatMasker or
            // Tandem Repeats Finder called. Kept visible rather than folded
            // away, because a read sitting in one is a read that multimaps.
            let isSoftMasked = base >= UInt8(ascii: "a") && base <= UInt8(ascii: "z")
            let colour = Theme.referenceBase(base)
            let rect = scale.pixelRect(from: x + inset,
                                       to: x + CGFloat(pointsPerBase) - inset,
                                       y: 2, height: bounds.height - 4)

            if showLetters {
                // Plain coloured letter on the background, as IGV draws it.
                // A tint behind every base turned the track into a band of
                // pastel boxes and washed the letters out.
                let letter = String(UnicodeScalar(base)) as NSString
                let size = letter.size(withAttributes: [.font: font])
                let middle = isSoftMasked ? font.xHeight : font.capHeight
                letter.draw(at: NSPoint(x: rect.midX - size.width / 2,
                                        y: rect.midY + middle / 2 - font.ascender),
                            withAttributes: [.font: font,
                                             .foregroundColor: isSoftMasked
                                                ? colour.withAlphaComponent(0.55) : colour])
            } else {
                colour.withAlphaComponent(isSoftMasked ? 0.34 : 0.72).setFill()
                rect.fill()
            }
        }
    }

    /// The biggest letter a base has room for: a capital centred in the
    /// height, a lowercase letter's x-height centred with a g's tail still
    /// inside it, and a gap left between neighbours across.
    private static func letterFont(across width: CGFloat, height: CGFloat) -> NSFont {
        let unit = Fonts.monospaced(100, .bold, fitted: true)
        let advance = ("G" as NSString).size(withAttributes: [.font: unit]).width
        let tall = max(unit.capHeight, unit.xHeight - 2 * unit.descender)
        let size = min(height / tall, 0.85 * width / advance) * 100
        return Fonts.monospaced(max(1, (size * 2).rounded(.down) / 2), .bold, fitted: true)
    }

    private func drawMessage(_ text: String) {
        let string = text as NSString
        // Cut short at its end, not off at both, across half a narrow split.
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Fonts.system(10),
            .foregroundColor: Theme.dimText,
            .paragraphStyle: style,
        ]
        let height = string.size(withAttributes: attributes).height
        string.draw(in: NSRect(x: 4, y: (bounds.height - height) / 2,
                               width: max(0, bounds.width - 8), height: height),
                    withAttributes: attributes)
    }
}

/// Gene models from the ensembl cache: gene body, exons, strand direction.
final class GeneTrackView: NSView {
    static var rowHeight: CGFloat { 30 * Theme.uiScale }

    /// Changes as a remote reference's bases for codons land, to draw them.
    var basesLanded = 0 { didSet { if basesLanded != oldValue { needsDisplay = true } } }

    let panning = DragPan()
    /// The reference at 1-based positions, for the codon a click lands in.
    var referenceBases: (([Int]) -> [UInt8]?)?
    var reference: ReadReference? { didSet { if reference != oldValue { needsDisplay = true } } }
    var alleles: AlleleCounts? { didSet { if alleles != oldValue { needsDisplay = true } } }
    var onShowGene: ((Gene) -> Void)?
    var onPinEnds: ((Gene) -> Void)?
    var onPinMarker: ((Int) -> Void)?
    var onRemoveMarker: ((Int) -> Void)?
    /// Whether IMGT's VDJ genes are added, or nil when the build has none.
    var expandsVdj: Bool?
    var onExpandVdj: ((Bool) -> Void)?
    var build = 38
    private var card: NSPopover?

    override func mouseDown(with event: NSEvent) { panning.press(at: convert(event.locationInWindow, from: nil)) }
    override func mouseDragged(with event: NSEvent) {
        panning.drag(to: convert(event.locationInWindow, from: nil), locus: locus, in: self)
    }
    override func scrollWheel(with event: NSEvent) {
        if !panning.scroll(event, locus: locus, in: self) { super.scrollWheel(with: event) }
    }

    /// A click on a gene's row says what it is, and what is where the click
    /// landed, in a card beside it.
    override func mouseUp(with event: NSEvent) {
        guard panning.release() else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard let index = gene(at: point) else { return }
        let entry = transcripts[index]
        let position = Scale(locus: locus, in: self).position(point.x) + 1
        let forward = entry.transcript?.isForward ?? entry.gene.isForward
        card?.close()
        let shown = NSPopover()
        shown.behavior = .transient
        let host = NSHostingController(rootView: GeneCard(
            gene: entry.gene, transcript: entry.gene.imgt == nil ? entry.transcript : nil, contig: locus.contig,
            position: position, build: build,
            bases: { [weak self] in self?.referenceBases?($0) },
            readCodons: { [weak self] in self?.readCodons(at: $0, forward: forward) ?? [] },
            showWhole: { [weak self] in
                self?.card?.close()
                self?.onShowGene?(entry.gene)
            }))
        host.sizingOptions = .preferredContentSize
        shown.contentViewController = host
        // Just above the reference strip over the genes, so its bases stay in
        // view, else above the click: the genes sit at the foot of the window.
        if let (strip, edge) = referenceEdge(above: point) {
            shown.show(relativeTo: edge, of: strip, preferredEdge: .minY)
        } else {
            shown.show(relativeTo: NSRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2), of: self, preferredEdge: .minY)
        }
        card = shown
    }

    /// The top edge of the reference strip nearest above this track, at a
    /// point's x, in the strip's own points.
    private func referenceEdge(above point: NSPoint) -> (SequenceView, NSRect)? {
        guard let root = window?.contentView else { return nil }
        var strips: [SequenceView] = []
        func collect(_ view: NSView) {
            if let strip = view as? SequenceView, !strip.isHiddenOrHasHiddenAncestor, strip.bounds.height > 0 {
                strips.append(strip)
            }
            view.subviews.forEach(collect)
        }
        collect(root)
        let here = convert(point, to: nil)
        let top = convert(NSPoint(x: point.x, y: visibleRect.minY), to: nil).y
        guard let strip = strips.map({ (strip: $0, frame: $0.convert($0.bounds, to: nil)) })
            .filter({ $0.frame.minX <= here.x && here.x <= $0.frame.maxX && $0.frame.minY >= top - 1 })
            .min(by: { $0.frame.minY < $1.frame.minY })?.strip else { return nil }
        return (strip, NSRect(x: strip.convert(here, from: nil).x - 1, y: 0, width: 2, height: 1))
    }

    var locus = Locus(contig: "chr1", start: 0, end: 1000) { didSet { resize() } }
    var transcripts: [(gene: Gene, transcript: Transcript?)] = [] {
        didSet {
            rows = Gene.rows(lines: transcripts.indices.map { (key: transcripts[$0].gene.id, start: span($0).start, end: span($0).end) })
            names = [:]
            resize()
        }
    }

    /// What a line draws: its transcript, first exon to last, else the whole
    /// gene while the exons load. The gene's own span covers every one of its
    /// transcripts, so a line drawn by it ran past the transcript's ends.
    private func span(_ index: Int) -> (start: Int, end: Int) {
        let entry = transcripts[index]
        return entry.transcript.map { ($0.start, $0.end) } ?? (entry.gene.start, entry.gene.end)
    }
    var markers: [Int] = [] { didSet { if markers != oldValue { needsDisplay = true } } }
    /// Each gene's row, shared by genes that do not overlap, so a busy view
    /// fits the track's height.
    private var rows: [Int] = []
    /// Where each gene's name was last drawn, so a click on it finds the gene.
    private var names: [Int: NSRect] = [:]

    override var isFlipped: Bool { true }

    /// The gene under a point: on its row, over its body or its name.
    private func gene(at point: NSPoint) -> Int? {
        guard point.y >= 4 else { return nil }
        let row = Int((point.y - 4) / Self.rowHeight)
        let scale = Scale(locus: locus, in: self)
        return transcripts.indices.first { index in
            rows[index] == row
                && scale.x(span(index).start - 1) - 3 <= point.x
                && point.x <= scale.x(span(index).end) + 3
        } ?? names.first { $0.value.contains(point) }?.key
    }

    /// A gene's own menu: there, its ends pinned, its name copied; then a
    /// line, as on every track. The track had no menu at all.
    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let index = gene(at: point) {
            let gene = transcripts[index].gene
            if let onShowGene {
                menu.addItem(ActionItem("Show the Whole Gene") { onShowGene(gene) })
            }
            if let onPinEnds {
                menu.addItem(ActionItem("Pin Its Ends", tip: "A line down every track at its start and end") {
                    onPinEnds(gene)
                })
            }
            menu.addItem(ActionItem("Copy \(gene.name)") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(gene.name, forType: .string)
            })
            menu.addItem(.separator())
        }
        if let expandsVdj, let onExpandVdj {
            let item = ActionItem("Expand VDJ Genes",
                                  tip: "Adds IMGT's IG and TR genes, as CIDER uses them, where Ensembl leaves them out "
                                    + "or names them otherwise") { onExpandVdj(!expandsVdj) }
            item.state = expandsVdj ? .on : .off
            menu.addItem(item)
        }
        if let line = lineItem(at: point.x, on: locus, markers: markers, pin: onPinMarker, remove: onRemoveMarker) {
            menu.addItem(line)
        }
        return menu.items.isEmpty ? nil : menu
    }

    /// Where a tour points at a position: on the row of the gene there.
    func tourPoint(forPosition position: Int) -> NSPoint {
        let row = transcripts.indices.first {
            span($0).start <= position && position <= span($0).end
        }.map { rows[$0] } ?? 0
        return NSPoint(x: Scale(locus: locus, in: self).x(position - 1),
                       y: 4 + CGFloat(row) * Self.rowHeight + Self.rowHeight * 0.66)
    }

    private func resize() {
        let needed = max(1, (rows.max() ?? 0) + 1) * Int(Self.rowHeight) + 8
        setFrameSize(NSSize(width: frame.width,
                            height: max(CGFloat(needed), superview?.bounds.height ?? 60)))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        defer { drawMarkers(markers, on: locus) }
        Theme.background.setFill()
        dirtyRect.fill()

        guard !transcripts.isEmpty else {
            let text = "No genes overlap this view" as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: Fonts.system(10), .foregroundColor: Theme.dimText]
            let size = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: 8),
                      withAttributes: attributes)
            return
        }

        let scale = Scale(locus: locus, in: self)
        // Where the next gene along each row starts, for a name to stop short of.
        var nextStart = [CGFloat](repeating: .greatestFiniteMagnitude, count: transcripts.count)
        var rowNext: [Int: CGFloat] = [:]
        for index in transcripts.indices.reversed() {
            nextStart[index] = rowNext[rows[index]] ?? .greatestFiniteMagnitude
            rowNext[rows[index]] = max(scale.x(span(index).start - 1), 0)
        }
        // Where the last name drawn along each row ends.
        var nameEnds: [Int: CGFloat] = [:]

        for (index, entry) in transcripts.enumerated() {
            let top = CGFloat(rows[index]) * Self.rowHeight + 4
            if top > dirtyRect.maxY || top + Self.rowHeight < dirtyRect.minY { continue }

            let axis = top + 20
            let geneStart = scale.x(span(index).start - 1)
            let geneEnd = scale.x(span(index).end)
            let clippedStart = max(geneStart, 0)
            let clippedEnd = min(geneEnd, bounds.width)

            // Intron line, broken where an insertion opens a column, as IGV
            // breaks every track there.
            Theme.dimText.withAlphaComponent(0.5).setFill()
            var lineFrom = clippedStart
            for column in scale.columns where span(index).start - 1 < column.position && column.position < span(index).end {
                let gapLeft = scale.right(column.position - 1), gapRight = scale.x(column.position)
                if gapLeft > lineFrom {
                    scale.pixelRect(from: lineFrom, to: min(gapLeft, clippedEnd), y: axis - 0.75, height: 1.5).fill()
                }
                lineFrom = max(lineFrom, gapRight)
            }
            if clippedEnd > lineFrom {
                scale.pixelRect(from: lineFrom, to: clippedEnd, y: axis - 0.75, height: 1.5).fill()
            }

            // Direction arrows along the intron line.
            let arrow = (entry.gene.isForward ? "\u{203A}" : "\u{2039}") as NSString
            let arrowAttributes: [NSAttributedString.Key: Any] = [
                .font: Fonts.system(11, .bold),
                .foregroundColor: Theme.dimText.withAlphaComponent(0.8)]
            var x = clippedStart + 16
            while x < clippedEnd - 8 {
                if scale.column(at: x + 3) == nil {
                    arrow.draw(at: NSPoint(x: x, y: axis - 8), withAttributes: arrowAttributes)
                }
                x += 34
            }

            // Exons: coding blocks tall, untranslated ones half height.
            if let transcript = entry.transcript {
                for exon in transcript.exons {
                    let x0 = scale.x(exon.start - 1)
                    let x1 = scale.right(exon.end - 1)
                    if x1 < -2 || x0 > bounds.width + 2 { continue }
                    // IMGT gives a gene as one block, drawn as a coding one.
                    let coding = entry.gene.imgt != nil || exon.codingStart > 0
                        && exon.end >= exon.codingStart && exon.start <= exon.codingEnd
                    let height: CGFloat = coding ? 13 : 7
                    (entry.gene.isDriver ? Theme.driverGene : Theme.forwardRead).setFill()
                    var from = x0
                    for column in scale.columns where exon.start - 1 < column.position && column.position < exon.end {
                        scale.pixelRect(from: from, to: scale.right(column.position - 1),
                                        y: axis - height / 2, height: height).fill()
                        from = scale.x(column.position)
                    }
                    scale.pixelRect(from: from, to: max(x1, from + 2),
                                    y: axis - height / 2, height: height).fill()
                }
                if scale.showsLetters { drawAminoAcids(of: transcript, driver: entry.gene.isDriver, axis: axis, scale: scale) }
            }

            // Label sits above the model, pinned into view for off-screen genes.
            // It drops the transcript to stop short of the next gene along the
            // row. Where the last name covers the gene's start, it goes further
            // along the gene if it fits there, and is otherwise left out, as in
            // IGV: a click on the gene still says what it is.
            names[index] = nil
            let row = rows[index]
            let start = max(clippedStart, 4)
            let lastEnd = nameEnds[row] ?? -.greatestFiniteMagnitude
            let left = max(start, lastEnd + 6)
            guard left == start || left < clippedEnd else { continue }
            // A gene's MANE Plus Clinical line, under its Select, says so.
            let clinical = entry.transcript?.mane == .plusClinical
            let driver = entry.gene.isDriver && !clinical
            let marker = driver
                ? (entry.gene.driverType.isEmpty ? "★ " : "★ \(entry.gene.driverType) ")
                : ""
            let short = (marker + entry.gene.name + (clinical ? " · Plus Clinical" : "")) as NSString
            let full = (marker + entry.gene.name + (entry.transcript.map { " · \($0.name)" } ?? "")
                        + (clinical ? " · MANE Plus Clinical" : "")) as NSString
            let labelAttributes: [NSAttributedString.Key: Any] = [
                .font: Fonts.system(10, driver ? .bold : .medium),
                .foregroundColor: clinical ? Theme.dimText : driver ? Theme.driverGene : Theme.text]
            let fullSize = full.size(withAttributes: labelAttributes)
            let label = left + fullSize.width + 6 <= nextStart[index] ? full : short
            let size = label === full ? fullSize : label.size(withAttributes: labelAttributes)
            if left > start, left + size.width > clippedEnd { continue }
            let labelX = min(left, max(4, bounds.width - size.width - 4))
            guard labelX >= lastEnd + 6 else { continue }
            let backing = NSRect(x: labelX - 2, y: top - 1, width: size.width + 4, height: size.height)
            Theme.background.withAlphaComponent(0.85).setFill()
            backing.fill()
            label.draw(at: NSPoint(x: labelX, y: top), withAttributes: labelAttributes)
            nameEnds[row] = labelX + size.width
            names[index] = backing
        }
    }
}

extension GeneTrackView {
    func drawAminoAcids(of transcript: Transcript, driver: Bool, axis: CGFloat, scale: Scale) {
        let shown = (locus.start + 1)...max(locus.start + 1, locus.end)
        let font = Fonts.monospaced(9, .bold)
        for codon in GenePlace.codons(of: transcript, overlapping: shown) {
            guard let bases = forwardBases(at: codon.positions) else { continue }
            let coding = transcript.isForward ? bases : bases.map(GeneticCode.complement)
            guard let amino = GeneticCode.aminoAcid(of: String(decoding: coding, as: UTF8.self)) else { continue }
            let cells = codon.positions.map {
                scale.pixelRect(from: scale.x($0 - 1), to: scale.right($0 - 1), y: axis - 6.5, height: 13)
            }
            if codon.number % 2 == 0 {
                Theme.background.withAlphaComponent(0.3).setFill()
                cells.forEach { $0.fill() }
            }
            var label = String(amino.one)
            if driver, let changed = missense(codon, forward: transcript.isForward, amino: amino.one) {
                label += ">" + String(changed)
                Theme.failing.setStroke()
                for cell in cells {
                    let outline = NSBezierPath(rect: cell.insetBy(dx: 0.75, dy: 0.75))
                    outline.lineWidth = 1.5
                    outline.stroke()
                }
            }
            let text = label as NSString
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
            let size = text.size(withAttributes: attributes)
            let middle = cells[1]
            text.draw(at: NSPoint(x: middle.midX - size.width / 2, y: middle.midY - size.height / 2), withAttributes: attributes)
        }
    }

    private func forwardBases(at positions: [Int]) -> [UInt8]? {
        if let reference {
            let found = positions.compactMap { reference.base(at: $0 - 1) }
            if found.count == positions.count { return found }
        }
        return referenceBases?(positions)
    }

    private func missense(_ codon: GenePlace.Codon, forward: Bool, amino: Character) -> Character? {
        readCodons(at: codon.positions, forward: forward).lazy
            .compactMap { GeneticCode.aminoAcid(of: String(decoding: $0.codon, as: UTF8.self))?.one }
            .first { $0 != amino && $0 != "*" }
    }

    /// What a change the reads carry needs to show: this many reads, and this
    /// share of the calls, carrying another base. The gene card says so.
    static let codonReads = 3
    static let codonShare = 0.2

    /// A codon as the reads change it, on the coding strand: one for each of
    /// its bases where at least `codonReads` reads, and `codonShare` of the
    /// calls, carry another, with how many calls do of how many.
    func readCodons(at positions: [Int], forward: Bool) -> [(codon: [UInt8], carried: Int, calls: Int)] {
        guard let alleles, let bases = forwardBases(at: positions) else { return [] }
        let coding = forward ? bases : bases.map(GeneticCode.complement)
        return positions.indices.compactMap { index in
            guard let counts = alleles.counts(at: positions[index] - 1),
                  let own = AlleleCounts.bases.firstIndex(of: bases[index] & 0xDF) else { return nil }
            let total = counts.reduce(0, +)
            guard total > 0, let other = (0..<4).filter({ $0 != own }).max(by: { counts[$0] < counts[$1] }),
                  counts[other] >= Self.codonReads, Double(counts[other]) / Double(total) >= Self.codonShare else { return nil }
            var changed = coding
            let base = AlleleCounts.bases[other]
            changed[index] = forward ? base : GeneticCode.complement(base)
            return (changed, counts[other], total)
        }
    }
}

struct SequenceRepresentable: NSViewRepresentable {
    let locus: Locus
    var onPan: ((Int) -> Void)?
    let bases: [UInt8]?
    var note = ""
    var isReverseStrand = false
    var markers: [Int] = []
    func makeNSView(context: Context) -> SequenceView {
        let view = SequenceView()
        view.clipsToBounds = true
        return view
    }
    func updateNSView(_ view: SequenceView, context: Context) {
        view.locus = locus
        view.bases = bases
        view.note = note
        view.isReverseStrand = isReverseStrand
        view.markers = markers
        view.panning.onPan = onPan
    }
}

/// Scrollable, because a locus can overlap many genes and transcripts.
struct GeneTrackRepresentable: NSViewRepresentable {
    let locus: Locus
    let transcripts: [(gene: Gene, transcript: Transcript?)]
    var markers: [Int] = []
    var onPan: ((Int) -> Void)?
    var build = 38
    var referenceBases: (([Int]) -> [UInt8]?)?
    /// Changes as a remote reference's bases for codons land.
    var basesLanded = 0
    var reference: ReadReference?
    var alleles: AlleleCounts?
    var onShowGene: ((Gene) -> Void)?
    var onPinEnds: ((Gene) -> Void)?
    var onPinMarker: ((Int) -> Void)?
    var onRemoveMarker: ((Int) -> Void)?
    var expandsVdj: Bool?
    var onExpandVdj: ((Bool) -> Void)?

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = TrackScrollView()
        let track = GeneTrackView()
        track.autoresizingMask = [.width]
        scroll.documentView = track
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.background
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let track = scroll.documentView as? GeneTrackView else { return }
        track.setFrameSize(NSSize(width: scroll.contentSize.width, height: track.frame.height))
        track.locus = locus
        track.transcripts = transcripts
        track.markers = markers
        track.panning.onPan = onPan
        track.build = build
        track.referenceBases = referenceBases
        track.basesLanded = basesLanded
        track.reference = reference
        track.alleles = alleles
        track.onShowGene = onShowGene
        track.onPinEnds = onPinEnds
        track.onPinMarker = onPinMarker
        track.onRemoveMarker = onRemoveMarker
        track.expandsVdj = expandsVdj
        track.onExpandVdj = onExpandVdj
    }
}

/// Variants from a VCF, drawn as points for small events and spans for the
/// rest, each in a lane of its own where it would overlap another: a large
/// event and the small ones inside it all show, rather than one over another.
final class VariantTrackView: NSView {
    var locus = Locus(contig: "chr1", start: 0, end: 1000) { didSet { needsDisplay = true } }
    var variants: [Variant] = [] { didSet { needsDisplay = true } }
    /// The variant clicked, outlined so its card's subject is plain.
    var selected: Variant? { didSet { if selected != oldValue { needsDisplay = true } } }
    var onSelect: ((Variant) -> Void)?
    /// What Open on its card does for a structural one.
    var onOpen: ((Variant) -> Void)?
    var onShowInPanel: ((Variant) -> Void)?
    var markers: [Int] = [] { didSet { if markers != oldValue { needsDisplay = true } } }
    var onPinMarker: ((Int) -> Void)?
    var onRemoveMarker: ((Int) -> Void)?
    private var card: NSPopover?

    /// A variant's own menu: what its card offers, without the card first;
    /// then a line, as on every track. The track had no menu at all.
    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let variant = variant(at: point) {
            if variant.structural != nil {
                if let onOpen {
                    menu.addItem(ActionItem("Open", tip: "See both ends: in one view when they are near, else across the split") {
                        onOpen(variant)
                    })
                }
                if let onShowInPanel { menu.addItem(ActionItem("Show in SVs") { onShowInPanel(variant) }) }
            }
            menu.addItem(ActionItem("Copy the Variant") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(VariantCard.summary(variant), forType: .string)
            })
            menu.addItem(.separator())
        }
        if let line = lineItem(at: point.x, on: locus, markers: markers, pin: onPinMarker, remove: onRemoveMarker) {
            menu.addItem(line)
        }
        return menu.items.isEmpty ? nil : menu
    }

    /// A lane's height with room for a label, and the least it may shrink to
    /// so every lane fits before any is shared.
    private static var laneHeight: CGFloat { 13 * Theme.uiScale }
    private static let thinnestLane: CGFloat = 5
    /// Where each variant was drawn, for a click to find.
    private(set) var drawn: [(index: Int, rect: NSRect)] = []
    func variant(at point: NSPoint) -> Variant? {
        // The last drawn is on top where lanes are shared.
        drawn.last { $0.rect.contains(point) }.map { variants[$0.index] }
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        defer { drawMarkers(markers, on: locus) }
        Theme.background.setFill()
        bounds.fill()
        drawn = []

        guard !variants.isEmpty else {
            let text = "No variants here" as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: Fonts.system(10), .foregroundColor: Theme.dimText]
            let size = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: 6),
                      withAttributes: attributes)
            return
        }

        let scale = Scale(locus: locus, in: self)
        let font = Fonts.system(8, .bold)
        func extent(_ variant: Variant) -> (x0: CGFloat, x1: CGFloat) {
            let x0 = scale.x(variant.firstBase)
            return variant.kind.isInterval ? (x0, max(scale.x(variant.end), x0 + 2)) : (x0 - 2, x0 + 3)
        }
        // Each label measured once: most of a chromosome's calls share a few.
        var widths: [String: CGFloat] = [:]
        func width(_ label: String) -> CGFloat {
            if let width = widths[label] { return width }
            let width = (label as NSString).size(withAttributes: [.font: font]).width
            widths[label] = width
            return width
        }

        // Lanes taken first, then their height: as tall as a label wants when
        // they all fit, thinner when they do not, and shared only past that,
        // so one lane more than fit at their thinnest is as many as matter.
        // A breakend's lane is kept free past the label beside it; the last,
        // which takes all the rest, never is.
        let room = bounds.height - 4
        let most = max(1, Int(room / Self.thinnestLane)) + 1
        var free: [CGFloat] = []
        let lanes = variants.map { variant -> Int in
            let (x0, mark) = extent(variant)
            let lane = free.firstIndex { $0 < x0 - 2 } ?? min(free.count, most - 1)
            let x1 = lane == most - 1 ? .infinity : variant.kind.isInterval ? mark : mark + 3 + width(variant.label)
            if lane == free.count { free.append(x1) } else { free[lane] = x1 }
            return lane
        }
        let height = min(Self.laneHeight, max(Self.thinnestLane, room / CGFloat(max(1, free.count))))
        let fitting = max(1, Int(room / height))

        // A mark wholly under later ones is left out: a chromosome's few
        // hundred thousand calls land on a few thousand pixels. Last first,
        // `hidden` is the stretch of each lane the marks after it fill.
        func isSelected(_ variant: Variant) -> Bool { selected.map { $0.start == variant.start && $0 == variant } ?? false }
        var hidden = [(from: CGFloat, to: CGFloat)](repeating: (0, 0), count: fitting)
        var shown: [(index: Int, y: CGFloat, rect: NSRect)] = []
        for index in variants.indices.reversed() {
            let lane = min(lanes[index], fitting - 1)
            let (x0, x1) = extent(variants[index])
            let y = 2 + CGFloat(lane) * height
            let rect = scale.pixelRect(from: x0, to: x1, y: y, height: height - 2)
            let (from, to) = hidden[lane]
            if rect.minX >= from, rect.maxX <= to, !isSelected(variants[index]) { continue }
            shown.append((index, y, rect))
            guard variants[index].isPass else { continue }
            hidden[lane] = rect.minX <= to && rect.maxX >= from ? (min(from, rect.minX), max(to, rect.maxX)) : (rect.minX, rect.maxX)
        }

        for (index, y, rect) in shown.reversed() {
            let variant = variants[index]
            let colour = Theme.variant(variant.kind)
            if variant.isPass {
                colour.setFill()
                rect.fill()
            } else {
                colour.withAlphaComponent(0.35).setFill()
                rect.fill()
                colour.setStroke()
                NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5)).stroke()
            }
            if isSelected(variant) {
                Theme.selection.setStroke()
                let ring = NSBezierPath(rect: rect.insetBy(dx: -1.5, dy: -1.5))
                ring.lineWidth = 1.5
                ring.stroke()
            }
            // A label inside a span with room for it; a breakend's beside it.
            if height >= 10 {
                let label = variant.kind.isInterval ? variant.kind.rawValue : variant.label
                if variant.kind.isInterval, rect.width > width(label) + 6 {
                    (label as NSString).draw(at: NSPoint(x: max(rect.minX, 0) + 3, y: y),
                                             withAttributes: [.font: font, .foregroundColor: Theme.background])
                } else if !variant.kind.isInterval {
                    (label as NSString).draw(at: NSPoint(x: rect.maxX + 3, y: y),
                                             withAttributes: [.font: font, .foregroundColor: colour])
                }
            }
            drawn.append((index, rect.insetBy(dx: -3, dy: -1)))
        }
    }

    let panning = DragPan()
    override func mouseDown(with event: NSEvent) { panning.press(at: convert(event.locationInWindow, from: nil)) }
    override func mouseDragged(with event: NSEvent) {
        panning.drag(to: convert(event.locationInWindow, from: nil), locus: locus, in: self)
    }
    override func scrollWheel(with event: NSEvent) {
        if !panning.scroll(event, locus: locus, in: self) { super.scrollWheel(with: event) }
    }
    /// A click selects a variant and says what it is in a card beside it,
    /// moving nothing: a structural one opens, the view jumping or splitting
    /// to its ends, only on Open.
    override func mouseUp(with event: NSEvent) {
        guard panning.release() else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard let variant = variant(at: point) else { return }
        card?.close()
        onSelect?(variant)
        let shown = NSPopover()
        shown.behavior = .transient
        let host = NSHostingController(rootView: VariantCard(
            variant: variant,
            open: { [weak self] in
                self?.card?.close()
                self?.onOpen?(variant)
            },
            showInPanel: { [weak self] in
                self?.card?.close()
                self?.onShowInPanel?(variant)
            }))
        host.sizingOptions = .preferredContentSize
        shown.contentViewController = host
        // Above the click: the variants sit near the foot of the window.
        shown.show(relativeTo: NSRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2), of: self, preferredEdge: .minY)
        card = shown
    }
}

struct VariantTrackRepresentable: NSViewRepresentable {
    let locus: Locus
    let variants: [Variant]
    let onSelect: (Variant) -> Void
    var selected: Variant?
    var onOpen: ((Variant) -> Void)?
    var onShowInPanel: ((Variant) -> Void)?
    var markers: [Int] = []
    var onPan: ((Int) -> Void)?
    var onPinMarker: ((Int) -> Void)?
    var onRemoveMarker: ((Int) -> Void)?

    func makeNSView(context: Context) -> VariantTrackView {
        let view = VariantTrackView()
        // A span begun off to the left is drawn from a negative x, which
        // otherwise lands over the track names beside it.
        view.clipsToBounds = true
        return view
    }
    func updateNSView(_ view: VariantTrackView, context: Context) {
        view.locus = locus
        view.variants = variants
        view.onSelect = onSelect
        view.selected = selected
        view.onOpen = onOpen
        view.onShowInPanel = onShowInPanel
        view.markers = markers
        view.panning.onPan = onPan
        view.onPinMarker = onPinMarker
        view.onRemoveMarker = onRemoveMarker
    }
}

extension SequenceView: LocusTrack {
    var trackLocus: Locus? { locus }
}

extension GeneTrackView: LocusTrack {
    var trackLocus: Locus? { locus }
}
