import Foundation
import Testing
@testable import GBCore

/// A shared server asks Google's storage API with the person's token rather
/// than gcloud: a 400 saying requester pays means the bucket bills its
/// readers, and any other answer, a token refused too, that it does not.
@Test func theStorageAPISaysWhetherABucketBillsItsReaders() {
    let unbilled = #"{"error":{"code":400,"message":"Bucket is a requester pays bucket but no user project provided."}}"#
    #expect(CloudStorage.billsReaders(status: 400, body: Data(unbilled.utf8)))
    #expect(!CloudStorage.billsReaders(status: 200, body: Data(#"{"name":"bucket"}"#.utf8)))
    #expect(!CloudStorage.billsReaders(status: 403, body: Data(#"{"error":{"code":403,"message":"No storage.buckets.get access"}}"#.utf8)))
    #expect(!CloudStorage.billsReaders(status: 400, body: Data(#"{"error":{"code":400,"message":"Invalid bucket name"}}"#.utf8)))
}
