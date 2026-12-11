import Testing
@testable import REXApp

/// The copy button beside a BAM's name in the track names copies where it
/// is: its bucket path, its path on the Mac, or its URL without the
/// signature, which is a credential.
@MainActor
struct CopyPathTests {
    @Test func aBucketBAMCopiesItsBucketPath() {
        let path = "gs://some-bucket/run/CLAUDETESTSAMPLE1.bam"
        #expect(BamSource.location(of: path) == path)
        #expect(TrackGutter.copyHelp(for: path) == "Copy the BAM's bucket path")
    }

    @Test func aLocalBAMCopiesItsPathOnTheMac() {
        let path = "/Users/someone/data/CLAUDETESTSAMPLE1.bam"
        #expect(BamSource.location(of: path) == path)
        #expect(TrackGutter.copyHelp(for: path) == "Copy the BAM's path on this Mac")
    }

    @Test func aSignedURLCopiesWithoutItsSignature() {
        let signed = "https://storage.googleapis.com/some-bucket/CLAUDETESTSAMPLE1.bam"
            + "?X-Goog-Algorithm=GOOG4-RSA-SHA256&X-Goog-Signature=abc123"
        #expect(BamSource.location(of: signed) == "https://storage.googleapis.com/some-bucket/CLAUDETESTSAMPLE1.bam")
        #expect(TrackGutter.copyHelp(for: BamSource.location(of: signed)).hasPrefix("Copy the BAM's URL"))
    }
}
