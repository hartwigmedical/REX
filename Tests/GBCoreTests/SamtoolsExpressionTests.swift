import Testing
import CHTSlib
@testable import GBCore

/// Bases of a pattern after `prefix`, `count` in all.
private func bases(_ count: Int, after prefix: String = "") -> String {
    let pattern = Array("ACGTTGCA")
    return prefix + String((0..<(count - prefix.count)).map { pattern[$0 % pattern.count] })
}

/// Phred 40 throughout, but for `low` bases of Phred 2 at the end.
private func qualities(_ count: Int, low: Int = 0) -> String {
    String(repeating: "I", count: count - low) + String(repeating: "#", count: low)
}

/// A record of each kind an expression tells apart: a proper pair, a
/// duplicate with an insertion, a pair across contigs, a mate unmapped and
/// the unmapped mate, a spliced read with a float and an array tag, a hard
/// clipped supplementary without qualities, a secondary without bases, a QC
/// failure clipped both ends, a lone reverse read and one placed nowhere,
/// in two read groups of their own libraries.
private let records = [
    "pairA\t99\tchr1\t101\t60\t50M\t=\t251\t200\t\(bases(50, after: "CCCA"))\t\(qualities(50))\tNM:i:0\tRG:Z:a\tAS:i:50\tBC:Z:007",
    "dup\t1123\tchr1\t121\t20\t30M5I15M\t=\t300\t229\t\(bases(50))\t\(qualities(50, low: 10))\tNM:i:6\tRG:Z:b\tAS:i:30\tBC:Z:7",
    "away\t97\tchr1\t131\t60\t25M2D25M\tchr2\t100\t0\t\(bases(50))\t\(qualities(50))\tNM:i:3\tRG:Z:b\taD:i:3\tUT:Z:DUAL\tZE:Z:",
    "munmap\t73\tchr1\t141\t0\t50M\t=\t141\t0\t\(bases(50))\t\(qualities(50, low: 50))\tXS:i:0",
    "munmap\t133\tchr1\t141\t0\t*\t=\t141\t0\t\(bases(50))\t\(qualities(50))",
    "spliced\t0\tchr1\t161\t255\t20M300N30M\t*\t0\t0\t\(bases(50, after: "CCCA"))\t\(qualities(50))\tNM:i:1\tXF:f:1.5\tZB:B:c,1,2,3",
    "hard\t2048\tchr1\t181\t30\t5H20M\t*\t0\t0\t\(bases(20))\t*\tNM:i:0\tRG:Z:a",
    "secondary\t256\tchr1\t191\t0\t50M\t*\t0\t0\t*\t*\tNM:i:1",
    "qcfail\t512\tchr1\t201\t60\t3S44M3S\t*\t0\t0\t\(bases(50))\t\(qualities(50, low: 3))\tMD:Z:44\tXA:A:x",
    "pairA\t147\tchr1\t251\t60\t10S40M\t=\t101\t-200\t\(bases(50))\t\(qualities(50))\tNM:i:2\tRG:Z:a\tSA:Z:chr2,500,+,10M40S,30,0;",
    "away\t145\tchr2\t100\t60\t50M\tchr1\t131\t0\t\(bases(50))\t\(qualities(50))\tNM:i:0\tRG:Z:b",
    "lonely\t16\tchr2\t401\t45\t50M\t*\t0\t0\t\(bases(50))\t\(qualities(50))\tNM:i:0",
    "nowhere\t4\t*\t0\t0\t*\t*\t0\t0\t\(bases(30))\t\(qualities(30))",
]

