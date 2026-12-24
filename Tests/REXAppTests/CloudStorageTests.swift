import Foundation
import Testing
import GBCore
@testable import REXApp

private func withCloudTools(_ body: (URL) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try body(folder)
}

@discardableResult
private func program(_ relative: String, under folder: URL, body: String = "exit 0\n") throws -> URL {
    let url = folder.appendingPathComponent(relative)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(("#!/bin/sh\n" + body).utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    return url
}

@Test func findsUserSdkInstallsWithAFinderPath() throws {
    for location in ["google-cloud-sdk", "Programs/google-cloud-sdk", "Applications/google-cloud-sdk"] {
        try withCloudTools { home in
            let executable = try program(location + "/bin/gcloud", under: home)
            #expect(CloudStorage.findGcloud(environment: ["PATH": "/usr/bin:/bin"], home: home.path) == executable)
        }
    }
}

@Test func gcloudUsesTheChosenExecutableBeforePathAndSdkInstalls() throws {
    try withCloudTools { home in
        let inherited = try program("custom tools/gcloud", under: home)
        let chosen = try program("chosen sdk/bin/gcloud", under: home)
        _ = try program("Programs/google-cloud-sdk/bin/gcloud", under: home)
        let environment = ["PATH": inherited.deletingLastPathComponent().path]
        #expect(CloudStorage.findGcloud(environment: environment, home: home.path) == inherited)
        #expect(CloudStorage.findGcloud(chosen: chosen.path, environment: environment, home: home.path) == chosen)
        // A folder named gcloud is not an executable, even if searchable.
        let directory = home.appendingPathComponent("directory/gcloud")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #expect(CloudStorage.findGcloud(chosen: directory.path, environment: environment, home: home.path) == inherited)
    }
}

@Test func gcloudDiscoverySeesAnInstallMadeAfterTheFirstAttempt() throws {
    try withCloudTools { home in
        let executable = home.appendingPathComponent("new tools/gcloud")
        let environment = ["PATH": executable.deletingLastPathComponent().path]
        #expect(CloudStorage.findGcloud(environment: environment, home: home.path) != executable)
        try program("new tools/gcloud", under: home)
        #expect(CloudStorage.findGcloud(environment: environment, home: home.path) == executable)
    }
}

@Test func gcloudKeepsCustomPythonAndCloudSettingsWhenItRuns() throws {
    try withCloudTools { home in
        let executable = try program("Programs/google-cloud-sdk/bin/gcloud", under: home,
                                     body: "exec rex-test-python \"$@\"\n")
        let python = try program("custom python/rex-test-python", under: home,
                                body: "printf '%s\\n' \"$1\"\n")
        let base = ["PATH": python.deletingLastPathComponent().path,
                    "CLOUDSDK_PYTHON": python.path,
                    "CLOUDSDK_CONFIG": home.appendingPathComponent("cloud config").path]
        let environment = CloudStorage.gcloudEnvironment(for: executable, base: base)
        #expect(environment["CLOUDSDK_PYTHON"] == base["CLOUDSDK_PYTHON"])
        #expect(environment["CLOUDSDK_CONFIG"] == base["CLOUDSDK_CONFIG"])
        #expect(environment["CLOUDSDK_CORE_DISABLE_PROMPTS"] == "1")
        let paths = try #require(environment["PATH"]).split(separator: ":").map(String.init)
        #expect(paths.contains(python.deletingLastPathComponent().path))
        #expect(paths.contains("/opt/homebrew/bin"))
        #expect(paths.first == executable.deletingLastPathComponent().path)
        let output = try Subprocess.run(executable, arguments: ["version"], environment: environment, timeout: 5)
        #expect(output.status == 0)
        #expect(String(decoding: output.stdout, as: UTF8.self) == "version\n")
    }
}

/// s3:// is a bucket as gs:// is, each with the host htslib reads it from.
@Test func s3PathsAreBucketsWithTheirOwnHost() {
    #expect(CloudStorage.isCloud("s3://bucket/sample.bam") && CloudStorage.isS3("s3://bucket/sample.bam"))
    #expect(CloudStorage.isCloud("gs://bucket/sample.bam") && !CloudStorage.isS3("gs://bucket/sample.bam"))
    #expect(!CloudStorage.isCloud("https://bucket.s3.amazonaws.com/sample.bam"))
    #expect(CloudStorage.host(of: "s3://bucket/sample.bam") == "bucket.s3.amazonaws.com")
    #expect(CloudStorage.host(of: "gs://bucket/sample.bam") == "bucket.storage-download.googleapis.com")
}

/// Requester-pays billing is one state for the whole run, so its tests run one
/// at a time.
@Suite(.serialized)
struct RequesterPaysBilling {
    /// A requester-pays bucket's project, the one chosen in Settings, Google
    /// Cloud, Billing, rides on each path htslib opens; other buckets' paths
    /// do not change. A project chosen later bills the buckets in use at once,
    /// one met with no project to bill too.
    @Test func aRequesterPaysBucketIsBilledToTheChosenProject() async {
        RequesterPays.bill("billed-test-bucket", to: "first-test-project")
        #expect(RequesterPays.buckets.contains("billed-test-bucket"))
        #expect(RequesterPays.billed("gs://billed-test-bucket/CLAUDETESTSAMPLE1.cram")
                == "gs://billed-test-bucket/CLAUDETESTSAMPLE1.cram?userProject=first-test-project")
        #expect(RequesterPays.billed("gs://billed-test-bucket/CLAUDETESTSAMPLE1.cram.crai")
                == "gs://billed-test-bucket/CLAUDETESTSAMPLE1.cram.crai?userProject=first-test-project")
        #expect(RequesterPays.billed("gs://other-bucket/CLAUDETESTSAMPLE1.cram") == "gs://other-bucket/CLAUDETESTSAMPLE1.cram")
        #expect(RequesterPays.billed("https://billed-test-bucket.storage.googleapis.com/CLAUDETESTSAMPLE1.cram")
                == "https://billed-test-bucket.storage.googleapis.com/CLAUDETESTSAMPLE1.cram")
        #expect(RequesterPays.bucket(of: "gs://billed-test-bucket") == "billed-test-bucket")
        #expect(RequesterPays.bucket(of: "gs://") == nil)

        // Met with no project to bill, as on a shared server before Billing is set: its reads go unbilled, and are refused.
        RequesterPays.bill("unbilled-test-bucket", to: nil)
        #expect(RequesterPays.buckets.contains("unbilled-test-bucket"))
        #expect(RequesterPays.isUnbilled("gs://unbilled-test-bucket/CLAUDETESTSAMPLE2.cram"))
        #expect(!RequesterPays.isUnbilled("gs://billed-test-bucket/CLAUDETESTSAMPLE1.cram"))
        #expect(!RequesterPays.isUnbilled("gs://other-bucket/CLAUDETESTSAMPLE1.cram"))
        #expect(RequesterPays.billed("gs://unbilled-test-bucket/CLAUDETESTSAMPLE2.cram") == "gs://unbilled-test-bucket/CLAUDETESTSAMPLE2.cram")

        await CloudStorage.shared.rebill(choosing: " second-test-project ")
        #expect(RequesterPays.billed("gs://billed-test-bucket/CLAUDETESTSAMPLE1.cram")
                == "gs://billed-test-bucket/CLAUDETESTSAMPLE1.cram?userProject=second-test-project")
        #expect(RequesterPays.billed("gs://unbilled-test-bucket/CLAUDETESTSAMPLE2.cram")
                == "gs://unbilled-test-bucket/CLAUDETESTSAMPLE2.cram?userProject=second-test-project")
        #expect(!RequesterPays.isUnbilled("gs://unbilled-test-bucket/CLAUDETESTSAMPLE2.cram"))
    }

    /// A requester-pays bucket opened with no project to bill, none chosen in
    /// Settings and none in gcloud, is asked about again at its next open, so
    /// a project chosen meanwhile bills it without a restart.
    @Test func aRequesterPaysBucketOpenedWithNoProjectIsBilledOnceOneIsChosen() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        // gcloud as for a requester-pays bucket, with no project of its own;
        // a listing prints the arguments it was given.
        let gcloud = try program("gcloud", under: folder, body: """
            case "$1 $2" in
            "storage buckets") echo "ERROR: HTTPError 400: Bucket is a requester pays bucket but no user project provided." >&2; exit 1 ;;
            "storage ls") printf '%s\\n' "$@" ;;
            esac
            exit 0

            """)
        // The shared settings set gcloud's path when first read. Read them now,
        // so they cannot put the real gcloud back in the middle of this test.
        _ = await MainActor.run { PreferencesStore.shared }
        let chosen = Realigner.chosenExecutables.withLock { $0["gcloud"] }
        Realigner.chosenExecutables.withLock { $0["gcloud"] = gcloud.path }
        defer {
            Realigner.chosenExecutables.withLock { $0["gcloud"] = chosen }
            CloudStorage.chosenBillingProject.withLock { $0 = "" }
        }

        CloudStorage.chosenBillingProject.withLock { $0 = "" }
        let unbilled = try await CloudStorage.shared.list("gs://asked-again-test-bucket/reads")
        #expect(!unbilled.contains { $0.hasPrefix("--billing-project") })

        CloudStorage.chosenBillingProject.withLock { $0 = "chosen-test-project" }
        let billed = try await CloudStorage.shared.list("gs://asked-again-test-bucket/reads")
        #expect(billed.contains("--billing-project=chosen-test-project"))
        #expect(RequesterPays.billed("gs://asked-again-test-bucket/CLAUDETESTSAMPLE1.bam")
                == "gs://asked-again-test-bucket/CLAUDETESTSAMPLE1.bam?userProject=chosen-test-project")
    }
}

