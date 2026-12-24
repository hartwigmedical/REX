import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(os)
import os
#endif

/// Opens gs:// sources with the person's own Google login.
///
/// htslib reads gs:// itself, sending gs://bucket/x to
/// https://bucket.storage-download.googleapis.com/x, and before every request
/// it reads the bearer token for that host from a file named after the host
/// in HTS_AUTH_LOCATION. REX keeps one such file per bucket current from
/// `gcloud auth print-access-token`. So the login already used for gcloud is
/// the only credential, nothing has to be signed, tokens renew in the
/// background, and a handle opened an hour ago keeps working.
///
/// A token only ever goes to its bucket's host. A signed URL, or any other
/// site, has no file and so gets no header. Tokens are never logged.
///
/// htslib reads s3:// itself as well, signing each request with the keys in
/// the s3cmd-style file HTS_S3_S3CFG names. REX keeps that file, private to
/// this run, filled from `aws configure export-credentials` for the profile
/// chosen in Settings, so an SSO login serves as keys on disk do, renewed as
/// they are. It names a private endpoint too, where one is set, so reads go
/// where the aws CLI's do. With no login it holds no keys, and a public
/// bucket is read unsigned. Its keys are never logged either.
public actor CloudStorage {
    public static let shared = CloudStorage()

    public enum Failure: Error, CustomStringConvertible {
        case noGcloud
        case gcloud(String)
        case notBucket(String)
        case noAws
        case aws(String)
        case noToken
        case noListing(String)

        public var description: String {
            switch self {
            case .noListing(let why):
                why
            case .noToken:
                "No Google access token for this session: paste one in Settings, Google Cloud. In Terminal: gcloud auth print-access-token"
            case .noGcloud:
                "REX could not find gcloud. Choose it in Settings, Google Cloud, or install it with: brew install gcloud-cli"
            case .gcloud(let message):
                if message.contains("active account") || message.contains("gcloud auth login")
                    || message.contains("Reauthentication") || message.contains("reauth") {
                    "Not signed in to Google Cloud, or the login has expired. In Terminal: gcloud auth login"
                } else {
                    "gcloud could not provide a token: \(message)"
                }
            case .notBucket(let path):
                "\(path) does not name a bucket"
            case .noAws:
                "REX could not find the aws CLI, which lists an s3:// folder. Choose it in Settings, AWS, install it "
                    + "with: brew install awscli, or give the file's own s3:// path"
            case .aws(let message):
                message.contains("credentials") || message.contains("SSO") || message.contains("expired")
                    ? "Not signed in to AWS, or the login has expired. In Terminal: aws sso login, or aws configure"
                    : "aws could not list the folder: \(message)"
            }
        }
    }

    /// Private to this user, and to this run of the app: a PROD and a
    /// development REX open at once must not share token files, since
    /// htslib gives up on a host for good if its file disappears.
    public nonisolated static let tokenDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("REX-gcs-\(ProcessInfo.processInfo.processIdentifier)")

    /// Points htslib at the token files. Must run at launch, before htslib
    /// opens anything, because it reads the setting once, when its network
    /// support starts.
    public nonisolated static func install() {
        let manager = FileManager.default
        // Directories left by runs that did not quit cleanly.
        let parent = tokenDirectory.deletingLastPathComponent()
        for name in (try? manager.contentsOfDirectory(atPath: parent.path)) ?? []
        where name.hasPrefix("REX-gcs-") {
            if let pid = Int32(name.dropFirst("REX-gcs-".count)), kill(pid, 0) != 0 {
                try? manager.removeItem(at: parent.appendingPathComponent(name))
            }
        }
        try? manager.createDirectory(at: tokenDirectory, withIntermediateDirectories: true,
                                     attributes: [.posixPermissions: 0o700])
        setenv("HTS_AUTH_LOCATION", tokenDirectory.path + "/%h", 1)
        // A token here would be sent instead, and never renewed.
        unsetenv("GCS_OAUTH_TOKEN")
        // s3:// is signed with the keys in the s3cmd-style file, empty until a
        // login fills it. htslib reads that only when the AWS credentials
        // file gives no keys, so that one stays empty, which also keeps the
        // person's own ~/.aws/credentials out. Keys, a profile or an endpoint
        // in the environment would be used before both, and never renewed; a
        // profile REX was started with is kept as the one to ask the aws CLI
        // for.
        _ = launchProfile
        for file in [awsCredentials, s3Config] {
            manager.createFile(atPath: file.path, contents: Data(), attributes: [.posixPermissions: 0o600])
        }
        setenv("AWS_SHARED_CREDENTIALS_FILE", awsCredentials.path, 1)
        setenv("HTS_S3_S3CFG", s3Config.path, 1)
        for name in ["AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY", "AWS_SESSION_TOKEN", "AWS_PROFILE", "AWS_DEFAULT_PROFILE",
                     "AWS_ENDPOINT_URL", "AWS_ENDPOINT_URL_S3", "HTS_S3_HOST", "HTS_S3_ADDRESS_STYLE"] {
            unsetenv(name)
        }
    }

    /// Kept empty, so htslib takes its keys from `s3Config` alone.
    public nonisolated static let awsCredentials = tokenDirectory.appendingPathComponent("aws-credentials")

    /// The file htslib signs s3:// requests from, and finds a private
    /// endpoint in.
    public nonisolated static let s3Config = tokenDirectory.appendingPathComponent("s3cfg")

    /// The AWS profile REX was started with, from a Terminal that set one.
    public nonisolated static let launchProfile = ProcessInfo.processInfo.environment["AWS_PROFILE"] ?? ""

    /// The AWS profile chosen in Settings, empty for the one REX was started
    /// with or the aws CLI's default.
    public static let awsProfile = OSAllocatedUnfairLock<String>(initialState: "")

    /// The S3 endpoint chosen in Settings, empty for the profile's own or
    /// AWS's.
    public static let awsEndpoint = OSAllocatedUnfairLock<String>(initialState: "")

    /// The host s3:// reads go to while a private endpoint is in use.
    public static let s3Host = OSAllocatedUnfairLock<String?>(initialState: nil)

    public nonisolated static func removeTokens() {
        try? FileManager.default.removeItem(at: tokenDirectory)
    }

    public nonisolated static func isCloud(_ path: String) -> Bool { path.hasPrefix("gs://") || isS3(path) }
    public nonisolated static func isS3(_ path: String) -> Bool { path.hasPrefix("s3://") }

    /// The host htslib sends a bucket's reads to, which names a gs://
    /// bucket's token file.
    public nonisolated static func host(of path: String) -> String? {
        guard isCloud(path) else { return nil }
        let bucket = path.dropFirst("gs://".count).prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        guard !bucket.isEmpty else { return nil }
        if isS3(path) { return s3Host.withLock { $0 } ?? "\(bucket).s3.amazonaws.com" }
        return "\(bucket).storage-download.googleapis.com"
    }

    /// Where tokens come from: the gcloud login, as on a person's own Mac, or
    /// only a token the person gives, as on a shared server, where gcloud
    /// would answer with the server's own account. Set once, at launch.
    public enum TokenSource: Sendable { case gcloud, given }
    nonisolated(unsafe) public static var tokenSource: TokenSource = .gcloud

    /// The project chosen in Settings, Google Cloud, Billing, that requester-
    /// pays buckets' reads are billed to: empty for gcloud's own, or for none
    /// where tokens are given.
    public static let chosenBillingProject = OSAllocatedUnfairLock<String>(initialState: "")

    /// Hosts with a token file, all rewritten on every renewal.
    private var hosts: Set<String> = []
    private var renewedAt: Date?
    public private(set) var account: String?
    /// The token given, when tokens are given: kept in memory and in the
    /// token files htslib reads, never logged.
    private var given: String?

    /// Takes the token a person gave, or clears it, and writes it for every
    /// bucket in use at once.
    public func give(_ token: String?) async throws {
        let trimmed = token?.trimmingCharacters(in: .whitespacesAndNewlines)
        given = trimmed?.isEmpty == false ? trimmed : nil
        renewedAt = nil
        // A bucket asked of before a token was given is asked again with it.
        billingAsked = [:]
        guard given != nil else {
            for host in hosts { try? FileManager.default.removeItem(at: Self.tokenDirectory.appendingPathComponent(host)) }
            return
        }
        try await renew(ifOlderThan: 0)
    }

    /// Whether a token has been given, for the page to say so.
    public var hasGivenToken: Bool { given != nil }

    /// A fresh token of the gcloud login, for a file REX downloads itself.
    public func accessToken() async throws -> String {
        try await gcloud(["auth", "print-access-token"])
    }

    /// Puts a token in place for a path's bucket before htslib first asks
    /// for one. Returns the account in use, for the log.
    public func authorise(_ path: String) async throws -> String {
        if Self.isS3(path) {
            usesAWS = true
            try await renewAWS(ifOlderThan: awsAccount == nil ? 0 : 150)
            return awsAccount ?? Self.unsigned
        }
        guard let host = Self.host(of: path) else { throw Failure.notBucket(path) }
        let isNew = !hosts.contains(host)
        hosts.insert(host)
        // Asked alongside the token, so a bucket that bills no one opens no
        // later than it did.
        async let billing: Void = setBilling(for: path)
        do {
            // A new bucket needs its file now; a known one only needs a token
            // that will last until the next renewal.
            try await renew(ifOlderThan: isNew ? 0 : 150)
        } catch {
            if isNew { hosts.remove(host) }
            await billing
            throw error
        }
        await billing
        if account == nil {
            account = Self.tokenSource == .given ? "the token given"
                : (try? await gcloud(["config", "get-value", "account"])) ?? "unknown account"
        }
        return account ?? "unknown account"
    }

    /// What a bucket's folder holds, by gs:// or s3:// path, as gcloud or
    /// the aws CLI lists it.
    public func list(_ folder: String) async throws -> [String] {
        let folder = folder.hasSuffix("/") ? folder : folder + "/"
        if Self.isS3(folder) {
            guard let aws = Self.awsPath else { throw Failure.noAws }
            try await renewAWS(ifOlderThan: awsAccount == nil ? 0 : 150)
            // Unsigned without a login, as htslib reads a public bucket.
            let arguments = ["s3", "ls", folder] + (awsAccount == Self.unsigned ? ["--no-sign-request"] : profileArguments)
                + Self.endpointArguments(s3Endpoint)
            return Self.s3Listing(try await run(aws, arguments, failure: Failure.aws), in: folder)
        }
        await setBilling(for: folder)
        guard Self.tokenSource == .gcloud else { return try await listWithToken(folder) }
        let listed = try await gcloud(["storage", "ls", folder]
                                      + (RequesterPays.project(for: folder).map { ["--billing-project=\($0)"] } ?? []))
        return listed.split(separator: "\n").map(String.init)
    }

    /// A folder's objects and subfolders, by gs:// path, asked of Google's
    /// storage API with the token given, and nothing else.
    private func listWithToken(_ folder: String) async throws -> [String] {
        guard let given else { throw Failure.noToken }
        let path = folder.dropFirst("gs://".count), bucket = String(path.prefix { $0 != "/" })
        guard !bucket.isEmpty, var components = URLComponents(string: "https://storage.googleapis.com/storage/v1/b/\(bucket)/o") else {
            throw Failure.notBucket(folder)
        }
        components.queryItems = [URLQueryItem(name: "prefix", value: String(path.dropFirst(bucket.count + 1))),
                                 URLQueryItem(name: "delimiter", value: "/"), URLQueryItem(name: "fields", value: "items/name,prefixes")]
            + (RequesterPays.project(for: folder).map { [URLQueryItem(name: "userProject", value: $0)] } ?? [])
        guard let url = components.url else { throw Failure.notBucket(folder) }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("Bearer \(given)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Failure.noListing("\(folder) could not be listed with the token given (HTTP \(status))") }
        let listed = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        let objects = (listed["items"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        return (objects + (listed["prefixes"] as? [String] ?? [])).map { "gs://\(bucket)/\($0)" }
    }

    /// Each bucket's asking whether it bills its readers, once a run, which
    /// a second open in the same bucket waits on rather than asks again. A
    /// requester-pays bucket left with no project to bill is asked again.
    private var billingAsked: [String: Task<Void, Never>] = [:]

    /// Bills a gs:// path's bucket's reads to a project, when the bucket is
    /// requester pays, which refuses every read that names none.
    private func setBilling(for path: String) async {
        guard let bucket = RequesterPays.bucket(of: path) else { return }
        if let asked = billingAsked[bucket] { return await asked.value }
        let asking = Task { await self.askBilling(bucket) }
        billingAsked[bucket] = asking
        await asking.value
    }

    private func askBilling(_ bucket: String) async {
        guard Self.tokenSource == .gcloud else { return await askBillingWithToken(bucket) }
        do {
            // A bucket that bills no one is described without a project.
            _ = try await gcloud(["storage", "buckets", "describe", "gs://\(bucket)", "--format=value(name)"])
            return
        } catch Failure.gcloud(let message) where message.lowercased().contains("requester pays") {
        } catch {
            return
        }
        await billRequesterPays(bucket)
    }

    /// As `askBilling`, of Google's storage API with the token given, as a
    /// shared server has no gcloud of the person's, nor a project of theirs
    /// but the one they choose.
    private func askBillingWithToken(_ bucket: String) async {
        guard let answer = await describeWithToken(bucket),
              Self.billsReaders(status: answer.status, body: answer.body) else { return }
        await billRequesterPays(bucket)
    }

    /// Bills a requester-pays bucket to the project now chosen. With none to
    /// bill yet its reads go unbilled, and its next open asks again, by when a
    /// project may be chosen in Settings or set in gcloud.
    private func billRequesterPays(_ bucket: String) async {
        let project = await billingProject(choosing: Self.chosenBillingProject.withLock { $0 })
        RequesterPays.bill(bucket, to: project)
        if project == nil { billingAsked[bucket] = nil }
    }

    /// A bucket's name as Google's storage API answers the token given, asked
    /// with no project to bill.
    private func describeWithToken(_ bucket: String) async -> (status: Int, body: Data)? {
        guard let given, var components = URLComponents(string: "https://storage.googleapis.com/storage/v1/b/\(bucket)") else { return nil }
        components.queryItems = [URLQueryItem(name: "fields", value: "name")]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("Bearer \(given)", forHTTPHeaderField: "Authorization")
        guard let (body, response) = try? await URLSession.shared.data(for: request) else { return nil }
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, body)
    }

    /// Whether Cloud Storage's answer to a request that names no project to
    /// bill says the bucket bills its readers.
    nonisolated static func billsReaders(status: Int, body: Data) -> Bool {
        status == 400 && String(decoding: body, as: UTF8.self).lowercased().contains("requester pays")
    }

    /// Bills the requester-pays buckets in use to the project now chosen in
    /// Settings, so a change there needs no restart: one met with no project
    /// to bill too. Files already open keep the project they opened with.
    public func rebill(choosing chosen: String) async {
        let buckets = RequesterPays.buckets
        guard !buckets.isEmpty, let project = await billingProject(choosing: chosen) else { return }
        for bucket in buckets { RequesterPays.bill(bucket, to: project) }
    }

    /// The project chosen, else gcloud's own, else none.
    private func billingProject(choosing chosen: String) async -> String? {
        var project = chosen.trimmingCharacters(in: .whitespacesAndNewlines)
        if project.isEmpty, Self.tokenSource == .gcloud { project = (try? await gcloud(["config", "get-value", "project"])) ?? "" }
        return project.isEmpty ? nil : project
    }

    /// `aws s3 ls`'s lines as paths: a folder by its PRE line, a file by the
    /// name after its date, time and size.
    public nonisolated static func s3Listing(_ output: String, in folder: String) -> [String] {
        output.split(separator: "\n").compactMap { line in
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("PRE ") { return folder + text.dropFirst(4) }
            let fields = text.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard fields.count == 4 else { return nil }
            return folder + fields[3]
        }
    }

    /// Fetches a token and writes it for every bucket in use, unless the
    /// current one was fetched more recently than `seconds` ago; and the
    /// AWS keys, once an s3:// path has been read.
    public func renew(ifOlderThan seconds: TimeInterval = 60) async throws {
        if usesAWS { try await renewAWS(ifOlderThan: seconds) }
        guard !hosts.isEmpty else { return }
        if let renewedAt, Date().timeIntervalSince(renewedAt) < seconds { return }
        let token: String
        switch Self.tokenSource {
        case .gcloud: token = try await gcloud(["auth", "print-access-token"])
        case .given:
            guard let given else { throw Failure.noToken }
            token = given
        }
        // htslib reads the file again before a request once its expiry is
        // within a minute, so 60 here has it read on every request: the file
        // is the one place the current token lives.
        let body = try JSONSerialization.data(withJSONObject: [
            "access_token": token, "token_type": "Bearer", "expires_in": 60,
        ])
        for host in hosts {
            try ReadOnly.write(body, to: Self.tokenDirectory.appendingPathComponent(host).path, against: [])
        }
        renewedAt = Date()
    }

    // MARK: AWS

    public nonisolated static let unsigned = "no AWS login, so public buckets alone, unsigned"
    private var usesAWS = false
    private var awsRenewedAt: Date?
    private var awsProfileUsed: String?
    private var awsEndpointChosen: String?
    public private(set) var awsAccount: String?
    public private(set) var s3Endpoint: S3Endpoint?
    /// Why the profile gave no keys, in the aws CLI's words.
    private var awsProblem: String?

    /// The profiles in ~/.aws/config and ~/.aws/credentials, for Settings to
    /// offer; none without the aws CLI.
    public func profiles() async -> [String] {
        guard let aws = Self.awsPath,
              let listed = try? await run(aws, ["configure", "list-profiles"], failure: Failure.aws) else { return [] }
        return listed.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// What Settings says of s3:// as things are: the login reads are signed
    /// with, or why there is none, and where they go.
    public func status() async -> String {
        guard Self.awsPath != nil else {
            return "No aws CLI, so s3:// is read unsigned: public buckets alone. Install it with brew install awscli."
        }
        try? await renewAWS(ifOlderThan: 0)
        let login = awsAccount != Self.unsigned ? "Signed with \(awsAccount ?? "the default AWS profile")"
            : (profile.isEmpty ? "No AWS login" : "No login from AWS profile \(profile)")
                + (awsProblem.map { " (\($0))" } ?? "") + ", so public buckets alone, read unsigned"
        let place = s3Endpoint.map { "reads go through \($0.host)" + ($0.region.map { " in \($0)" } ?? "") }
            ?? "reads go to AWS"
        return login + "; " + place + "."
    }

    /// Settings' Check: what listing `folder` finds, the way an s3:// folder
    /// is listed when opened, or why it could not be.
    public func check(_ folder: String) async -> String {
        guard Self.isS3(folder) else { return "Give an s3:// folder, such as s3://bucket/folder/" }
        do {
            let entries = try await list(folder)
            return "Listed \(entries.count) item\(entries.count == 1 ? "" : "s") in \(folder.hasSuffix("/") ? folder : folder + "/")"
        } catch Failure.aws("exit 1") {
            // What aws s3 ls says of a folder with nothing in it, or none.
            return "Nothing there: \(folder) is empty or does not exist"
        } catch {
            return "\(error)"
        }
    }

    /// The profile to ask the aws CLI for: Settings' own, else the one REX
    /// was started with, else its default.
    private var profile: String {
        let chosen = Self.awsProfile.withLock { $0 }
        return chosen.isEmpty ? Self.launchProfile : chosen
    }
    private var profileArguments: [String] { profile.isEmpty ? [] : ["--profile", profile] }

    /// Fills the s3cmd-style file from the aws CLI's login for the profile,
    /// SSO's too, and the endpoint, unless that was done more recently than
    /// `seconds` ago for the same profile and endpoint; with no login, it
    /// holds no keys.
    public func renewAWS(ifOlderThan seconds: TimeInterval) async throws {
        let profile = self.profile
        let chosen = Self.awsEndpoint.withLock { $0 }
        if let awsRenewedAt, awsProfileUsed == profile, awsEndpointChosen == chosen,
           Date().timeIntervalSince(awsRenewedAt) < seconds { return }
        var exported = "", region = ""
        var endpoint = Self.endpoint(chosen)
        awsProblem = nil
        if let aws = Self.awsPath {
            do {
                exported = try await run(aws, ["configure", "export-credentials", "--format", "env-no-export"]
                                         + profileArguments, failure: Failure.aws)
                region = (try? await run(aws, ["configure", "get", "region"] + profileArguments, failure: Failure.aws)) ?? ""
            } catch Failure.aws(let message) {
                awsProblem = message
            }
            // The aws CLI goes to the profile's own endpoint unasked, so reads must too.
            if endpoint == nil,
               let own = try? await run(aws, ["configure", "get", "endpoint_url"] + profileArguments, failure: Failure.aws) {
                endpoint = Self.endpoint(own)
            }
        }
        let signed = Self.keys(exported: exported) != nil
        awsAccount = !signed ? Self.unsigned : profile.isEmpty ? "the default AWS profile" : "AWS profile \(profile)"
        try ReadOnly.write(Data(Self.configFile(exported: exported, region: region, endpoint: endpoint).utf8),
                           to: Self.s3Config.path, against: [])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.s3Config.path)
        s3Endpoint = endpoint
        let host = endpoint?.host
        Self.s3Host.withLock { $0 = host }
        awsRenewedAt = Date()
        awsProfileUsed = profile
        awsEndpointChosen = chosen
    }

    /// The keys in `aws configure export-credentials`'s lines, nil without them.
    public nonisolated static func keys(exported: String) -> (id: String, secret: String, token: String?)? {
        var values: [String: String] = [:]
        for line in exported.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1)
            if parts.count == 2 { values[String(parts[0])] = String(parts[1]) }
        }
        guard let id = values["AWS_ACCESS_KEY_ID"], let secret = values["AWS_SECRET_ACCESS_KEY"] else { return nil }
        return (id, secret, values["AWS_SESSION_TOKEN"])
    }

    /// The s3cmd-style file htslib reads: the keys, a session token where
    /// there is one, the region, and a private endpoint's host, which reads
    /// put the bucket after, in the path, as the aws CLI does with one.
    /// Empty with neither keys nor an endpoint.
    public nonisolated static func configFile(exported: String, region: String, endpoint: S3Endpoint?) -> String {
        let keys = Self.keys(exported: exported)
        guard keys != nil || endpoint != nil else { return "" }
        var lines = ["[default]"]
        if let keys {
            lines += ["access_key = \(keys.id)", "secret_key = \(keys.secret)"]
            if let token = keys.token { lines.append("access_token = \(token)") }
        }
        let region = endpoint?.region ?? region.trimmingCharacters(in: .whitespacesAndNewlines)
        if !region.isEmpty { lines.append("bucket_location = \(region)") }
        if let endpoint {
            // Without %(bucket)s in host_bucket, htslib puts the bucket in the path.
            lines += ["host_base = \(endpoint.host)", "host_bucket = \(endpoint.host)"]
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// A private S3 endpoint: the host reads go to, with its port where it
    /// has one, and the region an AWS endpoint's name holds, which requests
    /// must be signed for.
    public struct S3Endpoint: Equatable, Sendable {
        public var host: String
        public var region: String?
        public init(host: String, region: String? = nil) { (self.host, self.region) = (host, region) }
    }

    /// The endpoint a URL or bare host names, such as an interface endpoint's
    /// https://bucket.vpce-….s3.<region>.vpce.amazonaws.com; nil when empty.
    public nonisolated static func endpoint(_ text: String) -> S3Endpoint? {
        var host = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let scheme = host.range(of: "://") { host = String(host[scheme.upperBound...]) }
        host = String(host.prefix { $0 != "/" && $0 != "?" && $0 != "#" })
        guard !host.isEmpty else { return nil }
        let name = host.prefix { $0 != ":" }
        guard name.hasSuffix(".amazonaws.com") else { return S3Endpoint(host: host) }
        let region = name.split(separator: ".").first { label in
            let parts = label.split(separator: "-")
            return parts.count >= 3 && parts[0].count == 2 && parts[parts.count - 1].allSatisfy(\.isNumber)
                && parts.dropLast().allSatisfy { $0.allSatisfy(\.isLetter) }
        }
        return S3Endpoint(host: host, region: region.map { String($0) })
    }

    /// What the aws CLI is told so that it lists where htslib reads.
    public nonisolated static func endpointArguments(_ endpoint: S3Endpoint?) -> [String] {
        guard let endpoint else { return [] }
        return ["--endpoint-url", "https://\(endpoint.host)"] + (endpoint.region.map { ["--region", $0] } ?? [])
    }

    /// Rechecked on every use, as gcloud is.
    public nonisolated static var awsPath: URL? {
        Realigner.resolveExecutable("aws").map { URL(fileURLWithPath: $0) }
    }

    /// Runs the aws CLI with its own credentials, not REX's file, and no pager.
    private func run(_ executable: URL, _ arguments: [String], failure: (String) -> Failure) async throws -> String {
        var environment = Self.gcloudEnvironment(for: executable)
        environment["AWS_SHARED_CREDENTIALS_FILE"] = nil
        environment["AWS_PAGER"] = ""
        let finished: Subprocess.Output
        do {
            finished = try await Subprocess.run(executable, arguments: arguments, environment: environment, timeout: 30)
        } catch {
            throw failure("Could not run \(executable.path): \(error.localizedDescription)")
        }
        let out = String(decoding: finished.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard finished.status == 0 else {
            let err = String(decoding: finished.stderr, as: UTF8.self)
            throw failure(err.split(separator: "\n").first.map { Self.plain(String($0)) } ?? "exit \(finished.status)")
        }
        return out
    }

    /// The aws CLI's words without the prefixes it puts before them, as in
    /// aws: [ERROR]: An error occurred (Configuration): Unable to retrieve credentials.
    public nonisolated static func plain(_ message: String) -> String {
        var text = message
        for prefix in ["aws: [ERROR]: ", "aws: error: "] where text.hasPrefix(prefix) { text.removeFirst(prefix.count) }
        if text.hasPrefix("An error occurred ("), let closed = text.range(of: "): ") {
            text = String(text[closed.upperBound...])
        }
        return text
    }

    // MARK: gcloud

    private func gcloud(_ arguments: [String]) async throws -> String {
        guard let executable = Self.gcloudPath else { throw Failure.noGcloud }
        let environment = Self.gcloudEnvironment(for: executable)
        let finished: Subprocess.Output
        do {
            // gcloud can hang on a network that is not there.
            finished = try await Subprocess.run(executable, arguments: arguments,
                                                environment: environment, timeout: 30)
        } catch {
            throw Failure.gcloud("Could not run \(executable.path): \(error.localizedDescription)")
        }
        let out = String(decoding: finished.stdout, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard finished.status == 0, !out.isEmpty else {
            let err = String(decoding: finished.stderr, as: UTF8.self)
            throw Failure.gcloud(err.split(separator: "\n").first.map(String.init)
                                 ?? "exit \(finished.status)")
        }
        return out
    }

    /// Recheck on every use so installing gcloud or choosing another copy
    /// takes effect without restarting REX.
    public nonisolated static var gcloudPath: URL? {
        findGcloud(chosen: Realigner.chosenExecutables.withLock { $0["gcloud"] })
    }

    /// Finder launches miss the shell's PATH. Check known SDK locations as
    /// well as inherited PATH, without searching home or protected folders.
    public nonisolated static func findGcloud(chosen: String? = nil,
                                      environment: [String: String] = ProcessInfo.processInfo.environment,
                                      home: String = NSHomeDirectory()) -> URL? {
        var candidates: [String] = []
        if let chosen { candidates.append(NSString(string: chosen).expandingTildeInPath) }
        let directories = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
            .filter { $0.hasPrefix("/") }
        candidates += directories.map { $0 + "/gcloud" }
        candidates += [
            "\(home)/google-cloud-sdk/bin/gcloud",
            "\(home)/Programs/google-cloud-sdk/bin/gcloud",
            "\(home)/Applications/google-cloud-sdk/bin/gcloud",
            "\(home)/.local/bin/gcloud",
            "\(home)/bin/gcloud",
            "/opt/homebrew/bin/gcloud",
            "/usr/local/bin/gcloud",
            "/opt/homebrew/share/google-cloud-sdk/bin/gcloud",
            "/usr/local/share/google-cloud-sdk/bin/gcloud",
        ]
        return candidates.first { path in
            var directory: ObjCBool = false
            return FileManager.default.isExecutableFile(atPath: path)
                && FileManager.default.fileExists(atPath: path, isDirectory: &directory)
                && !directory.boolValue
        }.map { URL(fileURLWithPath: $0) }
    }

    /// Keep custom Python paths and CLOUDSDK settings, then supplement the
    /// small PATH a Finder launch supplies with SDK and Homebrew programs.
    public nonisolated static func gcloudEnvironment(for executable: URL,
                                             base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var environment = base
        let paths = [executable.deletingLastPathComponent().path]
            + (base["PATH"] ?? "").split(separator: ":").map(String.init)
            + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        var seen: Set<String> = []
        environment["PATH"] = paths.filter { seen.insert($0).inserted }.joined(separator: ":")
        // Fail rather than wait for an answer nobody can type.
        environment["CLOUDSDK_CORE_DISABLE_PROMPTS"] = "1"
        return environment
    }
}
