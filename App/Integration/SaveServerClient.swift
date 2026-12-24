import CryptoKit
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - MOATH Save Companion Server client
//
// Integration boundary for the optional companion server.
//
// Safety contract:
// - Disabled unless the user explicitly enables it in the UI.
// - No request is made automatically when the app launches or a save is opened.
// - No original save file is uploaded or overwritten by this client.
// - Downloaded/modified data is written as a separate copy and can be checked
//   against an expected SHA-256 before it is saved.
//
// Typed methods below match the real FastAPI routes in Server/app/main.py
// (API v1), including X-API-Key authentication, multipart field names, job
// polling, backup download, and the Save Garage JSAV endpoints. File uploads
// require an explicit userApprovedUpload flag at every call site.

struct SaveServerConfiguration: Equatable {
    var isEnabled: Bool
    var baseURLString: String
    /// Sent only to the configured server as X-API-Key. The UI stores this in
    /// Keychain, never in UserDefaults or the repository.
    var apiKey: String? = nil

    static let disabled = SaveServerConfiguration(isEnabled: false, baseURLString: "")

    /// Validates and normalizes the user-entered server address.
    ///
    /// Examples:
    /// - `http://192.168.1.10:8000`
    /// - `http://moath-server.local:8000`
    /// - `https://example.com/companion`
    /// - `192.168.1.10:8000` (treated as HTTP for a local companion server)
    func validatedBaseURL() throws -> URL {
        var raw = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            throw SaveServerError.missingAddress
        }
        guard raw.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            throw SaveServerError.invalidAddress("العنوان يحتوي على مسافات.")
        }

        if !raw.contains("://") {
            raw = "http://" + raw
        }

        guard var components = URLComponents(string: raw) else {
            throw SaveServerError.invalidAddress("صيغة العنوان غير صحيحة.")
        }

        let scheme = components.scheme?.lowercased()
        guard scheme == "http" || scheme == "https" else {
            throw SaveServerError.invalidAddress("استخدم http أو https فقط.")
        }
        components.scheme = scheme

        guard let host = components.host, !host.isEmpty else {
            throw SaveServerError.invalidAddress("اسم الجهاز أو عنوان IP مفقود.")
        }
        guard components.user == nil, components.password == nil else {
            throw SaveServerError.invalidAddress("لا تضع اسم مستخدم أو كلمة مرور داخل العنوان.")
        }
        guard components.query == nil, components.fragment == nil else {
            throw SaveServerError.invalidAddress("احذف أي ? أو # من نهاية عنوان السيرفر.")
        }
        if let port = components.port, !(1...65_535).contains(port) {
            throw SaveServerError.invalidAddress("رقم المنفذ يجب أن يكون بين 1 و65535.")
        }

        while components.path.count > 1, components.path.hasSuffix("/") {
            components.path.removeLast()
        }
        if components.path == "/" {
            components.path = ""
        }

        guard let url = components.url else {
            throw SaveServerError.invalidAddress("تعذّر تكوين عنوان السيرفر.")
        }
        return url
    }

    var validationMessage: String? {
        do {
            _ = try validatedBaseURL()
            return nil
        } catch {
            return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    var pointsToLocalhost: Bool {
        guard let host = try? validatedBaseURL().host?.lowercased() else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }
}

enum SaveServerError: Error, LocalizedError, Equatable {
    case disabled
    case missingAddress
    case invalidAddress(String)
    case invalidPath(String)
    case consentRequired
    case invalidResponse
    case httpStatus(Int, String)
    case transport(String)
    case checksumMismatch(expected: String, actual: String)
    case invalidChecksum(String)

    var errorDescription: String? {
        switch self {
        case .disabled:
            return "الاتصال بالسيرفر معطّل. فعّله يدويًا أولًا."
        case .missingAddress:
            return "أدخل عنوان السيرفر أولًا، مثل http://192.168.1.10:8000."
        case .invalidAddress(let reason):
            return "عنوان السيرفر غير صالح: \(reason)"
        case .invalidPath(let path):
            return "مسار API غير صالح: \(path)"
        case .consentRequired:
            return "يلزم تأكيدك الصريح قبل رفع نسخة من ملف الحفظ إلى السيرفر."
        case .invalidResponse:
            return "ردّ السيرفر لم يكن رد HTTP صالحًا."
        case .httpStatus(let status, let body):
            if body.isEmpty {
                return "رفض السيرفر الطلب برمز HTTP \(status)."
            }
            return "رفض السيرفر الطلب برمز HTTP \(status): \(body)"
        case .transport(let message):
            return "تعذّر الوصول إلى السيرفر: \(message)"
        case .checksumMismatch(let expected, let actual):
            return "SHA-256 غير مطابق. المتوقع \(expected)، والفعلي \(actual). لم تُحفظ النسخة."
        case .invalidChecksum(let value):
            return "قيمة SHA-256 غير صالحة: \(value)"
        }
    }
}

struct SaveServerProbeResult: Equatable {
    let url: URL
    let statusCode: Int
    let contentType: String?
    let bytesRead: Int
    let truncated: Bool
    let sha256: String
    let elapsedMilliseconds: Int
    let bodyPreview: String

    var isSuccessful: Bool { (200...299).contains(statusCode) }
}

struct SaveServerResponse: Equatable {
    let data: Data
    let statusCode: Int
    let headers: [String: String]

    var sha256: String { SaveServerClient.sha256Hex(data) }
}


// MARK: - Real API v1 models (Server/app/models.py + Save Garage routes)

enum CompanionJSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([CompanionJSONValue])
    case object([String: CompanionJSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([CompanionJSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: CompanionJSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    subscript(key: String) -> CompanionJSONValue? {
        guard case .object(let object) = self else { return nil }
        return object[key]
    }

    var arrayValue: [CompanionJSONValue]? {
        guard case .array(let array) = self else { return nil }
        return array
    }

    var stringValue: String? {
        guard case .string(let value) = self else { return nil }
        return value
    }

    var intValue: Int? {
        switch self {
        case .int(let value): return value
        case .double(let value): return Int(value)
        default: return nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case .int(let value): return Double(value)
        case .double(let value): return value
        default: return nil
        }
    }
}

struct CompanionHealth: Decodable, Equatable, Sendable {
    let status: String
    let service: String
    let version: String
    let environment: String
    let xbox_connected_storage: String
}

struct CompanionUpstreamProbe: Decodable, Equatable, Sendable {
    let engine_dir_configured: Bool
    let mounted: Bool
    let notice_present: Bool
    let license_present: Bool
    let loaded_modules: [String: Bool]
    let missing_modules: [String]
    let discovered_callables: [String: [String]]
    let excluded_components: [String]
    let message: String
}

struct CompanionEngineStatus: Decodable, Equatable, Sendable {
    let active_adapter: String
    let upstream_save_garage: CompanionUpstreamProbe
}

struct CompanionSaveSummary: Decodable, Equatable, Sendable {
    let format_id: String
    let filename: String
    let size_bytes: Int
    let sha256: String
    let schema_version: Int
    let player_name: String?
    let money: Int?
    let completion_percent: Double?
    let notes: [String]
}

struct CompanionEditPayload: Encodable, Equatable, Sendable {
    var money: Int?
    var player_name: String?
    var completion_percent: Double?

    init(money: Int? = nil,
         player_name: String? = nil,
         completion_percent: Double? = nil) {
        self.money = money
        self.player_name = player_name
        self.completion_percent = completion_percent
    }
}

struct CompanionEditResult: Decodable, Equatable, Sendable {
    let backup_id: String
    let original_sha256: String
    let edited_sha256: String
    let edited_filename: String
    let edited_size_bytes: Int
    let changes_applied: [String: CompanionJSONValue]?
    let log: CompanionJSONValue?
    let download_url: String
}

struct CompanionBackupInfo: Decodable, Equatable, Sendable, Identifiable {
    var id: String { backup_id }
    let backup_id: String
    let filename: String
    let sha256: String
    let size_bytes: Int
    let created_at: String
}

struct CompanionJobStatus: Decodable, Equatable, Sendable {
    let job_id: String
    let kind: String
    let status: String
    let created_at: String
    let updated_at: String
    let result: CompanionEditResult?
    let error: String?

    var isTerminal: Bool { status == "completed" || status == "failed" }
}

struct CompanionSaveGarageBlocks: Decodable, Equatable, Sendable {
    let code: Int
    let script: Int
}

struct CompanionMoneyItem: Decodable, Equatable, Sendable {
    let inv: Int
    let idx: Int
    let type: Int?
    let kind: String?
    let value: Int
    let max: Int?
}

struct CompanionMoneyScan: Decodable, Equatable, Sendable {
    let items: [CompanionMoneyItem]
    let statCash: [Int?]
}

struct CompanionSaveGarageInspect: Decodable, Equatable, Sendable {
    let filename: String
    let size_bytes: Int
    let sha256: String
    let xboxsave_detect: CompanionJSONValue?
    let platform_inspect: CompanionJSONValue?
    let jsav_valid: Bool
    let jsav_blocks: CompanionSaveGarageBlocks?
    let money_scan: CompanionMoneyScan?
    let errors: [String]
}

struct CompanionMoneyChange: Encodable, Equatable, Sendable {
    let inv: Int
    let idx: Int
    let value: Int
    let newValue: Int
}

struct CompanionChecklistResponse: Decodable, Equatable, Sendable {
    let filename: String
    let checklist: CompanionJSONValue

    var lineCount: Int { checklist["lines"]?.arrayValue?.count ?? 0 }
    var overallLabel: String? { checklist["overall"]?["label"]?.stringValue }
}

struct CompanionGarageResponse: Decodable, Equatable, Sendable {
    let filename: String
    let garage: CompanionJSONValue
}

struct CompanionShareReadPayload: Encodable, Equatable, Sendable {
    var code: String?
    var file: String?
}

struct SaveServerClient {
    let configuration: SaveServerConfiguration
    private let session: URLSession

    init(configuration: SaveServerConfiguration, session: URLSession? = nil) {
        self.configuration = configuration
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 15
            config.timeoutIntervalForResource = 60
            #if !os(Linux)
            config.waitsForConnectivity = false
            #endif
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.httpAdditionalHeaders = [
                "Accept": "application/json, application/octet-stream",
                "User-Agent": "MOATHSaveEditor-iOS"
            ]
            self.session = URLSession(configuration: config)
        }
    }

    /// Explicit connectivity check against the exact address entered by the
    /// user. Any HTTP response proves reachability; a non-2xx status is
    /// returned instead of being hidden so the UI can report it honestly.
    /// At most 64 KiB of the response body is read for the preview/checksum.
    func probe() async throws -> SaveServerProbeResult {
        let url = try enabledBaseURL()
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        request.cachePolicy = .reloadIgnoringLocalCacheData

        let started = Date()
        do {
            let limit = 64 * 1024
            let http: HTTPURLResponse
            let data: Data
            let truncated: Bool

            #if os(Linux)
            // Linux FoundationNetworking has no URLSession.bytes(for:). This
            // branch exists for portable client tests; iOS uses streaming.
            let (fullData, response) = try await session.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw SaveServerError.invalidResponse
            }
            http = httpResponse
            truncated = fullData.count > limit
            data = Data(fullData.prefix(limit))
            #else
            let (bytes, response) = try await session.bytes(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw SaveServerError.invalidResponse
            }
            http = httpResponse
            var streamed = Data()
            streamed.reserveCapacity(min(limit, 8 * 1024))
            var wasTruncated = false
            for try await byte in bytes {
                if streamed.count >= limit {
                    wasTruncated = true
                    break
                }
                streamed.append(byte)
            }
            data = streamed
            truncated = wasTruncated
            #endif

            let elapsed = Int((Date().timeIntervalSince(started) * 1_000).rounded())
            let preview = String(decoding: data.prefix(512), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return SaveServerProbeResult(
                url: url,
                statusCode: http.statusCode,
                contentType: http.value(forHTTPHeaderField: "Content-Type"),
                bytesRead: data.count,
                truncated: truncated,
                sha256: Self.sha256Hex(data),
                elapsedMilliseconds: elapsed,
                bodyPreview: preview
            )
        } catch let error as SaveServerError {
            throw error
        } catch {
            throw Self.mapTransportError(error)
        }
    }

    /// Generic JSON/binary request for a *verified* server route.
    /// `path` must be an absolute API path such as `/health`; it is joined to
    /// any path prefix in the configured base address.
    func request(
        path: String,
        method: String = "GET",
        queryItems: [URLQueryItem] = [],
        jsonBody: Data? = nil,
        headers: [String: String] = [:],
        timeout: TimeInterval = 30
    ) async throws -> SaveServerResponse {
        let url = try endpointURL(path: path, queryItems: queryItems)
        var request = URLRequest(url: url)
        request.httpMethod = method.uppercased()
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        applyAPIKey(to: &request)
        if let jsonBody {
            request.httpBody = jsonBody
            if request.value(forHTTPHeaderField: "Content-Type") == nil {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
        }
        return try await perform(request)
    }

    /// Explicit multipart upload for a *verified* server route.
    /// Callers must obtain a deliberate user action before invoking this;
    /// nothing in the app calls it automatically.
    func uploadMultipart(
        path: String,
        fileData: Data,
        fileName: String,
        fieldName: String,
        mimeType: String = "application/octet-stream",
        fields: [String: String] = [:],
        timeout: TimeInterval = 120
    ) async throws -> SaveServerResponse {
        let url = try endpointURL(path: path)
        let boundary = "MOATH-\(UUID().uuidString)"
        var body = Data()

        for name in fields.keys.sorted() {
            guard let value = fields[name] else { continue }
            body.appendUTF8("--\(boundary)\r\n")
            body.appendUTF8("Content-Disposition: form-data; name=\"\(Self.headerSafe(name))\"\r\n\r\n")
            body.appendUTF8(value)
            body.appendUTF8("\r\n")
        }

        body.appendUTF8("--\(boundary)\r\n")
        body.appendUTF8(
            "Content-Disposition: form-data; name=\"\(Self.headerSafe(fieldName))\"; " +
            "filename=\"\(Self.headerSafe(fileName))\"\r\n"
        )
        body.appendUTF8("Content-Type: \(mimeType)\r\n\r\n")
        body.append(fileData)
        body.appendUTF8("\r\n--\(boundary)--\r\n")

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpBody = body
        request.setValue("multipart/form-data; boundary=\(boundary)",
                         forHTTPHeaderField: "Content-Type")
        applyAPIKey(to: &request)
        return try await perform(request)
    }

    func download(path: String, timeout: TimeInterval = 120) async throws -> SaveServerResponse {
        try await request(path: path, method: "GET", timeout: timeout)
    }

    // MARK: - Real Companion Server API v1

    func health() async throws -> CompanionHealth {
        try await decode(CompanionHealth.self,
                         from: request(path: "/health", timeout: 10))
    }

    func checkHealth() async -> Bool {
        (try? await health())?.status == "ok"
    }

    func engineStatus() async throws -> CompanionEngineStatus {
        try await decode(CompanionEngineStatus.self,
                         from: request(path: "/api/v1/engine/status", timeout: 15))
    }

    func listBackups() async throws -> [CompanionBackupInfo] {
        try await decode([CompanionBackupInfo].self,
                         from: request(path: "/api/v1/backups", timeout: 30))
    }

    /// POST /api/v1/saves/inspect — reference MSE1/JSON adapter.
    func inspectSave(data: Data,
                     filename: String,
                     userApprovedUpload: Bool) async throws -> CompanionSaveSummary {
        try requireUploadConsent(userApprovedUpload)
        return try await decode(
            CompanionSaveSummary.self,
            from: uploadMultipart(path: "/api/v1/saves/inspect",
                                  fileData: data,
                                  fileName: filename,
                                  fieldName: "file")
        )
    }

    /// POST /api/v1/saves/edit, then downloads and verifies the edited copy.
    func editSaveAndDownloadCopy(
        data: Data,
        filename: String,
        edits: CompanionEditPayload,
        userApprovedUpload: Bool
    ) async throws -> (result: CompanionEditResult, editedData: Data) {
        try requireUploadConsent(userApprovedUpload)
        let result = try await decode(
            CompanionEditResult.self,
            from: uploadMultipart(path: "/api/v1/saves/edit",
                                  fileData: data,
                                  fileName: filename,
                                  fieldName: "file",
                                  fields: ["edits_json": try jsonString(edits)])
        )
        let edited = try await downloadVerifiedArtifact(
            relativePath: result.download_url,
            expectedSHA256: result.edited_sha256
        )
        return (result, edited)
    }

    /// POST /api/v1/jobs/edit (HTTP 202).
    func submitEditJob(data: Data,
                       filename: String,
                       edits: CompanionEditPayload,
                       userApprovedUpload: Bool) async throws -> CompanionJobStatus {
        try requireUploadConsent(userApprovedUpload)
        return try await decode(
            CompanionJobStatus.self,
            from: uploadMultipart(path: "/api/v1/jobs/edit",
                                  fileData: data,
                                  fileName: filename,
                                  fieldName: "file",
                                  fields: ["edits_json": try jsonString(edits)])
        )
    }

    /// GET /api/v1/jobs/{job_id}.
    func jobStatus(jobID: String) async throws -> CompanionJobStatus {
        let safeID = jobID.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-"))) ?? jobID
        return try await decode(
            CompanionJobStatus.self,
            from: request(path: "/api/v1/jobs/\(safeID)", timeout: 15)
        )
    }

    func pollJob(jobID: String,
                 maxAttempts: Int = 60,
                 delayNanoseconds: UInt64 = 1_000_000_000) async throws -> CompanionJobStatus {
        var latest = try await jobStatus(jobID: jobID)
        var attempt = 1
        while !latest.isTerminal, attempt < max(1, maxAttempts) {
            try await Task.sleep(nanoseconds: delayNanoseconds)
            latest = try await jobStatus(jobID: jobID)
            attempt += 1
        }
        return latest
    }

    /// POST /api/v1/save-garage/inspect — decrypted JSAV via mounted engine.
    func inspectSaveGarage(data: Data,
                           filename: String,
                           userApprovedUpload: Bool) async throws -> CompanionSaveGarageInspect {
        try requireUploadConsent(userApprovedUpload)
        return try await decode(
            CompanionSaveGarageInspect.self,
            from: uploadMultipart(path: "/api/v1/save-garage/inspect",
                                  fileData: data,
                                  fileName: filename,
                                  fieldName: "file")
        )
    }

    /// POST /api/v1/save-garage/money/patch, then verified download.
    func patchSaveGarageMoneyAndDownloadCopy(
        data: Data,
        filename: String,
        changes: [CompanionMoneyChange],
        userApprovedUpload: Bool
    ) async throws -> (result: CompanionEditResult, editedData: Data) {
        try requireUploadConsent(userApprovedUpload)
        let result = try await decode(
            CompanionEditResult.self,
            from: uploadMultipart(path: "/api/v1/save-garage/money/patch",
                                  fileData: data,
                                  fileName: filename,
                                  fieldName: "file",
                                  fields: ["changes_json": try jsonString(changes)])
        )
        let edited = try await downloadVerifiedArtifact(
            relativePath: result.download_url,
            expectedSHA256: result.edited_sha256
        )
        return (result, edited)
    }

    /// POST /api/v1/save-garage/savedit/apply, then verified download.
    func applySaveGarageSaveditAndDownloadCopy(
        data: Data,
        filename: String,
        edits: CompanionJSONValue,
        userApprovedUpload: Bool
    ) async throws -> (result: CompanionEditResult, editedData: Data) {
        try requireUploadConsent(userApprovedUpload)
        let result = try await decode(
            CompanionEditResult.self,
            from: uploadMultipart(path: "/api/v1/save-garage/savedit/apply",
                                  fileData: data,
                                  fileName: filename,
                                  fieldName: "file",
                                  fields: ["edits_json": try jsonString(edits)])
        )
        let edited = try await downloadVerifiedArtifact(
            relativePath: result.download_url,
            expectedSHA256: result.edited_sha256
        )
        return (result, edited)
    }

    /// POST /api/v1/save-garage/checklist/read.
    func readSaveGarageChecklist(data: Data,
                                 filename: String,
                                 userApprovedUpload: Bool) async throws -> CompanionChecklistResponse {
        try requireUploadConsent(userApprovedUpload)
        return try await decode(
            CompanionChecklistResponse.self,
            from: uploadMultipart(path: "/api/v1/save-garage/checklist/read",
                                  fileData: data,
                                  fileName: filename,
                                  fieldName: "file")
        )
    }

    /// POST /api/v1/save-garage/checklist/apply, then verified download.
    func applySaveGarageChecklistAndDownloadCopy(
        data: Data,
        filename: String,
        choice: CompanionJSONValue = .object([:]),
        userApprovedUpload: Bool
    ) async throws -> (result: CompanionEditResult, editedData: Data) {
        try requireUploadConsent(userApprovedUpload)
        let result = try await decode(
            CompanionEditResult.self,
            from: uploadMultipart(path: "/api/v1/save-garage/checklist/apply",
                                  fileData: data,
                                  fileName: filename,
                                  fieldName: "file",
                                  fields: ["choice_json": try jsonString(choice)])
        )
        let edited = try await downloadVerifiedArtifact(
            relativePath: result.download_url,
            expectedSHA256: result.edited_sha256
        )
        return (result, edited)
    }

    /// POST /api/v1/save-garage/garage/read.
    func readSaveGarageGarage(data: Data,
                              filename: String,
                              userApprovedUpload: Bool) async throws -> CompanionGarageResponse {
        try requireUploadConsent(userApprovedUpload)
        return try await decode(
            CompanionGarageResponse.self,
            from: uploadMultipart(path: "/api/v1/save-garage/garage/read",
                                  fileData: data,
                                  fileName: filename,
                                  fieldName: "file")
        )
    }

    /// POST /api/v1/save-garage/garage/apply, then verified download.
    func applySaveGarageGarageAndDownloadCopy(
        data: Data,
        filename: String,
        choice: CompanionJSONValue,
        userApprovedUpload: Bool
    ) async throws -> (result: CompanionEditResult, editedData: Data) {
        try requireUploadConsent(userApprovedUpload)
        let result = try await decode(
            CompanionEditResult.self,
            from: uploadMultipart(path: "/api/v1/save-garage/garage/apply",
                                  fileData: data,
                                  fileName: filename,
                                  fieldName: "file",
                                  fields: ["choice_json": try jsonString(choice)])
        )
        let edited = try await downloadVerifiedArtifact(
            relativePath: result.download_url,
            expectedSHA256: result.edited_sha256
        )
        return (result, edited)
    }

    /// POST /api/v1/save-garage/share/vehicle/read.
    func readVehicleShare(code: String? = nil,
                          file: String? = nil) async throws -> CompanionJSONValue {
        let payload = CompanionShareReadPayload(code: code, file: file)
        return try await decode(
            CompanionJSONValue.self,
            from: request(path: "/api/v1/save-garage/share/vehicle/read",
                          method: "POST",
                          jsonBody: try JSONEncoder().encode(payload),
                          timeout: 30)
        )
    }

    /// POST /api/v1/save-garage/share/outfit/read.
    func readOutfitShare(code: String? = nil,
                         file: String? = nil) async throws -> CompanionJSONValue {
        let payload = CompanionShareReadPayload(code: code, file: file)
        return try await decode(
            CompanionJSONValue.self,
            from: request(path: "/api/v1/save-garage/share/outfit/read",
                          method: "POST",
                          jsonBody: try JSONEncoder().encode(payload),
                          timeout: 30)
        )
    }

    /// Downloads a server-returned relative artifact path. Absolute URLs are
    /// accepted only when they point back to the configured server origin;
    /// the API key is never sent to a different host.
    func downloadVerifiedArtifact(relativePath: String,
                                  expectedSHA256: String) async throws -> Data {
        let (path, queryItems) = try artifactPathAndQuery(relativePath)
        let response = try await request(path: path,
                                         method: "GET",
                                         queryItems: queryItems,
                                         timeout: 120)
        if let headerSHA = response.headers.first(where: {
            $0.key.lowercased() == "x-save-sha256"
        })?.value {
            try Self.verifySHA256(response.data, expected: headerSHA)
        }
        try Self.verifySHA256(response.data, expected: expectedSHA256)
        return response.data
    }

    private func requireUploadConsent(_ approved: Bool) throws {
        guard approved else { throw SaveServerError.consentRequired }
    }

    private func decode<T: Decodable>(_ type: T.Type,
                                      from response: SaveServerResponse) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: response.data)
        } catch {
            throw SaveServerError.invalidResponse
        }
    }

    private func jsonString<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    private func artifactPathAndQuery(_ relativePath: String) throws -> (String, [URLQueryItem]) {
        let base = try enabledBaseURL()
        let rawPath: String
        let rawQuery: String?

        if let absolute = URL(string: relativePath), absolute.scheme != nil {
            guard absolute.scheme?.lowercased() == base.scheme?.lowercased(),
                  absolute.host?.lowercased() == base.host?.lowercased(),
                  absolute.port == base.port else {
                throw SaveServerError.invalidPath(relativePath)
            }
            rawPath = absolute.path
            rawQuery = absolute.query
        } else {
            let parts = relativePath.split(separator: "?", maxSplits: 1,
                                           omittingEmptySubsequences: false)
            rawPath = String(parts.first ?? "")
            rawQuery = parts.count > 1 ? String(parts[1]) : nil
        }

        let prefix = base.path.hasSuffix("/") ? String(base.path.dropLast()) : base.path
        var path = rawPath
        if !prefix.isEmpty, path == prefix || path.hasPrefix(prefix + "/") {
            path = String(path.dropFirst(prefix.count))
            if path.isEmpty { path = "/" }
        }
        guard path.hasPrefix("/"),
              !path.contains("://"),
              !path.split(separator: "/").contains("..") else {
            throw SaveServerError.invalidPath(relativePath)
        }

        var queryItems: [URLQueryItem] = []
        if let rawQuery, !rawQuery.isEmpty {
            var components = URLComponents()
            components.query = rawQuery
            queryItems = components.queryItems ?? []
        }
        return (path, queryItems)
    }

    // MARK: - Checksums and separate-copy saving

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    @discardableResult
    static func verifySHA256(_ data: Data, expected: String) throws -> String {
        let normalized = expected.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hex = CharacterSet(charactersIn: "0123456789abcdef")
        guard normalized.count == 64,
              normalized.unicodeScalars.allSatisfy({ hex.contains($0) }) else {
            throw SaveServerError.invalidChecksum(expected)
        }
        let actual = sha256Hex(data)
        guard actual == normalized else {
            throw SaveServerError.checksumMismatch(expected: normalized, actual: actual)
        }
        return actual
    }

    /// Saves returned data as a new, separate file. Existing files are never
    /// replaced: a timestamp/counter suffix is added until the name is free.
    @discardableResult
    static func writeModifiedCopy(
        _ data: Data,
        suggestedFileName: String,
        expectedSHA256: String? = nil,
        directory: URL? = nil
    ) throws -> URL {
        if let expectedSHA256 {
            try verifySHA256(data, expected: expectedSHA256)
        }

        let folder: URL
        if let directory {
            folder = directory
        } else {
            let documents = FileManager.default.urls(for: .documentDirectory,
                                                     in: .userDomainMask)[0]
            folder = documents
                .appendingPathComponent("Exports", isDirectory: true)
                .appendingPathComponent("CompanionServer", isDirectory: true)
        }
        try FileManager.default.createDirectory(at: folder,
                                                withIntermediateDirectories: true)

        let safeName = sanitizedFileName(suggestedFileName)
        let base = (safeName as NSString).deletingPathExtension
        let ext = (safeName as NSString).pathExtension

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())

        var attempt = 0
        while true {
            let suffix = attempt == 0 ? stamp : "\(stamp)-\(attempt)"
            let candidateName = ext.isEmpty ? "\(base)-modified-\(suffix)"
                                            : "\(base)-modified-\(suffix).\(ext)"
            let candidate = folder.appendingPathComponent(candidateName)
            if !FileManager.default.fileExists(atPath: candidate.path) {
                try data.write(to: candidate, options: [.atomic])
                return candidate
            }
            attempt += 1
        }
    }

    private func applyAPIKey(to request: inout URLRequest) {
        let key = configuration.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let key, !key.isEmpty {
            request.setValue(key, forHTTPHeaderField: "X-API-Key")
        }
    }

    // MARK: - Internals

    private func enabledBaseURL() throws -> URL {
        guard configuration.isEnabled else {
            throw SaveServerError.disabled
        }
        return try configuration.validatedBaseURL()
    }

    private func endpointURL(path: String,
                             queryItems: [URLQueryItem] = []) throws -> URL {
        let base = try enabledBaseURL()
        guard path.hasPrefix("/"),
              !path.contains("://"),
              !path.split(separator: "/").contains("..") else {
            throw SaveServerError.invalidPath(path)
        }
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw SaveServerError.invalidAddress("تعذّر قراءة عنوان السيرفر.")
        }
        let prefix = components.path.hasSuffix("/")
            ? String(components.path.dropLast())
            : components.path
        components.path = prefix + path
        components.queryItems = queryItems.isEmpty ? nil : queryItems
        guard let url = components.url else {
            throw SaveServerError.invalidPath(path)
        }
        return url
    }

    private func perform(_ request: URLRequest) async throws -> SaveServerResponse {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw SaveServerError.invalidResponse
            }
            guard (200...299).contains(http.statusCode) else {
                let body = String(decoding: data.prefix(1_024), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                throw SaveServerError.httpStatus(http.statusCode, body)
            }
            var headers: [String: String] = [:]
            for (name, value) in http.allHeaderFields {
                headers[String(describing: name)] = String(describing: value)
            }
            return SaveServerResponse(data: data,
                                      statusCode: http.statusCode,
                                      headers: headers)
        } catch let error as SaveServerError {
            throw error
        } catch {
            throw Self.mapTransportError(error)
        }
    }

    private static func mapTransportError(_ error: Error) -> SaveServerError {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut:
                return .transport("انتهت مهلة الاتصال. تأكد أن السيرفر يعمل وأن الجهازين على الشبكة نفسها.")
            case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
                return .transport("لم يتم العثور على السيرفر أو رفض الاتصال. تحقق من IP والمنفذ وتشغيل السيرفر.")
            case .notConnectedToInternet, .networkConnectionLost:
                return .transport("الشبكة غير متاحة أو انقطع الاتصال أثناء الطلب.")
            case .secureConnectionFailed, .serverCertificateUntrusted,
                 .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
                 .serverCertificateNotYetValid:
                return .transport("فشل التحقق من اتصال HTTPS/الشهادة.")
            case .appTransportSecurityRequiresSecureConnection:
                return .transport("iOS منع HTTP لهذا العنوان. استخدم عنوان شبكة محلية أو HTTPS.")
            default:
                return .transport("\(urlError.localizedDescription) (URLError \(urlError.code.rawValue))")
            }
        }
        return .transport(error.localizedDescription)
    }

    private static func headerSafe(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\"", with: "_")
            .replacingOccurrences(of: "\r", with: "_")
            .replacingOccurrences(of: "\n", with: "_")
    }

    private static func sanitizedFileName(_ value: String) -> String {
        let last = (value as NSString).lastPathComponent
        let cleaned = last
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty || cleaned == "." || cleaned == ".."
            ? "modified-save.bin"
            : cleaned
    }
}

private extension Data {
    mutating func appendUTF8(_ string: String) {
        append(Data(string.utf8))
    }
}