/// Expressions in samtools' words, every field, operator and function. Left
/// out: a B array tag and min of a number, which htslib cannot evaluate and
/// REX answers, and tid, which samtools has no word for.
private let expressions = [
    "mapq >= 30", "mapq == 0", "flag & 0x400", "flag.dup", "flag.dup == 1024", "flag.dup == 1",
    "!flag.dup && mapq > 20", "flag.paired && !flag.proper_pair", "flag.unmap", "flag.munmap", "flag.reverse",
    "flag.mreverse", "flag.read1", "flag.read2", "flag.secondary", "flag.qcfail", "flag.supplementary",
    "flag & 0x900", "flag == 99",
    "pos > 150", "endpos >= 200", "endpos - pos + 1 == rlen", "pnext == 251", "mpos > 0", "pnext == 0",
    "tlen > 0", "tlen < 0", "tlen == 0", "tlen >= -300 && tlen <= 300",
    "refid == 0", "refid == -1", "mrefid == 1", "mrefid == -1",
    "rname == \"chr2\"", "rname == \"*\"", "rnext == \"chr2\"", "rnext == \"*\"", "rnext == rname",
    "mrname != rname", "exists(rnext)",
    "qlen == 50", "qlen == 0", "rlen > 50", "rlen == 0", "sclen > 0", "hclen > 0", "ncigar > 1", "ncigar == 0",
    "qname == \"dup\"", "qname =~ \"^pair\"", "qname !~ \"a\"", "length(qname) > 5", "qname > \"m\"",
    "seq =~ \"^CCCA\"", "seq !~ \"GG\"", "length(seq) == 50", "length(seq) == qlen", "seq == \"\"", "exists(seq)",
    "avg(qual) > 30", "min(qual) < 10", "max(qual) >= 40", "length(qual) > 0", "exists(qual)", "max(qual) == 255",
    "library == \"libA\"", "library != \"libA\"", "exists(library)",
    "[NM]", "exists([NM])", "[NM] > 2", "[NM] == 0", "![NM]", "[NM] != 0", "!([NM] > 2)", "[NM] + 1 > 2",
    "default([NM], 9) == 9", "[RG] == \"b\"", "[aD] >= 3", "[UT] == \"DUAL\"", "[XF] > 1", "[XA] == \"x\"",
    "[SA] =~ \"chr2\"", "[XS]", "[XS] == 0", "[MD] == \"44\"",
    "!mapq > 20", "mapq > 20 == 1", "1 + 2 * 3 == 7", "10 / 4 == 2.5", "7 % 4 == 3", "~0 == -1",
    "0x10 | 0x1 == 17", "6 ^ 3 == 5", "-mapq < -50", "1e2 == 100",
    "sqrt(mapq) > 7", "log(mapq) > 3", "exp(1) > 2.7", "pow(2, 10) == 1024",
    "\"a\" < \"b\"", "rname < \"chr2\"",
    "(mapq > 30 || flag.dup) && !flag.secondary", "sclen > 0 || exists([SA]) || !flag.proper_pair",
    // A tag's text is no number, whatever it looks like.
    "[BC] =~ \"^00\"", "[BC] == \"7\"", "[BC] == 7", "[BC] != 7", "[BC] > 5", "(rname > 5) == 0", "[MD] == 44",
    "\"7\" == 7", "7 == \"7\"", "7 != \"7\"",
    // Text is true, empty too, and a tag the read lacks is not.
    "[ZE]", "exists([ZE])", "[ZE] == \"\"", "library", "!library", "seq", "!rname", "length([SA]) == 0", "avg([SA]) == 0",
    "avg(qual) < 30", "sqrt([AS]) < 6", "log([AS]) < 0", "exp([AS]) == 1",
    // && and || are taken as they come, and the rest of a chain first.
    "flag.dup || mapq > 50 && flag.unmap", "mapq > 50 && flag.paired || flag.dup && flag.unmap",
    "3 > 2 > 1", "1 == 2 == 0", "mapq != 60 == 0",
    "[AS] / [NM] > 10", "-mapq / 0 < 0", "0 / 0 == 0", "!(0 / 0)",
    "cigar == \"50M\"", "cigar =~ \"[0-9]N\"", "cigar == \"*\"", "length(cigar) > 4",
]

/// Every expression asked of every record by htslib's own filter, as
/// samtools view -e asks it, and by Filter's Where: the answers agree.
@Test func whereAnswersAsSamtoolsDoes() throws {
    try withBam(records, contigs: ["chr1", "chr2"], header: ["@RG\tID:a\tLB:libA", "@RG\tID:b\tLB:libB"]) { bam in
        let reader = try BamReader(path: bam, engine: .htslib)
        var disagreements: [String] = []
        for expression in expressions {
            var filter = ReadRules.Filter()
            filter.onlyExpression = expression
            guard let checks = RecordChecks(filter, header: reader.expressionHeader) else {
                disagreements.append("\(expression): REX cannot read it")
                continue
            }
            guard let samtools = hts_filter_init(expression) else {
                disagreements.append("\(expression): htslib cannot read it")
                continue
            }
            defer { hts_filter_free(samtools) }
            try reader.forEachRecord { record in
                let theirs = sam_passes_filter(reader.headerPointer, record, samtools)
                let ours = checks.passes(record)
                if theirs < 0 {
                    disagreements.append("\(expression): htslib failed on \(record.queryName)")
                } else if (theirs > 0) != ours {
                    disagreements.append("\(expression) on \(record.queryName) \(record.flag): "
                                         + "samtools \(theirs > 0), REX \(ours)")
                }
                return true
            }
        }
        #expect(disagreements.isEmpty, "\(disagreements.joined(separator: "\n"))")
    }
}

