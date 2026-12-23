import Foundation
import XCTest
@testable import MOATHSaveEditor

final class SaveServerClientTests: XCTestCase {
    func testConfigurationDefaultsToDisabledAndEmpty() {
        XCTAssertFalse(SaveServerConfiguration.disabled.isEnabled)
        XCTAssertEqual(SaveServerConfiguration.disabled.baseURLString, "")
    }

    func testValidatesLANAddressAndNormalizesTrailingSlash() throws {
        let config = SaveServerConfiguration(
            isEnabled: true,
            baseURLString: " http://192.168.1.10:8000/ "
        )
        XCTAssertEqual(try config.validatedBaseURL().absoluteString,
                       "http://192.168.1.10:8000")
        XCTAssertNil(config.validationMessage)
        XCTAssertFalse(config.pointsToLocalhost)
    }

    func testBareLANHostAndPortIsTreatedAsHTTP() throws {
        let config = SaveServerConfiguration(isEnabled: true,
                                             baseURLString: "moath-server.local:8000")
        XCTAssertEqual(try config.validatedBaseURL().absoluteString,
                       "http://moath-server.local:8000")
    }

    func testRejectsCredentialsQueryAndUnsupportedScheme() {
        for value in [
            "http://user:secret@192.168.1.10:8000",
            "http://192.168.1.10:8000/?token=secret",
            "ftp://192.168.1.10:8000",
            "http://192.168.1.10:99999"
        ] {
            let config = SaveServerConfiguration(isEnabled: true, baseURLString: value)
            XCTAssertNotNil(config.validationMessage, value)
        }
    }

    func testDetectsLocalhost() {
        let config = SaveServerConfiguration(isEnabled: true,
                                             baseURLString: "http://localhost:8000")
        XCTAssertTrue(config.pointsToLocalhost)
    }

