import Testing
import GBCore
@testable import REXApp

/// The zoom slider's track: the whole chromosome at the left, 40 bp at the
/// right, each tenfold the same distance along.
struct ZoomScaleTests {
    private let chr1 = ZoomScale(widest: 248_956_422)

    @Test func theEndsAreTheWholeChromosomeAndTheNarrowestView() {
        #expect(chr1.position(of: 248_956_422) == 0)
        #expect(chr1.position(of: 40) == 1)
        #expect(chr1.width(at: 0) == 248_956_422)
        #expect(chr1.width(at: 1) == 40)
        #expect(chr1.position(of: 1_000_000_000) == 0)
        #expect(chr1.position(of: 10) == 1)
    }

    @Test func aWidthComesBackAsItWent() {
        for width in [40, 100, 1_000, 12_345, 150_000, 2_000_000, 248_956_422] {
            let back = chr1.width(at: chr1.position(of: width))
            #expect(abs(back - width) <= max(1, width / 1_000), "\(width) came back \(back)")
        }
    }

    @Test func eachTenfoldIsTheSameDistanceAlong() throws {
        let marks = chr1.tenfolds
        #expect(marks.count == 7)
        let gaps = zip(marks.dropFirst(), marks).map { $0 - $1 }
        let first = try #require(gaps.first)
        #expect(first < 0, "narrower is further right")
        #expect(gaps.allSatisfy { abs($0 - first) < 1e-9 })
    }

    @Test func readsShowRightOfTheirLimit() {
        #expect(chr1.readsFrom == chr1.position(of: BrowserModel.readSpanLimit))
        #expect(chr1.position(of: 100_000) > chr1.readsFrom)
        #expect(chr1.position(of: 200_000) < chr1.readsFrom)
    }

    /// chrM, narrower than the reads' limit: reads show all along it.
    @Test func aContigNarrowerThanTheLimitShowsReadsAllAlong() {
        let chrM = ZoomScale(widest: 16_569)
        #expect(chrM.readsFrom == 0)
        #expect(chrM.width(at: 0) == 16_569)
    }

    /// The slider taken to the whole of a 172 kb contig from a view at 73 kb
    /// gave 92% of it: zoomed out about its centre, the view would have
    /// started before the contig, and was cut there rather than moved along.
    /// Each drag after came only part of the rest of the way.
    @Test func theWholeContigComesWhereverTheViewWas() {
        let view = Locus(contig: "virus", start: 68_990, end: 77_206)
        let whole = view.zoomed(toLength: 172_764)
        #expect(whole.start == 0)
        #expect(whole.length == 172_764)
        for length in [41, 977, 8_216, 99_999] {
            for start in [0, 1_000, 60_000] {
                let from = Locus(contig: "virus", start: start, end: start + length)
                #expect(from.zoomed(toLength: 172_764).length == 172_764, "from \(length) bp at \(start)")
                #expect(from.zoomed(toLength: 172_764, around: start + length / 3).length == 172_764)
            }
        }
        // Zoomed out twice over near the start, it is twice as wide.
        #expect(Locus(contig: "virus", start: 100, end: 1_100).zoomed(by: 2).length == 2_000)
    }

    /// The track's last point at the wide end spans 5% of a 172 kb contig, so
    /// a drag let go a point short of the end, the knob looking there, stopped
    /// at 95% of it: the last points of the track hold the ends.
    @Test func theEndsHoldTheLastPointsOfTheTrack() {
        let run = 148.0, snap = 3 / run
        let contig = ZoomScale(widest: 172_764)
        #expect(contig.width(at: 1 / run) < 172_764 * 96 / 100, "a point short, unheld")
        #expect(contig.width(at: ZoomScale.held(1 / run, snap: snap)) == 172_764)
        #expect(contig.width(at: ZoomScale.held(1 - 1 / run, snap: snap)) == 40)
        #expect(ZoomScale.held(-0.3, snap: snap) == 0)
        #expect(ZoomScale.held(1.4, snap: snap) == 1)
        // Past the held points every width is still there to drag to.
        let near = ZoomScale.held(4 / run, snap: snap)
        #expect(near == 4 / run)
        #expect(contig.width(at: near) < 172_764)
    }

    /// The knob says the width in three figures at most.
    @Test func theKnobSaysTheWidthShort() {
        #expect(ZoomScale.label(40) == "40 bp")
        #expect(ZoomScale.label(999) == "999 bp")
        #expect(ZoomScale.label(2_000) == "2 kb")
        #expect(ZoomScale.label(12_480) == "12.5 kb")
        #expect(ZoomScale.label(150_000) == "150 kb")
        #expect(ZoomScale.label(999_700) == "1 Mb")
        #expect(ZoomScale.label(1_254_000) == "1.25 Mb")
        #expect(ZoomScale.label(248_956_422) == "249 Mb")
    }
}
