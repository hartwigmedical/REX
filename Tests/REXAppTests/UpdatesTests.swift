import CryptoKit
import Foundation
import os
import Testing
import GBCore
@testable import REXApp

/// GitHub's answers, served to the updater without the network.
private final class GitHubStub: URLProtocol {
    struct Answer: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
    }

    static let answers = OSAllocatedUnfairLock(initialState: [String: Answer]())
    static let asked = OSAllocatedUnfairLock(initialState: [URLRequest]())
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GitHubStub.self]
        return URLSession(configuration: configuration)
    }()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let made = request
        guard let url = made.url else { return }
        Self.asked.withLock { $0.append(made) }
        let answer = Self.answers.withLock { $0[url.absoluteString] } ?? Answer(status: 404)
        let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1",
                                       headerFields: answer.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// The stub's answers are one state for these tests, so they run one at a time.
@Suite(.serialized) @MainActor
struct UpdatesFromGitHub {
    let latest = "https://api.github.com/repos/hartwigmedical/REX/releases/latest"
    let zipURL = "https://github.com/hartwigmedical/REX/releases/download/v9.9.9/REX.zip"
    let zip = Data("a zip of REX".utf8)

    /// The newest release is found on GitHub with no login, the request saying
    /// only that it is REX's; its zip is the one to install, with its digest.
    @Test func theNewestReleaseIsFoundWithNoLogin() async throws {
        GitHubStub.asked.withLock { $0 = [] }
        GitHubStub.answers.withLock {
            $0 = [latest: .init(body: Data("""
                {"tag_name": "v9.9.9", "assets": [
                 {"name": "REX-Manual.pdf", "browser_download_url": "https://github.com/hartwigmedical/REX/releases/download/v9.9.9/REX-Manual.pdf", "digest": "sha256:00"},
                 {"name": "REX.zip", "browser_download_url": "\(zipURL)", "digest": "sha256:ab"}]}
                """.utf8))]
        }
        let release = try await Updates.latest(using: GitHubStub.session)
        #expect(release == Updates.Release(tag: "v9.9.9", version: "9.9.9", asset: "REX.zip",
                                           url: URL(string: zipURL)!, digest: "sha256:ab"))
        let request = try #require(GitHubStub.asked.withLock { $0.first })
        #expect(request.url?.absoluteString == latest)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "REX")
    }

    /// No release on GitHub, and GitHub's hourly limit reached, are said plainly.
    @Test func noReleaseAndTooManyRequestsAreSaidPlainly() async {
        GitHubStub.answers.withLock { $0 = [:] }
        do {
            _ = try await Updates.latest(using: GitHubStub.session)
            Issue.record("found a release where GitHub has none")
        } catch let failure as Updates.Failure {
            #expect(failure.description == "GitHub has no release of REX")
        } catch {
            Issue.record("failed otherwise: \(error)")
        }

        GitHubStub.answers.withLock { $0 = [latest: .init(status: 403, headers: ["X-RateLimit-Remaining": "0"])] }
        do {
            _ = try await Updates.latest(using: GitHubStub.session)
            Issue.record("found a release past GitHub's limit")
        } catch let failure as Updates.Failure {
            #expect(failure.description.contains("too many requests"))
        } catch {
            Issue.record("failed otherwise: \(error)")
        }
    }

    /// A zip is kept only when its SHA-256 is the one GitHub lists for it.
    @Test func aZipIsKeptOnlyWhenItMatchesGitHubsDigest() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        GitHubStub.answers.withLock { $0 = [zipURL: .init(body: zip)] }
        let digest = "sha256:" + SHA256.hash(data: zip).map { String(format: "%02x", $0) }.joined()
        let release = Updates.Release(tag: "v9.9.9", version: "9.9.9", asset: "REX.zip",
                                      url: URL(string: zipURL)!, digest: digest)
        let fetched = try await Updates.fetch(release, sources: [], using: GitHubStub.session, into: folder)
        #expect(fetched == folder.appendingPathComponent("v9.9.9/REX.zip"))
        #expect(try Data(contentsOf: fetched) == zip)

        let changed = Updates.Release(tag: "v9.9.9", version: "9.9.9", asset: "REX.zip",
                                      url: URL(string: zipURL)!, digest: "sha256:" + String(repeating: "0", count: 64))
        do {
            _ = try await Updates.fetch(changed, sources: [], using: GitHubStub.session, into: folder)
            Issue.record("kept a zip whose SHA-256 differs from GitHub's")
        } catch let failure as Updates.Failure {
            #expect(failure.description.contains("its SHA-256 differs"))
        } catch {
            Issue.record("failed otherwise: \(error)")
        }
    }
}

@Test func aReleaseIsNewerOnlyByItsNumbers() {
    #expect(Updates.isNewer("v0.3.8", than: "0.3.7"))
    #expect(Updates.isNewer("v0.10.0", than: "0.9.9"))
    #expect(Updates.isNewer("v1.0", than: "0.9.12"))
    #expect(!Updates.isNewer("v0.3.7", than: "0.3.7"))
    #expect(!Updates.isNewer("v0.3.6", than: "0.3.7"))
    #expect(!Updates.isNewer("v0.3.7-beta.1", than: "0.3.7"))
}

@Test func anUpdateIsNeverPutOverAFileOpenAndPutsBackWhatItReplaces() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let old = folder.appendingPathComponent("REX.app"), new = folder.appendingPathComponent("new/REX.app")
    try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
    try Data("old".utf8).write(to: old.appendingPathComponent("version"))
    try Data("new".utf8).write(to: new.appendingPathComponent("version"))
    let aside = folder.appendingPathComponent("updates")
    // Named as a file open, it writes nothing.
    #expect(throws: ReadOnly.Refused.self) { try Updates.place(new, over: old, sources: [old.path], aside: aside) }
    #expect(try String(contentsOf: old.appendingPathComponent("version"), encoding: .utf8) == "old")
    try Updates.place(new, over: old, sources: [], aside: aside)
    #expect(try String(contentsOf: old.appendingPathComponent("version"), encoding: .utf8) == "new")
    #expect(try String(contentsOf: aside.appendingPathComponent("previous/REX.app/version"), encoding: .utf8) == "old")
}