    func testDisabledClientRefusesProbeWithoutNetwork() async {
        let client = SaveServerClient(configuration: .disabled)
        do {
            _ = try await client.probe()
            XCTFail("Disabled client must not probe")
        } catch let error as SaveServerError {
            XCTAssertEqual(error, .disabled)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testSHA256KnownVectorAndMismatch() throws {
        let data = Data("abc".utf8)
        XCTAssertEqual(
            SaveServerClient.sha256Hex(data),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
        XCTAssertNoThrow(try SaveServerClient.verifySHA256(
            data,
            expected: "BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD"
        ))
        XCTAssertThrowsError(try SaveServerClient.verifySHA256(
            data,
            expected: String(repeating: "0", count: 64)
        ))
        XCTAssertThrowsError(try SaveServerClient.verifySHA256(data, expected: "not-a-hash"))
    }

    func testWriteModifiedCopyNeverOverwritesExistingFile() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MOATHSaveServerTests-\(UUID().uuidString)",
                                    isDirectory: true)
        try FileManager.default.createDirectory(at: directory,
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let original = directory.appendingPathComponent("save.zip")
        try Data("original".utf8).write(to: original)

        let first = try SaveServerClient.writeModifiedCopy(
            Data("modified-1".utf8),
            suggestedFileName: "save.zip",
            directory: directory
        )
        let second = try SaveServerClient.writeModifiedCopy(
            Data("modified-2".utf8),
            suggestedFileName: "save.zip",
            directory: directory
        )

        XCTAssertNotEqual(first, original)
        XCTAssertNotEqual(second, original)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try Data(contentsOf: original), Data("original".utf8))
        XCTAssertEqual(try Data(contentsOf: first), Data("modified-1".utf8))
        XCTAssertEqual(try Data(contentsOf: second), Data("modified-2".utf8))
    }

    func testWriteModifiedCopyRejectsChecksumMismatchBeforeWriting() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MOATHSaveServerTests-\(UUID().uuidString)",
                                    isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        XCTAssertThrowsError(try SaveServerClient.writeModifiedCopy(
            Data("modified".utf8),
            suggestedFileName: "save.zip",
            expectedSHA256: String(repeating: "0", count: 64),
            directory: directory
        ))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testRequestJoinsBasePathAndReturnsResponse() async throws {
        MockURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString,
                           "http://192.168.1.10:8000/companion/health?full=1")
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, Data(#"{"ok":true}"#.utf8))
        }
        defer { MockURLProtocol.handler = nil }

        let client = SaveServerClient(
            configuration: SaveServerConfiguration(
                isEnabled: true,
                baseURLString: "http://192.168.1.10:8000/companion"
            ),
            session: mockSession()
        )
        let response = try await client.request(
            path: "/health",
            queryItems: [URLQueryItem(name: "full", value: "1")]
        )
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(String(decoding: response.data, as: UTF8.self), #"{"ok":true}"#)
    }

    func testHTTPErrorIncludesStatusAndBody() async {
        MockURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 422,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, Data(#"{"detail":"invalid save"}"#.utf8))
        }
        defer { MockURLProtocol.handler = nil }

        let client = SaveServerClient(
            configuration: SaveServerConfiguration(
                isEnabled: true,
                baseURLString: "http://192.168.1.10:8000"
            ),
            session: mockSession()
        )
        do {
            _ = try await client.request(path: "/inspect", method: "POST")
            XCTFail("Expected HTTP error")
        } catch let error as SaveServerError {
            XCTAssertEqual(error, .httpStatus(422, #"{"detail":"invalid save"}"#))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testRejectsTraversalPath() async {
        let client = SaveServerClient(
            configuration: SaveServerConfiguration(
                isEnabled: true,
                baseURLString: "http://192.168.1.10:8000"
            ),
            session: mockSession()
        )
        do {
            _ = try await client.request(path: "/../secret")
            XCTFail("Expected invalid path")
        } catch let error as SaveServerError {
            XCTAssertEqual(error, .invalidPath("/../secret"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testMultipartUploadContainsExplicitFileAndFields() async throws {
        MockURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            let body = request.httpBody ?? Self.readBodyStream(request.httpBodyStream)
            let text = String(decoding: body, as: UTF8.self)
            XCTAssertTrue(text.contains("name=\"mode\""))
            XCTAssertTrue(text.contains("inspect"))
            XCTAssertTrue(text.contains("name=\"file\"; filename=\"save.zip\""))
            XCTAssertTrue(text.contains("SAVE-BYTES"))
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, Data("ok".utf8))
        }
        defer { MockURLProtocol.handler = nil }

        let client = SaveServerClient(
            configuration: SaveServerConfiguration(
                isEnabled: true,
                baseURLString: "http://192.168.1.10:8000"
            ),
            session: mockSession()
        )
        let response = try await client.uploadMultipart(
            path: "/upload",
            fileData: Data("SAVE-BYTES".utf8),
            fileName: "save.zip",
            fieldName: "file",
            fields: ["mode": "inspect"]
        )
        XCTAssertEqual(response.statusCode, 200)
    }

    func testUploadWithoutConsentIsRefusedBeforeNetwork() async {
        MockURLProtocol.handler = { _ in
            XCTFail("Network must not be reached without consent")
            throw URLError(.badServerResponse)
        }
        defer { MockURLProtocol.handler = nil }
        let client = SaveServerClient(
            configuration: SaveServerConfiguration(
                isEnabled: true, baseURLString: "http://192.168.1.10:8000"),
            session: mockSession())
        do {
            _ = try await client.inspectSaveGarage(
                data: Data("JSAV".utf8), filename: "save.jsav",
                userApprovedUpload: false)
            XCTFail("Expected consentRequired")
        } catch let error as SaveServerError {
            XCTAssertEqual(error, .consentRequired)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testHealthAndEngineStatusDecodeAndSendAPIKey() async throws {
        var paths: [String] = []
        MockURLProtocol.handler = { request in
            paths.append(request.url?.path ?? "")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-API-Key"), "test-key")
            let body: String
            if request.url?.path == "/health" {
                body = #"{"status":"ok","service":"MOATH","version":"0.1.0","environment":"test","xbox_connected_storage":"unsupported_server_side"}"#
            } else {
                body = #"{"active_adapter":"MSE1ContainerAdapter","upstream_save_garage":{"engine_dir_configured":false,"mounted":false,"notice_present":false,"license_present":false,"loaded_modules":{},"missing_modules":["money"],"discovered_callables":{},"excluded_components":[],"message":"not mounted"}}"#
            }
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "application/json"])!
            return (response, Data(body.utf8))
        }
        defer { MockURLProtocol.handler = nil }
        let client = SaveServerClient(
            configuration: SaveServerConfiguration(
                isEnabled: true, baseURLString: "http://192.168.1.10:8000",
                apiKey: "test-key"),
            session: mockSession())
        let health = try await client.health()
        let engine = try await client.engineStatus()
        XCTAssertEqual(health.status, "ok")
        XCTAssertFalse(engine.upstream_save_garage.mounted)
        XCTAssertEqual(paths, ["/health", "/api/v1/engine/status"])
    }

    func testSaveGarageUnmountedReturnsHTTP503() async {
        MockURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/save-garage/inspect")
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 503, httpVersion: nil,
                headerFields: ["Content-Type": "application/json"])!
            return (response, Data(#"{"detail":"engine not mounted"}"#.utf8))
        }
        defer { MockURLProtocol.handler = nil }
        let client = SaveServerClient(
            configuration: SaveServerConfiguration(
                isEnabled: true, baseURLString: "http://192.168.1.10:8000"),
            session: mockSession())
        do {
            _ = try await client.inspectSaveGarage(
                data: Data("JSAV".utf8), filename: "save.jsav",
                userApprovedUpload: true)
            XCTFail("Expected HTTP 503")
        } catch let error as SaveServerError {
            guard case .httpStatus(let code, _) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(code, 503)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    private static func readBodyStream(_ stream: InputStream?) -> Data {
        guard let stream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }

    private func mockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: config)
    }
}

private final class MockURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