/// `aws s3 ls`'s lines become the folder's paths, a folder by its PRE line and
/// a file by the name after its date, time and size, spaces and all.
@Test func anS3FolderListedGivesEachEntrysPath() {
    let output = """
                               PRE GRCh38_reference_genome/
    2015-03-11 01:36:09     154196 genome one.fa.fai
    2015-03-11 01:37:14 3263683042 genome one.fa
    """
    #expect(CloudStorage.s3Listing(output, in: "s3://bucket/reference/")
            == ["s3://bucket/reference/GRCh38_reference_genome/", "s3://bucket/reference/genome one.fa.fai",
                "s3://bucket/reference/genome one.fa"])
}

/// The aws CLI's exported login becomes the s3cmd-style file htslib signs
/// with, its session token and region too; no login, an empty file.
@Test func anAwsLoginBecomesTheFileHtslibSignsWith() {
    let exported = "AWS_ACCESS_KEY_ID=AKIDEXAMPLE\nAWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI\nAWS_SESSION_TOKEN=FwoGZXIv\n"
        + "AWS_CREDENTIAL_EXPIRATION=2026-11-06T10:00:00+00:00"
    #expect(CloudStorage.configFile(exported: exported, region: "eu-west-1\n", endpoint: nil)
            == "[default]\naccess_key = AKIDEXAMPLE\nsecret_key = wJalrXUtnFEMI\n"
                + "access_token = FwoGZXIv\nbucket_location = eu-west-1\n")
    #expect(CloudStorage.configFile(exported: "AWS_ACCESS_KEY_ID=AKIDEXAMPLE\nAWS_SECRET_ACCESS_KEY=s", region: "",
                                    endpoint: nil)
            == "[default]\naccess_key = AKIDEXAMPLE\nsecret_key = s\n")
    #expect(CloudStorage.configFile(exported: "", region: "eu-west-1", endpoint: nil).isEmpty)
}

