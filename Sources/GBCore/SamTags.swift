/// Another place a read aligns, as its SA or XA tag writes it.
public struct TagPlacement: Sendable, Equatable {
    public let contig: String
    /// 1-based, as the tags write it.
    public let position: Int
    public let isReverse: Bool
    public let cigar: String
    /// Only SA carries one.
    public let mappingQuality: Int?
    public let editDistance: Int?
    /// The entry as written, which is unique within its tag.
    public let entry: String
}

extension TagPlacement {
    /// Where it lies, as chr:position.
    @MainActor public var place: String { place(from: Coordinates.base) }

    public func place(from base: CoordinateBase) -> String { base.place(contig, position) }
}

/// The grammar of the SA and XA tags, in one place for the inspector and the
/// realigner alike.
enum SamTags {
    /// bwa's XA, `chr,±pos,CIGAR,NM;` repeated: the other places the read fits.
    static func alternatives(_ tag: String) -> [TagPlacement] {
        entries(tag).compactMap { entry, parts in
            guard parts.count >= 4, let signed = Int(parts[1]) else { return nil }
            return TagPlacement(contig: parts[0], position: abs(signed),
                                isReverse: parts[1].hasPrefix("-"), cigar: parts[2],
                                mappingQuality: nil, editDistance: Int(parts[3]), entry: entry)
        }
    }

    /// SA, `rname,pos,strand,CIGAR,mapQ,NM;` repeated: the parts of a split read
    /// that aligned elsewhere.
    static func splits(_ tag: String) -> [TagPlacement] {
        entries(tag).compactMap { entry, parts in
            guard parts.count >= 5, let position = Int(parts[1]) else { return nil }
            return TagPlacement(contig: parts[0], position: position, isReverse: parts[2] == "-",
                                cigar: parts[3], mappingQuality: Int(parts[4]),
                                editDistance: parts.count > 5 ? Int(parts[5]) : nil, entry: entry)
        }
    }

    private static func entries(_ tag: String) -> [(String, [String])] {
        tag.split(separator: ";").map { entry in
            (String(entry), entry.split(separator: ",", omittingEmptySubsequences: false).map(String.init))
        }
    }
}
