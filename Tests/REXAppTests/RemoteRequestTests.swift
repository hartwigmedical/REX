import Foundation
import Testing
@testable import REXApp

@Test func theSuggestedIndexIsTheOneBesideTheFileByItsKind() {
    #expect(RemoteRequest(url: "https://host/run/sample.bam").suggestedIndex == "https://host/run/sample.bam.bai")
    #expect(RemoteRequest(url: "https://host/run/sample.cram").suggestedIndex == "https://host/run/sample.cram.crai")
    #expect(RemoteRequest(url: "https://host/run/SAMPLE.CRAM").suggestedIndex == "https://host/run/SAMPLE.CRAM.crai")
    #expect(RemoteRequest(url: "gs://bucket/run/sample.cram").suggestedIndex == "gs://bucket/run/sample.cram.crai")
    #expect(RemoteRequest(url: "gs://bucket/run/sample.bam").suggestedIndex == "gs://bucket/run/sample.bam.bai")
    // Before a query that signs nothing, which the index needs as much.
    #expect(RemoteRequest(url: "https://host/run/sample.cram?alt=media").suggestedIndex
            == "https://host/run/sample.cram.crai?alt=media")
    #expect(RemoteRequest(url: "").suggestedIndex == "")
}

@Test func aSignedUrlSuggestsNoIndexRatherThanOneWithoutItsSignature() {
    // The person's own CRAM: its address cut at the query, with .crai added,
    // was refused, since the signature belongs to the CRAM alone.
    let signed = [
        "https://storage.googleapis.com/bucket/run/sample.cram?X-Goog-Algorithm=GOOG4-RSA-SHA256&X-Goog-Signature=0f1e",
        "https://bucket.s3.amazonaws.com/run/sample.bam?X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Signature=0f1e",
        "https://storage.googleapis.com/bucket/run/sample.cram?GoogleAccessId=a&Expires=1&Signature=0f1e",
    ]
    for url in signed {
        let request = RemoteRequest(url: url)
        #expect(request.isSigned)
        #expect(request.suggestedIndex == "")
    }
    #expect(!RemoteRequest(url: "https://host/run/sample.cram?alt=media").isSigned)
    #expect(!RemoteRequest(url: "gs://bucket/run/sample.cram").isSigned)
}