/// A private endpoint is its host, port and all, with the region an AWS one
/// names. The file sends reads there with the bucket in the path, signed for
/// that region, and the aws CLI lists through it too.
@Test func aPrivateEndpointIsWhereReadsAndListingsGo() {
    let vpce = CloudStorage.endpoint(" https://bucket.vpce-1a2b3c4d-5e6f.s3.ap-southeast-2.vpce.amazonaws.com/ ")
    #expect(vpce == CloudStorage.S3Endpoint(host: "bucket.vpce-1a2b3c4d-5e6f.s3.ap-southeast-2.vpce.amazonaws.com",
                                            region: "ap-southeast-2"))
    #expect(CloudStorage.endpoint("vpce-1a2b3c4d-5e6f-ap-southeast-2a.s3.ap-southeast-2.vpce.amazonaws.com")?.region
            == "ap-southeast-2")
    #expect(CloudStorage.endpoint("https://s3.us-gov-west-1.amazonaws.com")?.region == "us-gov-west-1")
    #expect(CloudStorage.endpoint("https://s3.internal.example.org:9000")
            == CloudStorage.S3Endpoint(host: "s3.internal.example.org:9000"))
    #expect(CloudStorage.endpoint("  ") == nil)

    let exported = "AWS_ACCESS_KEY_ID=AKIDEXAMPLE\nAWS_SECRET_ACCESS_KEY=s"
    #expect(CloudStorage.configFile(exported: exported, region: "eu-west-1", endpoint: vpce)
            == "[default]\naccess_key = AKIDEXAMPLE\nsecret_key = s\nbucket_location = ap-southeast-2\n"
                + "host_base = bucket.vpce-1a2b3c4d-5e6f.s3.ap-southeast-2.vpce.amazonaws.com\n"
                + "host_bucket = bucket.vpce-1a2b3c4d-5e6f.s3.ap-southeast-2.vpce.amazonaws.com\n")
    // No login still reads through the endpoint, unsigned.
    #expect(CloudStorage.configFile(exported: "", region: "", endpoint: CloudStorage.S3Endpoint(host: "s3.internal.example.org"))
            == "[default]\nhost_base = s3.internal.example.org\nhost_bucket = s3.internal.example.org\n")
    #expect(CloudStorage.endpointArguments(vpce)
            == ["--endpoint-url", "https://bucket.vpce-1a2b3c4d-5e6f.s3.ap-southeast-2.vpce.amazonaws.com",
                "--region", "ap-southeast-2"])
    #expect(CloudStorage.endpointArguments(nil).isEmpty)
}

/// What Settings and a failed listing say is the aws CLI's own sentence,
/// without the prefixes it puts before it; one naming an operation keeps it.
@Test func theAwsClisWordsLoseTheirPrefixes() {
    #expect(CloudStorage.plain("aws: [ERROR]: An error occurred (Configuration): Unable to retrieve credentials: "
                               + "no credentials found") == "Unable to retrieve credentials: no credentials found")
    #expect(CloudStorage.plain("An error occurred (AccessDenied) when calling the ListObjectsV2 operation: Access Denied")
            == "An error occurred (AccessDenied) when calling the ListObjectsV2 operation: Access Denied")
    #expect(CloudStorage.plain("The config profile (lab) could not be found") == "The config profile (lab) could not be found")
}