/// A colour rule picks the reads Where keeps, from every field a window
/// holds, under either engine: all but the read's name, which a window keeps
/// only as a hash.
@Test func colourRulesPickWhatWhereKeeps() throws {
    try withBam(records, contigs: ["chr1", "chr2"], header: ["@RG\tID:a\tLB:libA", "@RG\tID:b\tLB:libB"]) { bam in
        var disagreements: [String] = []
        for engine in [ReadEngine.htslib, .native] {
            let reader = try BamReader(path: bam, engine: engine)
            let locus = Locus(contig: "chr1", start: 0, end: 1_000)
            func reads(_ window: AlignmentWindow, _ picked: (Int) -> Bool) -> [String] {
                (0..<window.count).filter(picked).map { "\(window.start[$0]) \(window.flag[$0])" }.sorted()
            }
            for expression in expressions where !expression.contains("qname") {
                var filtered = ReadRules()
                filtered.filter.onlyExpression = expression
                let kept = try AlignmentWindow.fetch(reader: reader, locus: locus, rules: filtered, cacheWindow: false)
                var rule = ReadRules.TagRule()
                rule.whenExpression = expression
                var coloured = ReadRules()
                coloured.tagRules = [rule]
                let all = try AlignmentWindow.fetch(reader: reader, locus: locus, rules: coloured, cacheWindow: false)
                let byWhere = reads(kept) { _ in true }, byColour = reads(all) { all.ruleMatch[$0] >= 0 }
                if byWhere != byColour {
                    disagreements.append("\(engine) \(expression): Where \(byWhere), colour \(byColour)")
                }
            }
        }
        #expect(disagreements.isEmpty, "\(disagreements.joined(separator: "\n"))")
    }
}

/// Every bare word the help lists is one the engine reads, and every samtools
/// field it reads is listed but for mrname and mpos, rnext's and pnext's
/// other names.
@Test func theHelpListsTheWordsTheEngineReads() {
    let words = Expression.help.flatMap(\.terms).flatMap { $0.words.components(separatedBy: "  ") }
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { $0.first?.isLetter == true && !$0.contains("(") }
    for word in words {
        #expect(Expression.fieldNames.contains(word) || Expression.functions.contains(word), "\(word) is not read")
    }
    for field in Expression.samtoolsFields where !["mrname", "mpos"].contains(field) {
        #expect(words.contains(field), "\(field) is not in the help")
    }
}

/// The tags of the reads in view, each with its type and the values seen.
@Test func theTagsInViewAreListedWithTheValuesSeen() throws {
    try withBam(records, contigs: ["chr1", "chr2"], header: ["@RG\tID:a\tLB:libA", "@RG\tID:b\tLB:libB"]) { bam in
        let found = try TagSummary.survey(reader: BamReader(path: bam), locus: Locus(contig: "chr1", start: 0, end: 1_000))
        let byTag = Dictionary(uniqueKeysWithValues: found.tags.map { ($0.tag, $0) })
        #expect(found.reads == 10)
        #expect(found.tags.first?.tag == "NM")
        #expect(byTag["NM"]?.holds == "a number, 0 to 6")
        #expect(byTag["NM"]?.reads == 7)
        #expect(byTag["RG"]?.holds == "text: \"a\", \"b\"")
        #expect(byTag["UT"]?.holds == "text: \"DUAL\"")
        #expect(byTag["aD"]?.holds == "a number, 3")
        #expect(byTag["XF"]?.holds == "a number, 1.5")
        #expect(byTag["XA"]?.holds == "text: \"x\"")
        #expect(byTag["ZB"]?.holds == "an array, which an expression cannot read")
    }
}

@Test func aTagsHugeNumberIsListedAsItIs() throws {
    let record = "r1\t0\tchr1\t101\t60\t10M\t*\t0\t0\t\(String(repeating: "A", count: 10))\t*\tXF:f:1e30"
    try withBam([record], contigs: ["chr1"]) { bam in
        let found = try TagSummary.survey(reader: BamReader(path: bam), locus: Locus(contig: "chr1", start: 0, end: 1_000))
        #expect(found.tags.first?.holds == "a number, 1e+30")
    }
}
