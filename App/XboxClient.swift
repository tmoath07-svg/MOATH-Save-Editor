import Foundation
import Combine
import CryptoKit
import Security
import AuthenticationServices
import UIKit

// MARK: - الأنواع العامة

struct XboxSession: Sendable {
    let uhs: String
    let xuid: String
    let gamertag: String
    let xstsToken: String
    var identitySummary: String = "unknown"
    /// وصل TitleToken فعلياً (SISU ناجح أو مسار منفصل). هذا وحده
    /// بوابة الرفع؛ غياب dty من DisplayClaims لا يمنع تجربة lock،
    /// لأن claims المعروضة لا تعكس بالضرورة هوية الجهاز داخل التوكن.
    var hasTitleToken: Bool = false
}

struct SaveContainer: Identifiable, Sendable {
    let id: String          // fileName
    let displayName: String
    let size: Int
    let etag: String?
    let clientFileTime: String?
}

struct DownloadedSave: Sendable {
    let container: SaveContainer
    let atoms: [String: Data]       // name -> bytes
    let manifest: [String: String]  // name -> atomGUID (عارٍ، بدون ",binary")
}

enum XboxError: Error, LocalizedError {
    case http(stage: String, status: Int, code: String?)
    case network(stage: String, code: Int)
    case message(String)

    /// أخطاء شبكة عابرة تستحق إعادة المحاولة بدل إنهاء العملية.
    var isTransientNetwork: Bool {
        guard case .network(_, let code) = self else { return false }
        return [
            NSURLErrorNetworkConnectionLost,   // -1005
            NSURLErrorTimedOut,                // -1001
            NSURLErrorNotConnectedToInternet,  // -1009
            NSURLErrorCannotConnectToHost,     // -1004
            NSURLErrorCannotFindHost,          // -1003
            NSURLErrorDNSLookupFailed,         // -1006
            NSURLErrorSecureConnectionFailed,  // -1200
            NSURLErrorResourceUnavailable      // -1008
        ].contains(code)
    }

    var errorDescription: String? {
        switch self {
        case .http(let stage, let status, let code):
            var text = "فشل \(stage): HTTP \(status)"
            if let code, !code.isEmpty {
                text += " (\(code))"
            }
            if code == "2016" {
                text += " — Xbox رفض الكتابة برمز 2016 (Platform restriction). تسجيل الدخول وTitleToken نجحا؛ هذا العميل يرسل Connected Storage مباشرة ولا يستخدم وسيط Xbox app على Windows. لن تفيد إعادة التوقيع أو تسجيل الدخول. لم يُنشأ قفل، وتم إيقاف إعادة المحاولة."
                return text
            }
            switch status {
            case 401, 403:
                text += " — الجلسة مرفوضة أو منتهية، جرّب تسجيل الخروج ثم الدخول من جديد"
            case 404:
                text += " — غير موجود على الخادم"
            case 409, 412:
                text += " — تعارض: تغيّرت البيانات على الخادم، أعد التنزيل قبل الرفع"
            case 429:
                text += " — طلبات كثيرة، انتظر قليلاً ثم حاول مرة أخرى"
            default:
                break
            }
            return text
        case .network(let stage, let code):
            return "خطأ شبكة في \(stage) (رمز \(code))، تحقق من الاتصال وحاول من جديد"
        case .message(let text):
            return text
        }
    }
}

// MARK: - Keychain

/// مساعد Keychain بسيط لتخزين refresh token ومفتاح PoP.
/// القيم لا تُسجَّل في DiagLog أبداً.
private enum KeychainStore {
    private static let service = "com.moath.saveeditor.xbox"

    static func set(_ data: Data, account: String) -> Bool {
        delete(account: account)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: data
        ]
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    static func get(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else {
            return nil
        }
        return item as? Data
    }

    @discardableResult
    static func delete(account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

// MARK: - XboxClient

@MainActor
final class XboxClient: ObservableObject {
    @Published var userCode: String?
    @Published var verificationURL: URL?
    @Published var session: XboxSession?
    @Published var busy: Bool = false
    @Published var statusText: String = "غير مسجّل الدخول"

    // هوية Minecraft Java على Win32 كما في prismarine-auth (Titles.
    // MinecraftJava + deviceType Win32، تدفق sisu مثبت هناك). العميل
    // السابق 000000004c12ae6f هو XboxAppIOS ويتطلب DeviceType=iOS؛
    // خلطه مع Win32 جعل SISU authorize يرد 401 رغم اكتمال OAuth.
    private let clientID = "00000000402b5328"
    private let redirectURI = "ms-xal-00000000402b5328://auth"
    private let deviceVersion = "10.0.22621.4196"
    private let xalUA = "XAL GRTS 2024.02.20240220.000"
    private let scope = "service::user.auth.xboxlive.com::MBI_SSL"
    private let scid = "00000000-0000-0000-0000-00007952987a"
    private let pfn = "RockstarGamesInc.28872443D20A7_k2ss7vbb13xte"
    private let browserUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"

    private let refreshTokenAccount = "refresh-token-mcjava-win32-v4"  // refresh مربوط بالعميل؛ القديم لعميل Android
    private let popKeyAccount = "pop-p256-private-raw"
    private let pendingLockDefaultsKey = "xbox.pendingLockExt.v1"

    private let urlSession: URLSession
    private var popKey: P256.Signing.PrivateKey?
    /// مرجع قوي لجلسة نافذة الدخول: ASWebAuthenticationSession يجب أن
    /// تبقى حية حتى completion، وإلا ألغاها النظام فور خروج الدالة
    /// وأُغلقت النافذة تلقائياً بعد ثوانٍ (سبب إغلاق بناء #32).
    private var activeWebAuthSession: ASWebAuthenticationSession?

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 600
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = true
        urlSession = URLSession(configuration: config)
    }

    private var log: DiagLog { DiagLog.shared }

    // MARK: تسجيل الدخول والخروج

    /// تسجيل دخول كامل: تجديد صامت من refresh token إن وجد، وإلا device code،
    /// ثم DeviceToken (موقّع PoP) وUserToken وXSTS.
    func signIn() async throws {
        guard !busy else {
            throw XboxError.message("عملية جارية بالفعل، انتظر انتهاءها")
        }
        busy = true
        defer {
            busy = false
            userCode = nil
            verificationURL = nil
        }
        do {
            statusText = "جارٍ تسجيل الدخول…"
            let newSession: XboxSession
            if let refreshed = await trySilentRefresh() {
                // تجديد صامت: جرّب SISU authorize بلا جلسة أولاً، وإن رفض
                // الخادم فالتدفق التفاعلي الكامل هو الطريق الموثق.
                if let silent = try? await exchangeForXSTS(accessToken: refreshed, sisuSessionID: nil) {
                    newSession = silent
                } else {
                    log.log("auth-sisu", "فشل SISU الصامت، بدء تدفق SISU التفاعلي الكامل")
                    newSession = try await interactiveSISUFlow()
                }
            } else {
                newSession = try await interactiveSISUFlow()
            }
            session = newSession
            statusText = "مسجّل الدخول: \(newSession.gamertag)"
            log.log("auth", "اكتمل تسجيل الدخول (\(newSession.gamertag))")
            if UserDefaults.standard.string(forKey: pendingLockDefaultsKey) != nil {
                log.log("lock", "تنبيه: يوجد قفل سابق لم يُحرَّر (ربما انقطع رفع سابق)")
            }
        } catch {
            statusText = (error as? LocalizedError)?.errorDescription ?? "فشل تسجيل الدخول"
            log.log("auth", "فشل تسجيل الدخول: \(statusText)")
            throw error
        }
    }

    func signOut() {
        session = nil
        userCode = nil
        verificationURL = nil
        KeychainStore.delete(account: refreshTokenAccount)
        KeychainStore.delete(account: "refresh-token")
        statusText = "غير مسجّل الدخول"
        log.log("auth", "تم تسجيل الخروج وحذف refresh token")
    }

    /// محاولة تجديد صامت. ترجع nil عند أي فشل لتسقط العملية إلى device code.
    private func trySilentRefresh() async -> String? {
        guard let data = KeychainStore.get(account: refreshTokenAccount),
              let refreshToken = String(data: data, encoding: .utf8),
              !refreshToken.isEmpty else {
            log.log("auth-refresh", "لا يوجد refresh token محفوظ")
            return nil
        }
        do {
            let result = try await postForm(
                stage: "auth-refresh",
                urlString: "https://login.live.com/oauth20_token.srf",
                fields: [
                    ("client_id", clientID),
                    ("grant_type", "refresh_token"),
                    ("refresh_token", refreshToken),
                    ("scope", scope)
                ]
            )
            guard (200..<300).contains(result.status),
                  let json = parseObject(result.data),
                  let accessToken = json["access_token"] as? String,
                  !accessToken.isEmpty else {
                log.log("auth-refresh", "فشل التجديد الصامت (HTTP \(result.status))، سنستخدم رمز الجهاز")
                if result.status == 400 || result.status == 401 {
                    KeychainStore.delete(account: refreshTokenAccount)
                }
                return nil
            }
            saveRefreshToken(from: json)
            log.log("auth-refresh", "نجح التجديد الصامت")
            return accessToken
        } catch {
            log.log("auth-refresh", "تعذّر التجديد الصامت، سنستخدم رمز الجهاز")
            return nil
        }
    }

    /// تدفق device code كاملاً حتى الحصول على access token.
    private func deviceCodeFlow() async throws -> String {
        let start = try await postForm(
            stage: "auth-device-code",
            urlString: "https://login.live.com/oauth20_connect.srf",
            fields: [
                ("client_id", clientID),
                ("scope", scope),
                ("response_type", "device_code")
            ]
        )
        try requireSuccess(stage: "auth-device-code", result: start)
        guard let json = parseObject(start.data),
              let deviceCode = json["device_code"] as? String, !deviceCode.isEmpty,
              let code = json["user_code"] as? String, !code.isEmpty,
              let verification = json["verification_uri"] as? String,
              let verificationURLValue = URL(string: verification) else {
            throw XboxError.message("رد رمز الجهاز ناقص من خادم تسجيل الدخول")
        }
        var interval = max(1, intValue(json["interval"]) ?? 5)
        let expiresIn = max(30, intValue(json["expires_in"]) ?? 900)
        let deadline = Date().addingTimeInterval(TimeInterval(expiresIn))

        userCode = code
        verificationURL = verificationURLValue
        statusText = "افتح رابط التحقق وأدخل الرمز المعروض"
        log.log("auth-device-code", "بانتظار موافقة المستخدم (مهلة \(expiresIn) ثانية)")

        var attempt = 0
        var consecutiveNetworkFailures = 0
        while Date() < deadline {
            try Task.checkCancellation()
            // انتظار الفاصل الذي حدده الخادم، مع backoff عند فشل شبكة عابر
            // (مثلاً رجوع المستخدم من المتصفح بعد إدخال الرمز وانقطاع -1005).
            let backoff = min(30, interval * (1 << min(consecutiveNetworkFailures, 3)))
            try await Task.sleep(nanoseconds: UInt64(backoff) * 1_000_000_000)
            attempt += 1
            let poll: HTTPResult
            do {
                poll = try await postForm(
                    stage: "auth-poll",
                    urlString: "https://login.live.com/oauth20_token.srf",
                    fields: [
                        ("client_id", clientID),
                        ("grant_type", "urn:ietf:params:oauth:grant-type:device_code"),
                        ("device_code", deviceCode)
                    ]
                )
            } catch let error as XboxError where error.isTransientNetwork {
                consecutiveNetworkFailures += 1
                log.log("auth-poll", "محاولة \(attempt): انقطاع شبكة عابر (\(error.errorDescription ?? ""))، إعادة المحاولة تلقائياً (\(consecutiveNetworkFailures))")
                statusText = "انقطع الاتصال لحظة، نعيد المحاولة تلقائياً… أدخل الرمز إن لم تفعل بعد"
                continue
            }
            consecutiveNetworkFailures = 0
            guard let pollJSON = parseObject(poll.data) else {
                if poll.status >= 500 || poll.status == 429 {
                    log.log("auth-poll", "محاولة \(attempt): رد غير مفهوم HTTP \(poll.status)، إعادة المحاولة")
                    continue
                }
                throw XboxError.http(stage: "auth-poll", status: poll.status, code: nil)
            }
            if let accessToken = pollJSON["access_token"] as? String, !accessToken.isEmpty {
                saveRefreshToken(from: pollJSON)
                log.log("auth-poll", "تمت الموافقة واستلام access token")
                return accessToken
            }
            let errorCode = (pollJSON["error"] as? String) ?? ""
            switch errorCode {
            case "authorization_pending":
                statusText = "افتح رابط التحقق وأدخل الرمز المعروض"
                continue
            case "slow_down":
                interval += 5
                log.log("auth-poll", "طلب الخادم الإبطاء، الفاصل الآن \(interval) ثانية")
                continue
            case "authorization_declined":
                throw XboxError.message("رفضت طلب تسجيل الدخول من صفحة التحقق")
            case "expired_token", "code_expired":
                throw XboxError.message("انتهت صلاحية رمز الجهاز، حاول تسجيل الدخول من جديد")
            case "bad_verification_code":
                throw XboxError.message("رمز التحقق غير صحيح")
            default:
                if poll.status >= 500 || poll.status == 429 {
                    log.log("auth-poll", "محاولة \(attempt): خطأ خادم HTTP \(poll.status) (\(errorCode))، إعادة المحاولة")
                    continue
                }
                throw XboxError.http(
                    stage: "auth-poll",
                    status: poll.status,
                    code: sanitizedCode(errorCode)
                )
            }
        }
        throw XboxError.message("انتهت مهلة إدخال رمز الجهاز")
    }

    private func saveRefreshToken(from json: [String: Any]) {
        guard let refreshToken = json["refresh_token"] as? String, !refreshToken.isEmpty else {
            return
        }
        if KeychainStore.set(Data(refreshToken.utf8), account: refreshTokenAccount) {
            log.log("auth", "حُفظ refresh token في Keychain")
        } else {
            log.log("auth", "تعذّر حفظ refresh token في Keychain")
        }
    }

    // MARK: تبادل التوكنات (Device / User / XSTS)

    private func exchangeForXSTS(accessToken: String, sisuSessionID: String?) async throws -> XboxSession {
        let deviceToken = try await fetchDeviceToken()
        do {
            return try await fetchSISUSession(accessToken: accessToken, deviceToken: deviceToken, sessionID: sisuSessionID)
        } catch {
            log.log("auth-sisu", "تعذّر SISU authorize، تجربة مسار User+Title+Device المنفصل")
        }
        let userToken = try await fetchUserToken(accessToken: accessToken)
        let titleToken = try? await fetchTitleToken(accessToken: accessToken, deviceToken: deviceToken)
        if titleToken == nil {
            log.log("auth-title", "تعذّر TitleToken أيضاً؛ الجلسة ستكون ناقصة الهوية والرفع سيُمنع")
        }

        statusText = "جارٍ الحصول على جلسة Xbox…"
        let body: [String: Any] = [
            "RelyingParty": "http://xboxlive.com",
            "TokenType": "JWT",
            "Properties": {
                var props: [String: Any] = [
                    "SandboxId": "RETAIL",
                    "UserTokens": [userToken],
                    "DeviceToken": deviceToken
                ]
                if let titleToken { props["TitleToken"] = titleToken }
                return props
            }()
        ]
        let result = try await postJSON(
            stage: "auth-xsts",
            urlString: "https://xsts.auth.xboxlive.com/xsts/authorize",
            body: body,
            extraHeaders: ["x-xbl-contract-version": "1"],
            signWithAuthorization: ""
        )
        if !(200..<300).contains(result.status) {
            if let json = parseObject(result.data),
               let xerr = int64Value(json["XErr"]) ?? int64Value(json["xerr"]) {
                throw XboxError.message(xstsErrorMessage(xerr))
            }
            try requireSuccess(stage: "auth-xsts", result: result)
        }
        guard let json = parseObject(result.data),
              let token = json["Token"] as? String, !token.isEmpty,
              let claims = json["DisplayClaims"] as? [String: Any],
              let xui = claims["xui"] as? [[String: Any]],
              let first = xui.first,
              let uhs = first["uhs"] as? String, !uhs.isEmpty,
              let xuid = first["xid"] as? String, !xuid.isEmpty else {
            throw XboxError.message("رد XSTS ناقص (لا توكن أو لا مطالبات عرض)")
        }
        let gamertag = (first["gtg"] as? String) ?? ""
        let summary = claimsSummary(claims)
        log.log("auth-xsts", "تم الحصول على جلسة XSTS؛ \(summary)")
        return XboxSession(uhs: uhs, xuid: xuid, gamertag: gamertag, xstsToken: token, identitySummary: "fallback titleToken=\(titleToken != nil) \(summary)", hasTitleToken: titleToken != nil)
    }


    private func fetchSISUSession(accessToken: String, deviceToken: String, sessionID: String?) async throws -> XboxSession {
        statusText = "جارٍ الحصول على جلسة Xbox عبر SISU…"
        let key = try proofOfPossessionKey()
        // صيغة XAL الدقيقة: بلا RelyingParty/UseModernGamertag، ومع
        // SessionId القادم من /authenticate في التدفق التفاعلي.
        var body: [String: Any] = [
            "AccessToken": "t=\(accessToken)",
            "AppId": clientID,
            "DeviceToken": deviceToken,
            "Sandbox": "RETAIL",
            "UseModernGamertag": true,
            "SiteName": "user.auth.xboxlive.com",
            "RelyingParty": "http://xboxlive.com",
            "ProofKey": try proofKeyJWK(key)
        ]
        if let sessionID { body["SessionId"] = sessionID }
        // xal/xcloud/prismarine لا ترسل x-xbl-contract-version إلى
        // /authorize (فقط MS-CV)؛ إرسالها عندنا كان فرقاً عن المرجع.
        log.log("auth-sisu", "طلب authorize حقول=[\(body.keys.sorted().joined(separator: ","))] ترويسات=[Accept,Content-Type,MS-CV,Signature,User-Agent] sessionId=\(sessionID != nil)")
        let result = try await postJSON(
            stage: "auth-sisu",
            urlString: "https://sisu.xboxlive.com/authorize",
            body: body,
            extraHeaders: ["MS-CV": makeMSCV()],
            signWithAuthorization: ""
        )
        try requireSuccess(stage: "auth-sisu", result: result)
        guard let json = parseObject(result.data),
              let auth = json["AuthorizationToken"] as? [String: Any],
              let token = auth["Token"] as? String, !token.isEmpty,
              let claims = auth["DisplayClaims"] as? [String: Any],
              let xui = claims["xui"] as? [[String: Any]], let first = xui.first,
              let uhs = first["uhs"] as? String, !uhs.isEmpty,
              let xuid = first["xid"] as? String, !xuid.isEmpty else {
            throw XboxError.message("رد SISU ناقص (لا AuthorizationToken أو مطالبات)")
        }
        let summary = claimsSummary(claims)
        // استخراج التوكنات كنصوص: كل منها قاموس فيه Token (وDeviceToken
        // قد يأتي نصاً). وجود TitleToken بنص غير فارغ هو بوابة الرفع.
        func tokenString(_ value: Any?) -> String? {
            if let s = value as? String, !s.isEmpty { return s }
            if let dict = value as? [String: Any],
               let s = dict["Token"] as? String, !s.isEmpty { return s }
            return nil
        }
        let titleTokenString = tokenString(json["TitleToken"])
        let userTokenString = tokenString(json["UserToken"])
        let deviceTokenString = tokenString(json["DeviceToken"]) ?? deviceToken
        let hasTitle = titleTokenString != nil
        let hasUser = userTokenString != nil
        let titleSummary = ((json["TitleToken"] as? [String: Any])?["DisplayClaims"] as? [String: Any]).map(claimsSummary) ?? "none"
        log.log("auth-sisu", "نجح SISU؛ topKeys=[\(json.keys.sorted().joined(separator: ","))] hasTitleToken=\(hasTitle) hasUserToken=\(hasUser) authClaims{\(summary)} titleClaims{\(titleSummary)}")
        // مقارنة اختيارية: XSTS إضافي من User+Title+Device لمعرفة هل
        // تظهر claims جهاز (dty) هناك. لا يحجب الجلسة ولا الرفع؛
        // AuthorizationToken من SISU هو توكن XSTS نفسه (xal:
        // authorization_token: XSTSToken) ويُستخدم في ترويسة
        // Authorization بصيغة XBL3.0 x=<uhs>;<token> لطلبات titlestorage.
        if let userTokenString, let titleTokenString {
            do {
                let compare = try await fetchXSTSClaimsSummary(
                    userToken: userTokenString,
                    titleToken: titleTokenString,
                    deviceToken: deviceTokenString
                )
                log.log("auth-xsts-compare", "XSTS من User+Title+Device: \(compare)")
            } catch {
                log.log("auth-xsts-compare", "تعذّرت المقارنة (لا تحجب الرفع): \((error as? LocalizedError)?.errorDescription ?? "\(error)")")
            }
        }
        return XboxSession(uhs: uhs, xuid: xuid,
                           gamertag: (first["gtg"] as? String) ?? "", xstsToken: token,
                           identitySummary: "sisu titleToken=\(hasTitle) auth{\(summary)} title{\(titleSummary)}",
                           hasTitleToken: hasTitle)
    }

    /// XSTS إضافي للمقارنة فقط (User+Title+Device): يعيد ملخص claims
    /// آمناً للسجل، ولا يُستخدم توكنه ولا يحجب الرفع عند فشله.
    private func fetchXSTSClaimsSummary(userToken: String, titleToken: String, deviceToken: String) async throws -> String {
        let body: [String: Any] = [
            "RelyingParty": "http://xboxlive.com",
            "TokenType": "JWT",
            "Properties": [
                "SandboxId": "RETAIL",
                "UserTokens": [userToken],
                "TitleToken": titleToken,
                "DeviceToken": deviceToken
            ]
        ]
        let result = try await postJSON(
            stage: "auth-xsts-compare",
            urlString: "https://xsts.auth.xboxlive.com/xsts/authorize",
            body: body,
            extraHeaders: ["x-xbl-contract-version": "1"],
            signWithAuthorization: ""
        )
        try requireSuccess(stage: "auth-xsts-compare", result: result)
        guard let json = parseObject(result.data),
              let claims = json["DisplayClaims"] as? [String: Any] else {
            throw XboxError.message("رد XSTS المقارن ناقص")
        }
        return claimsSummary(claims)
    }

    /// تدفق SISU الكامل كما تنفذه مكتبات XAL: DeviceToken ثم
    /// /authenticate (AppId+TitleId+RedirectUri+PKCE) للحصول على
    /// MsaOauthRedirect وX-SessionId، ثم OAuth داخل التطبيق، ثم
    /// تبادل الكود، ثم /authorize مع SessionId.
    private func interactiveSISUFlow() async throws -> XboxSession {
        let deviceToken = try await fetchDeviceToken()
        let verifier = base64URL(Data((0..<32).map { _ in UInt8.random(in: 0...255) }))
        let challenge = base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let state = UUID().uuidString
        statusText = "جارٍ بدء جلسة SISU…"
        let authBody: [String: Any] = [
            "AppId": clientID,
            "RedirectUri": redirectURI,
            "DeviceToken": deviceToken,
            "Sandbox": "RETAIL",
            "TokenType": "code",
            "Offers": [scope],
            "Query": [
                // display=none يعني دخولاً صامتاً: الخادم يعيد التوجيه
                // فوراً بـaccess_denied إن لم توجد جلسة صالحة، فتُغلق
                // النافذة بعد ثوانٍ دون أن يرى المستخدم صفحة الدخول.
                // التفاعلي الصحيح كما في تدفقات XAL هو touch.
                "display": "touch",
                "code_challenge": challenge,
                "code_challenge_method": "S256",
                "state": state
            ]
        ]
        let authResult = try await postJSON(
            stage: "auth-sisu-authenticate",
            urlString: "https://sisu.xboxlive.com/authenticate",
            body: authBody,
            extraHeaders: ["x-xbl-contract-version": "1"],
            signWithAuthorization: ""
        )
        try requireSuccess(stage: "auth-sisu-authenticate", result: authResult)
        guard let authJSON = parseObject(authResult.data),
              let redirect = authJSON["MsaOauthRedirect"] as? String,
              let redirectURL = URL(string: redirect),
              let sessionID = authResult.headers["x-sessionid"], !sessionID.isEmpty else {
            throw XboxError.message("رد SISU authenticate ناقص (لا رابط دخول أو لا SessionId)")
        }
        log.log("auth-sisu-authenticate", "بدأت جلسة SISU؛ بانتظار دخول مايكروسوفت داخل التطبيق")
        statusText = "سجّل الدخول في نافذة مايكروسوفت…"
        let callback: URL
        do {
            callback = try await webAuthSession(url: redirectURL)
        } catch {
            // مسار بديل واضح: نافذة الدخول فشلت/أُغلقت، نكمل برمز
            // الجهاز (نفس العميل) ثم SISU authorize مع SessionId.
            log.log("auth-web", "فشلت نافذة الدخول (\(error.localizedDescription))، التحويل لرمز الجهاز كمسار بديل")
            statusText = "تعذّرت نافذة الدخول، أكمل برمز الجهاز المعروض"
            let accessToken = try await deviceCodeFlow()
            return try await exchangeForXSTS(accessToken: accessToken, sisuSessionID: sessionID)
        }
        guard let components = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              let code = components.queryItems?.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems
            let err = items?.first(where: { $0.name == "error" })?.value ?? "unknown"
            let desc = items?.first(where: { $0.name == "error_description" })?.value ?? ""
            log.log("auth-web", "رجع callback من الخادم بلا رمز: error=\(err) description=\(String(desc.prefix(160))) — تحويل لرمز الجهاز كمسار بديل")
            statusText = "رفض الخادم نافذة الدخول (\(err))، أكمل برمز الجهاز المعروض"
            let accessToken = try await deviceCodeFlow()
            return try await exchangeForXSTS(accessToken: accessToken, sisuSessionID: sessionID)
        }
        if let returnedState = components.queryItems?.first(where: { $0.name == "state" })?.value,
           returnedState != state {
            throw XboxError.message("حالة OAuth غير متطابقة، أعد تسجيل الدخول")
        }
        let tokenResult = try await postForm(
            stage: "auth-oauth-code",
            urlString: "https://login.live.com/oauth20_token.srf",
            fields: [
                ("client_id", clientID),
                ("grant_type", "authorization_code"),
                ("code", code),
                ("redirect_uri", redirectURI),
                ("code_verifier", verifier),
                ("scope", scope)
            ]
        )
        try requireSuccess(stage: "auth-oauth-code", result: tokenResult)
        guard let tokenJSON = parseObject(tokenResult.data),
              let accessToken = tokenJSON["access_token"] as? String, !accessToken.isEmpty else {
            throw XboxError.message("رد تبادل رمز OAuth ناقص")
        }
        saveRefreshToken(from: tokenJSON)
        log.log("auth-oauth-code", "تم تبادل رمز OAuth؛ الآن SISU authorize مع SessionId")
        return try await fetchSISUSession(accessToken: accessToken, deviceToken: deviceToken, sessionID: sessionID)
    }

    /// نافذة دخول مايكروسوفت داخل التطبيق تلتقط redirect بـscheme XAL.
    /// ASWebAuthenticationSession لا تحتاج تسجيل scheme في Info.plist
    /// (النظام يعترض callbackURLScheme بنفسه)، لكنها تحتاج مرجعاً قوياً
    /// طوال عمرها: متغير محلي يُحرَّر عند خروج الدالة فيلغي النظام
    /// الجلسة وتُغلق النافذة تلقائياً — نحتفظ بها في activeWebAuthSession.
    private func webAuthSession(url: URL) async throws -> URL {
        let scheme = "ms-xal-\(clientID)"
        let started = Date()
        log.log("auth-web", "فتح نافذة الدخول؛ callbackScheme=\(scheme) redirectURI=\(redirectURI) host=\(url.host ?? "?")")
        return try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            func finish(_ result: Result<URL, Error>) {
                guard !resumed else { return }
                resumed = true
                Task { @MainActor in self.activeWebAuthSession = nil }
                continuation.resume(with: result)
            }
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { callbackURL, error in
                let elapsed = String(format: "%.1f", Date().timeIntervalSince(started))
                if let callbackURL {
                    // سجل آمن: scheme/host/path وأسماء المعاملات فقط،
                    // بلا قيم code/state.
                    let items = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
                    let names = items.map(\.name).sorted().joined(separator: ",")
                    let err = items.first(where: { $0.name == "error" })?.value ?? "none"
                    Task { @MainActor in
                        self.log.log("auth-web", "وصل callback بعد \(elapsed) ثانية: scheme=\(callbackURL.scheme ?? "?") host=\(callbackURL.host ?? "?") path=\(callbackURL.path) params=[\(names)] error=\(err)")
                    }
                    finish(.success(callbackURL))
                } else if let error {
                    let ns = error as NSError
                    let canceled = ns.domain == ASWebAuthenticationSessionErrorDomain
                        && ns.code == ASWebAuthenticationSessionError.canceledLogin.rawValue
                    Task { @MainActor in
                        self.log.log("auth-web", "انتهت النافذة بخطأ بعد \(elapsed) ثانية: domain=\(ns.domain) code=\(ns.code) canceledByUser=\(canceled) desc=\(String(ns.localizedDescription.prefix(160)))")
                    }
                    if canceled {
                        finish(.failure(XboxError.message("أُغلقت نافذة الدخول (إلغاء من النظام أو المستخدم)")))
                    } else {
                        finish(.failure(XboxError.message("فشلت نافذة الدخول: \(ns.domain) (\(ns.code)) \(ns.localizedDescription)")))
                    }
                } else {
                    Task { @MainActor in
                        self.log.log("auth-web", "انتهت النافذة بلا callback ولا خطأ بعد \(elapsed) ثانية")
                    }
                    finish(.failure(XboxError.message("نافذة الدخول انتهت بلا نتيجة")))
                }
            }
            session.presentationContextProvider = WebAuthPresenter.shared
            session.prefersEphemeralWebBrowserSession = false
            activeWebAuthSession = session
            if !session.start() {
                log.log("auth-web", "session.start() رجعت false؛ تعذّر عرض النافذة")
                finish(.failure(XboxError.message("تعذّر فتح نافذة تسجيل الدخول")))
            }
        }
    }

    /// TitleToken منفصل (XAST) كما في XAL get_title_token.
    private func fetchTitleToken(accessToken: String, deviceToken: String) async throws -> String {
        let key = try proofOfPossessionKey()
        // XboxAuthNet/prismarine تضع ProofKey داخل Properties؛ غيابها
        // عندنا مرشح لرد 403 {} من title/authenticate.
        let props: [String: Any] = [
            "AuthMethod": "RPS",
            "DeviceToken": deviceToken,
            "SiteName": "user.auth.xboxlive.com",
            "RpsTicket": "t=\(accessToken)",
            "ProofKey": try proofKeyJWK(key)
        ]
        let body: [String: Any] = [
            "RelyingParty": "http://auth.xboxlive.com",
            "TokenType": "JWT",
            "Properties": props
        ]
        log.log("auth-title", "طلب title حقول=[\(body.keys.sorted().joined(separator: ","))] properties=[\(props.keys.sorted().joined(separator: ","))] ترويسات=[Accept,Content-Type,MS-CV,Signature,User-Agent,x-xbl-contract-version]")
        let result = try await postJSON(
            stage: "auth-title",
            urlString: "https://title.auth.xboxlive.com/title/authenticate",
            body: body,
            extraHeaders: ["x-xbl-contract-version": "1", "MS-CV": makeMSCV()],
            signWithAuthorization: ""
        )
        try requireSuccess(stage: "auth-title", result: result)
        guard let json = parseObject(result.data),
              let token = json["Token"] as? String, !token.isEmpty else {
            throw XboxError.message("رد TitleToken ناقص")
        }
        let claims = (json["DisplayClaims"] as? [String: Any]).map(claimsSummary) ?? "none"
        log.log("auth-title", "تم الحصول على TitleToken؛ \(claims)")
        return token
    }

    /// ملخص claims آمن للسجل: قيم هوية المنصة/العنوان فقط، بلا توكنات/XUID/uhs.
    private func claimsSummary(_ claims: [String: Any]) -> String {
        var found: [String: String] = [:]
        func walk(_ value: Any) {
            if let dict = value as? [String: Any] {
                for (k, v) in dict {
                    if ["tid", "tvr", "dty", "dvr", "sbx", "ddm", "pf", "ver"].contains(k), found[k] == nil {
                        found[k] = "\(v)"
                    }
                    walk(v)
                }
            } else if let arr = value as? [Any] {
                arr.forEach(walk)
            }
        }
        walk(claims)
        let parts = ["tid", "tvr", "dty", "dvr", "sbx", "ddm", "pf", "ver"]
            .map { "\($0)=\(found[$0] ?? "none")" }.joined(separator: " ")
        return "sections=[\(claims.keys.sorted().joined(separator: ","))] \(parts)"
    }

    private func xstsErrorMessage(_ xerr: Int64) -> String {
        switch xerr {
        case 2_148_916_233:
            return "هذا الحساب ليس له ملف Xbox بعد. أنشئ ملف Xbox من موقع xbox.com ثم حاول من جديد (XErr \(xerr))"
        case 2_148_916_235:
            return "Xbox Live غير متاح لحساب من هذه المنطقة (XErr \(xerr))"
        case 2_148_916_236, 2_148_916_237:
            return "الحساب يحتاج تحقق بالغين قبل استخدام Xbox Live (XErr \(xerr))"
        case 2_148_916_238:
            return "هذا حساب طفل ويحتاج أن يضيفه بالغ إلى عائلة Microsoft أولاً (XErr \(xerr))"
        default:
            return "رفض خادم Xbox إصدار الجلسة (XErr \(xerr))"
        }
    }

    private func fetchDeviceToken() async throws -> String {
        statusText = "جارٍ مصادقة الجهاز…"
        let key = try proofOfPossessionKey()
        let body: [String: Any] = [
            "RelyingParty": "http://auth.xboxlive.com",
            "TokenType": "JWT",
            "Properties": [
                "AuthMethod": "ProofOfPossession",
                "Id": stableDeviceUUID(account: "device-id"),
                "DeviceType": "Win32",
                "Version": deviceVersion,
                "ProofKey": try proofKeyJWK(key)
            ]
        ]
        let result = try await postJSON(
            stage: "auth-device-token",
            urlString: "https://device.auth.xboxlive.com/device/authenticate",
            body: body,
            extraHeaders: ["x-xbl-contract-version": "1"],
            signWithAuthorization: ""   // التوقيع بتفويض فارغ
        )
        try requireSuccess(stage: "auth-device-token", result: result)
        guard let json = parseObject(result.data),
              let token = json["Token"] as? String, !token.isEmpty else {
            throw XboxError.message("رد DeviceToken ناقص من الخادم")
        }
        return token
    }


    private func stableDeviceUUID(account: String) -> String {
        if let data = KeychainStore.get(account: account),
           let value = String(data: data, encoding: .utf8), UUID(uuidString: value) != nil {
            return value.lowercased()
        }
        let value = UUID().uuidString.lowercased()
        _ = KeychainStore.set(Data(value.utf8), account: account)
        return value
    }

    private func fetchUserToken(accessToken: String) async throws -> String {
        statusText = "جارٍ مصادقة المستخدم…"
        let body: [String: Any] = [
            "RelyingParty": "http://auth.xboxlive.com",
            "TokenType": "JWT",
            "Properties": [
                "AuthMethod": "RPS",
                "SiteName": "user.auth.xboxlive.com",
                "RpsTicket": "t=\(accessToken)"
            ]
        ]
        let result = try await postJSON(
            stage: "auth-user-token",
            urlString: "https://user.auth.xboxlive.com/user/authenticate",
            body: body,
            extraHeaders: ["x-xbl-contract-version": "1"],
            signWithAuthorization: ""
        )
        try requireSuccess(stage: "auth-user-token", result: result)
        guard let json = parseObject(result.data),
              let token = json["Token"] as? String, !token.isEmpty else {
            throw XboxError.message("رد UserToken ناقص من الخادم")
        }
        return token
    }

    // MARK: Proof of Possession

    /// مفتاح P-256 ثابت محفوظ خاماً في Keychain ويُعاد استخدامه بين الجلسات.
    private func proofOfPossessionKey() throws -> P256.Signing.PrivateKey {
        if let popKey {
            return popKey
        }
        if let raw = KeychainStore.get(account: popKeyAccount),
           let restored = try? P256.Signing.PrivateKey(rawRepresentation: raw) {
            popKey = restored
            return restored
        }
        let fresh = P256.Signing.PrivateKey()
        if !KeychainStore.set(fresh.rawRepresentation, account: popKeyAccount) {
            log.log("auth-pop", "تعذّر حفظ مفتاح PoP في Keychain، سيُستخدم لهذه الجلسة فقط")
        }
        popKey = fresh
        return fresh
    }

    private func proofKeyJWK(_ key: P256.Signing.PrivateKey) throws -> [String: Any] {
        // x963Representation = 0x04 || X(32) || Y(32)
        let x963 = key.publicKey.x963Representation
        guard x963.count == 65, x963.first == 0x04 else {
            throw XboxError.message("تمثيل مفتاح PoP غير متوقع")
        }
        let x = Data(x963[1..<33])
        let y = Data(x963[33..<65])
        return [
            "crv": "P-256",
            "alg": "ES256",
            "use": "sig",
            "kty": "EC",
            "x": base64URL(x),
            "y": base64URL(y)
        ]
    }

    /// قيمة هيدر Signature حسب بروتوكول Xbox PoP:
    /// البايتات الموقعة = BE32(1) 0x00 BE64(filetime) 0x00 METHOD 0x00
    /// path?query 0x00 authorization 0x00 body 0x00
    /// والهيدر = base64(BE32(1) || BE64(filetime) || r || s)
    private func signatureHeader(
        method: String,
        pathAndQuery: String,
        authorization: String,
        body: Data
    ) throws -> String {
        let key = try proofOfPossessionKey()
        let filetime = UInt64((Date().timeIntervalSince1970 + 11_644_473_600) * 10_000_000)

        var payload = Data()
        payload.append(bigEndian32(1))
        payload.append(0)
        payload.append(bigEndian64(filetime))
        payload.append(0)
        payload.append(Data(method.uppercased().utf8))
        payload.append(0)
        payload.append(Data(pathAndQuery.utf8))
        payload.append(0)
        payload.append(Data(authorization.utf8))
        payload.append(0)
        payload.append(body)
        payload.append(0)

        let signature = try key.signature(for: payload)
        var header = Data()
        header.append(bigEndian32(1))
        header.append(bigEndian64(filetime))
        header.append(signature.rawRepresentation)   // r || s
        return header.base64EncodedString()
    }

    private func bigEndian32(_ value: UInt32) -> Data {
        var be = value.bigEndian
        return withUnsafeBytes(of: &be) { Data($0) }
    }

    private func bigEndian64(_ value: UInt64) -> Data {
        var be = value.bigEndian
        return withUnsafeBytes(of: &be) { Data($0) }
    }

    private func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: طبقة HTTP

    private struct HTTPResult {
        let status: Int
        let data: Data
        let headers: [String: String]   // مفاتيح بأحرف صغيرة
    }

    /// تنفيذ طلب واحد مع تسجيل المرحلة والحالة والمدة (بدون أي أسرار:
    /// لا هيدرات، لا جسم، لا query string).
    /// - Parameter signWithAuthorization: nil = بلا توقيع؛ "" = توقيع بتفويض
    ///   فارغ؛ قيمة أخرى = توقيع بهذه القيمة كـ Authorization.
    /// إعادة محاولة تلقائية على أخطاء الشبكة العابرة لكل الطلبات (حتى 4 محاولات، backoff).
    private func perform(
        stage: String,
        method: String,
        url: URL,
        headers: [String: String],
        body: Data?,
        signWithAuthorization: String?,
        timeout: TimeInterval = 60
    ) async throws -> HTTPResult {
        var attempt = 0
        while true {
            attempt += 1
            do {
                let result = try await performOnce(stage: stage, method: method, url: url, headers: headers, body: body, signWithAuthorization: signWithAuthorization, timeout: timeout)
                if (result.status == 429 || result.status >= 500) && attempt < 4 && stage != "auth-poll" {
                    log.log(stage, "HTTP \(result.status) محاولة \(attempt)، إعادة بعد تأخير")
                    try await Task.sleep(nanoseconds: UInt64(attempt * 2) * 1_000_000_000)
                    continue
                }
                if !(200..<300).contains(result.status) {
                    let names = (headers.keys + (signWithAuthorization != nil ? ["Signature"] : [])).sorted().joined(separator: ",")
                    let bodyText = String(data: result.data.prefix(300), encoding: .utf8) ?? ""
                    let clean = bodyText.replacingOccurrences(of: "[A-Za-z0-9+/=_-]{40,}", with: "<redacted>", options: .regularExpression)
                    log.log(stage, "فشل HTTP \(result.status) ترويسات:[\(names)] signed=\(signWithAuthorization != nil) body:\(clean)")
                }
                return result
            } catch let error as XboxError {
                if case .network(_, let code) = error, error.isTransientNetwork, attempt < 4, stage != "auth-poll" {
                    log.log(stage, "خطأ شبكة عابر \(code) محاولة \(attempt)/4، إعادة تلقائية")
                    statusText = "انقطع الاتصال لحظة، نعيد المحاولة تلقائياً…"
                    try await Task.sleep(nanoseconds: UInt64(attempt * 2) * 1_000_000_000)
                    continue
                }
                throw error
            }
        }
    }

    private func performOnce(
        stage: String,
        method: String,
        url: URL,
        headers: [String: String],
        body: Data?,
        signWithAuthorization: String?,
        timeout: TimeInterval = 60
    ) async throws -> HTTPResult {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        if let signWithAuthorization {
            let signature = try signatureHeader(
                method: method,
                pathAndQuery: pathAndQuery(of: url),
                authorization: signWithAuthorization,
                body: body ?? Data()
            )
            request.setValue(signature, forHTTPHeaderField: "Signature")
        }
        request.httpBody = body

        let started = Date()
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await urlSession.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                throw CancellationError()
            }
            log.log(stage, "\(method) \(url.path) → خطأ شبكة (\(nsError.domain) \(nsError.code))")
            throw XboxError.network(stage: stage, code: nsError.code)
        }
        let elapsedMS = Int(Date().timeIntervalSince(started) * 1000)
        guard let http = response as? HTTPURLResponse else {
            log.log(stage, "\(method) \(url.path) → رد غير HTTP")
            throw XboxError.message("رد غير متوقع من الخادم في \(stage)")
        }
        var responseHeaders: [String: String] = [:]
        for (name, value) in http.allHeaderFields {
            if let name = name as? String, let value = value as? String {
                responseHeaders[name.lowercased()] = value
            }
        }
        log.log(stage, "\(method) \(url.path) → HTTP \(http.statusCode) (\(elapsedMS)ms، \(data.count) بايت)")
        return HTTPResult(status: http.statusCode, data: data, headers: responseHeaders)
    }

    /// path?query بصيغته المرمّزة كما سيُرسل فعلياً، لأغراض التوقيع.
    private func pathAndQuery(of url: URL) -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.path
        }
        var result = components.percentEncodedPath
        if let query = components.percentEncodedQuery, !query.isEmpty {
            result += "?" + query
        }
        return result
    }

    private func requireSuccess(stage: String, result: HTTPResult) throws {
        guard (200..<300).contains(result.status) else {
            throw XboxError.http(stage: stage, status: result.status, code: extractErrorCode(result.data))
        }
    }

    /// استخراج رمز خطأ قصير آمن للعرض من جسم JSON، دون تسريب أي محتوى آخر.
    private func extractErrorCode(_ data: Data) -> String? {
        guard let json = parseObject(data) else { return nil }
        for key in ["code", "errorCode", "error", "XErr", "xerr"] {
            if let text = json[key] as? String, let clean = sanitizedCode(text) {
                return clean
            }
            if let number = int64Value(json[key]) {
                return String(number)
            }
        }
        return nil
    }

    private func sanitizedCode(_ text: String) -> String? {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-."))
        guard !text.isEmpty, text.count <= 64,
              text.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            return nil
        }
        return text
    }

    private func postForm(
        stage: String,
        urlString: String,
        fields: [(String, String)]
    ) async throws -> HTTPResult {
        let body = fields
            .map { "\(percentEncode($0.0))=\(percentEncode($0.1))" }
            .joined(separator: "&")
        return try await perform(
            stage: stage,
            method: "POST",
            url: try makeURL(urlString),
            headers: [
                "Content-Type": "application/x-www-form-urlencoded",
                "Accept": "application/json",
                "User-Agent": browserUA
            ],
            body: Data(body.utf8),
            signWithAuthorization: nil
        )
    }

    /// جسم JSON يُسرَّل مرة واحدة وتُوقَّع نفس البايتات عند الحاجة.
    private func postJSON(
        stage: String,
        urlString: String,
        body: [String: Any],
        extraHeaders: [String: String],
        signWithAuthorization: String?
    ) async throws -> HTTPResult {
        let data = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        var headers = [
            "Content-Type": "application/json",
            "Accept": "application/json",
            "User-Agent": xalUA
        ]
        for (name, value) in extraHeaders {
            headers[name] = value
        }
        return try await perform(
            stage: stage,
            method: "POST",
            url: try makeURL(urlString),
            headers: headers,
            body: data,
            signWithAuthorization: signWithAuthorization
        )
    }

    // MARK: مساعدات عامة

    private func makeURL(_ string: String) throws -> URL {
        guard let url = URL(string: string) else {
            throw XboxError.message("رابط غير صالح داخلياً")
        }
        return url
    }

    private func parseObject(_ data: Data) -> [String: Any]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) else {
            return nil
        }
        return object as? [String: Any]
    }

    private func intValue(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let text = value as? String { return Int(text) }
        return nil
    }

    private func int64Value(_ value: Any?) -> Int64? {
        if let number = value as? NSNumber { return number.int64Value }
        if let text = value as? String { return Int64(text) }
        return nil
    }

    /// ترميز نسبي صارم: يبقي A-Za-z0-9-._~ فقط، إضافة إلى ما يُمرَّر في keeping.
    private func percentEncode(_ string: String, keeping extra: String = "") -> String {
        let allowed = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~" + extra
        )
        return string.addingPercentEncoding(withAllowedCharacters: allowed) ?? string
    }

    private func requireSession() throws -> XboxSession {
        guard let session else {
            throw XboxError.message("سجّل الدخول أولاً")
        }
        return session
    }

    private func titleStorageRoot(_ session: XboxSession) -> String {
        "https://titlestorage.xboxlive.com/connectedstorage/users/xuid(\(session.xuid))/scids/\(scid)"
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: titlestorage — هيدرات وطلبات

    private func uuidBytes(_ uuid: UUID) -> Data {
        withUnsafeBytes(of: uuid.uuid) { Data($0) }
    }

    private func makeMSCV() -> String {
        uuidBytes(UUID()).base64EncodedString()
            .replacingOccurrences(of: "=", with: "") + ".0"
    }

    /// طلب titlestorage بالهيدرات المثبتة. عند signed=true يُضاف هيدر
    /// Signature موقّعاً بقيمة Authorization نفسها.
    private func titleRequest(
        stage: String,
        method: String,
        urlString: String,
        session: XboxSession,
        lockExt: String?,
        signed: Bool,
        extraHeaders: [String: String] = [:],
        jsonBody: Data? = nil,
        timeout: TimeInterval = 60
    ) async throws -> HTTPResult {
        let authorization = "XBL3.0 x=\(session.uhs);\(session.xstsToken)"
        var headers: [String: String] = [
            "Authorization": authorization,
            "x-xbl-contract-version": "107",
            "x-xbl-pfn": pfn,
            "Accept": "application/json, */*",
            "Accept-Language": "en-US",
            "Accept-Encoding": "identity",
            "User-Agent": xalUA,
            "MS-CV": makeMSCV()
        ]
        if let lockExt {
            headers["x-xbl-lock-ext"] = lockExt
        }
        if jsonBody != nil {
            headers["Content-Type"] = "application/json"
        }
        for (name, value) in extraHeaders {
            headers[name] = value
        }
        return try await perform(
            stage: stage,
            method: method,
            url: try makeURL(urlString),
            headers: headers,
            body: jsonBody,
            signWithAuthorization: signed ? authorization : nil,
            timeout: timeout
        )
    }

    // MARK: قائمة الحاويات

    func listContainers() async throws -> [SaveContainer] {
        guard !busy else {
            throw XboxError.message("عملية جارية بالفعل، انتظر انتهاءها")
        }
        let session = try requireSession()
        busy = true
        defer { busy = false }
        do {
            statusText = "جارٍ جلب قائمة الحفظات…"
            let containers = try await listContainersInternal(session: session, lockExt: nil, signed: false)
            statusText = "تم جلب \(containers.count) حاوية"
            return containers
        } catch {
            statusText = (error as? LocalizedError)?.errorDescription ?? "فشل جلب القائمة"
            throw error
        }
    }

    private func listContainersInternal(
        session: XboxSession,
        lockExt: String?,
        signed: Bool
    ) async throws -> [SaveContainer] {
        let root = titleStorageRoot(session)
        var containers: [SaveContainer] = []
        var continuationToken: String?
        var seenTokens: Set<String> = []
        var page = 0

        while true {
            page += 1
            guard page <= 100 else {
                throw XboxError.message("صفحات القائمة كثيرة بشكل غير متوقع، أوقفنا الجلب")
            }
            var urlString = "\(root)?maxItems=100"
            if let continuationToken {
                urlString += "&continuationToken=\(percentEncode(continuationToken))"
            }
            let result = try await titleRequest(
                stage: "list",
                method: "GET",
                urlString: urlString,
                session: session,
                lockExt: lockExt,
                signed: signed
            )
            try requireSuccess(stage: "list", result: result)

            let blobs: [[String: Any]]
            var nextToken: String?
            if let json = parseObject(result.data) {
                blobs = (json["blobs"] as? [[String: Any]]) ?? []
                if let paging = json["pagingInfo"] as? [String: Any] {
                    nextToken = paging["continuationToken"] as? String
                }
                if nextToken == nil {
                    nextToken = json["continuationToken"] as? String
                }
            } else if let array = (try? JSONSerialization.jsonObject(with: result.data)) as? [[String: Any]] {
                blobs = array
            } else {
                throw XboxError.message("رد قائمة الحاويات غير مفهوم")
            }

            for blob in blobs {
                guard let fileName = blob["fileName"] as? String, !fileName.isEmpty else {
                    continue
                }
                let displayName = (blob["displayName"] as? String) ?? fileName
                // حاوية Player بيانات لاعب لا تخزينة قابلة للتعديل (ليست ASAV)
                if displayName == "Player" || fileName.hasPrefix("Player,") {
                    log.log("list", "استُبعدت حاوية Player (بيانات لاعب، ليست تخزينة)")
                    continue
                }
                let etag = (blob["etag"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                containers.append(SaveContainer(
                    id: fileName,
                    displayName: displayName,
                    size: intValue(blob["size"]) ?? 0,
                    etag: etag,
                    clientFileTime: blob["clientFileTime"] as? String
                ))
            }

            guard let token = nextToken, !token.isEmpty else { break }
            guard !seenTokens.contains(token) else {
                log.log("list", "تكرر continuationToken، أوقفنا التصفح")
                break
            }
            seenTokens.insert(token)
            continuationToken = token
        }

        // حاويات ,savedGame أولاً، ثم أبجدياً بالاسم المعروض
        containers.sort { lhs, rhs in
            let lhsSave = lhs.id.hasSuffix(",savedGame")
            let rhsSave = rhs.id.hasSuffix(",savedGame")
            if lhsSave != rhsSave { return lhsSave }
            let lhsName = lhs.displayName.lowercased()
            let rhsName = rhs.displayName.lowercased()
            if lhsName != rhsName { return lhsName < rhsName }
            return lhs.id < rhs.id
        }
        let saveCount = containers.filter { $0.id.hasSuffix(",savedGame") }.count
        log.log("list", "تم جلب \(containers.count) حاوية (\(saveCount) منها savedGame)")
        return containers
    }

    // MARK: البيان (manifest) وتنزيل الذرات

    /// يجلب بيان حاوية ويدعم الشكلين:
    /// {"atoms": {"name": "GUID,binary"}} و [{"name": .., "atom": .., "size": ..}]
    /// (وكذلك {"atoms": [ ... ]}).
    private func fetchManifest(
        session: XboxSession,
        fileName: String,
        lockExt: String?,
        signed: Bool
    ) async throws -> (manifest: [String: String], sizes: [String: Int]) {
        let root = titleStorageRoot(session)
        let encoded = percentEncode(fileName, keeping: ",._-")
        let result = try await titleRequest(
            stage: "manifest",
            method: "GET",
            urlString: "\(root)/\(encoded)",
            session: session,
            lockExt: lockExt,
            signed: signed
        )
        try requireSuccess(stage: "manifest", result: result)
        guard let object = try? JSONSerialization.jsonObject(with: result.data) else {
            throw XboxError.message("رد بيان الحاوية ليس JSON صالحاً")
        }

        var manifest: [String: String] = [:]
        var sizes: [String: Int] = [:]

        func record(name: String, atomValue: String, size: Int?) {
            let guid = bareGUID(atomValue)
            guard !name.isEmpty, !guid.isEmpty else { return }
            manifest[name] = guid
            if let size { sizes[name] = size }
        }
        func recordList(_ entries: [[String: Any]]) {
            for entry in entries {
                guard let name = entry["name"] as? String,
                      let atom = entry["atom"] as? String else { continue }
                record(name: name, atomValue: atom, size: intValue(entry["size"]))
            }
        }
        func recordMap(_ map: [String: Any]) {
            for (name, value) in map {
                if let atom = value as? String {
                    record(name: name, atomValue: atom, size: nil)
                } else if let nested = value as? [String: Any],
                          let atom = nested["atom"] as? String {
                    record(name: name, atomValue: atom, size: intValue(nested["size"]))
                }
            }
        }

        if let dict = object as? [String: Any] {
            if let atomsMap = dict["atoms"] as? [String: Any] {
                recordMap(atomsMap)
            } else if let atomsList = dict["atoms"] as? [[String: Any]] {
                recordList(atomsList)
            } else if dict.values.allSatisfy({ $0 is String }) {
                recordMap(dict)
            } else {
                throw XboxError.message("شكل بيان الحاوية غير معروف")
            }
        } else if let list = object as? [[String: Any]] {
            recordList(list)
        } else {
            throw XboxError.message("شكل بيان الحاوية غير معروف")
        }

        log.log("manifest", "\(fileName): \(manifest.count) ذرة (\(manifest.keys.sorted().joined(separator: "، ")))")
        return (manifest, sizes)
    }

    private func bareGUID(_ atomValue: String) -> String {
        let first = atomValue.split(separator: ",", maxSplits: 1).first.map(String.init) ?? atomValue
        return first.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func downloadAtom(
        session: XboxSession,
        guid: String,
        lockExt: String?,
        signed: Bool
    ) async throws -> Data {
        let root = titleStorageRoot(session)
        let encodedGUID = percentEncode(guid, keeping: "-._")
        let result = try await titleRequest(
            stage: "atom-download",
            method: "GET",
            urlString: "\(root)/\(encodedGUID),binary",
            session: session,
            lockExt: lockExt,
            signed: signed,
            timeout: 180
        )
        try requireSuccess(stage: "atom-download", result: result)
        return result.data
    }

    func download(_ c: SaveContainer) async throws -> DownloadedSave {
        guard !busy else {
            throw XboxError.message("عملية جارية بالفعل، انتظر انتهاءها")
        }
        let session = try requireSession()
        busy = true
        defer { busy = false }
        do {
            statusText = "جارٍ تنزيل \(c.displayName)…"
            let (manifest, sizes) = try await fetchManifest(
                session: session, fileName: c.id, lockExt: nil, signed: false
            )
            var atoms: [String: Data] = [:]
            for name in manifest.keys.sorted() {
                guard let guid = manifest[name] else { continue }
                let data = try await downloadAtom(
                    session: session, guid: guid, lockExt: nil, signed: false
                )
                if let expectedSize = sizes[name], expectedSize != data.count {
                    throw XboxError.message(
                        "حجم الذرة \(name) لا يطابق البيان (\(data.count) بدل \(expectedSize))"
                    )
                }
                atoms[name] = data
                log.log("download", "\(name): \(data.count) بايت، SHA256 يبدأ بـ \(sha256Hex(data).prefix(12))")
            }
            statusText = "تم تنزيل \(c.displayName) (\(atoms.count) ملف)"
            log.log("download", "اكتمل تنزيل \(c.id)")
            return DownloadedSave(container: c, atoms: atoms, manifest: manifest)
        } catch {
            statusText = (error as? LocalizedError)?.errorDescription ?? "فشل التنزيل"
            throw error
        }
    }

    // MARK: الرفع

    /// رفع الذرات المعدلة فقط. النسخة الاحتياطية مسؤولية الواجهة قبل النداء.
    /// التسلسل: قفل → إعادة فحص etag والبيان → ذرات جديدة للمعدل فقط →
    /// تحديث savedgame بـ If-Match → قراءة تحقق SHA256 → فك القفل دائماً.
    /// عند رفض القفل 401/403 بدون توقيع، إعادة محاولة واحدة مع Signature.
    func upload(save: DownloadedSave, modifiedAtoms: [String: Data]) async throws {
        guard !busy else {
            throw XboxError.message("عملية جارية بالفعل، انتظر انتهاءها")
        }
        guard !modifiedAtoms.isEmpty else {
            throw XboxError.message("لا توجد ملفات معدلة للرفع")
        }
        let session = try requireSession()
        // بوابة الرفع: غياب TitleToken فعلاً فقط. غياب dty من
        // DisplayClaims لا يمنع تجربة lock بهوية SISU الناجحة،
        // فالـclaims المعروضة قد لا تحمل هوية الجهاز أصلاً.
        guard session.hasTitleToken else {
            log.log("upload", "مُنع الرفع: لا TitleToken في الجلسة (\(session.identitySummary))؛ سجّل خروج ودخول لتدفق SISU الكامل")
            throw XboxError.message("هوية تسجيل الدخول ناقصة (لا TitleToken)، سجّل الخروج ثم الدخول من جديد قبل الرفع")
        }
        log.log("upload", "هوية فيها TitleToken؛ تجربة lock فعلياً بترويسة Authorization: XBL3.0 x=<uhs>;<AuthorizationToken/XSTS> (\(session.identitySummary))")
        busy = true
        defer { busy = false }
        do {
            statusText = "جارٍ الرفع…"
            do {
                try await performUpload(
                    session: session, save: save, modifiedAtoms: modifiedAtoms, signed: true
                )
                log.log("upload", "نجح الرفع موقّعاً")
            } catch let error as XboxError where isLockAuthFailure(error) {
                log.log("upload", "رُفض القفل موقّعاً، إعادة محاولة أخيرة بدون توقيع")
                statusText = "جارٍ إعادة الرفع بدون توقيع…"
                try await performUpload(
                    session: session, save: save, modifiedAtoms: modifiedAtoms, signed: false
                )
                log.log("upload", "نجح الرفع بدون توقيع")
            }
            statusText = "تم الرفع والتحقق بنجاح"
        } catch {
            statusText = (error as? LocalizedError)?.errorDescription ?? "فشل الرفع"
            log.log("upload", "فشل الرفع: \(statusText)")
            throw error
        }
    }

    private func isLockAuthFailure(_ error: XboxError) -> Bool {
        if case .http(let stage, let status, let code) = error {
            // 2016 ليس فشل مصادقة قابلاً لإصلاحه بتبديل التوقيع؛
            // إنه رفض سياسة منصة، لذا لا نكرر الطلب بهوية/توقيع آخر.
            return stage == "lock" && (status == 401 || status == 403) && code != "2016"
        }
        return false
    }

    private func performUpload(
        session: XboxSession,
        save: DownloadedSave,
        modifiedAtoms: [String: Data],
        signed: Bool
    ) async throws {
        let root = titleStorageRoot(session)
        let lockExt = uuidBytes(UUID()).base64EncodedString()   // مع == في النهاية
        if UserDefaults.standard.string(forKey: pendingLockDefaultsKey) != nil {
            log.log("lock", "تنبيه: سيُستبدل قفل سابق لم يُحرَّر")
        }
        // يُحفظ قبل الطلب حتى يمكن تتبّع القفل لو انقطع التطبيق أثناء الرفع
        UserDefaults.standard.set(lockExt, forKey: pendingLockDefaultsKey)

        var locked = false
        var savesUploaded = false
        log.log("lock", "محاولة قفل بهوية: \(session.identitySummary) pfn=\(pfn) contract=107 lockVer=1 signed=\(signed)")
        var primaryError: Error?

        do {
            // 1) القفل
            let lockResult = try await titleRequest(
                stage: "lock",
                method: "PUT",
                urlString: "\(root)/lock?friendlyName=Xbox%20Save%20Transfer",
                session: session,
                lockExt: lockExt,
                signed: signed,
                extraHeaders: ["x-xbl-lock-ver": "1"]
            )
            try requireSuccess(stage: "lock", result: lockResult)
            locked = true
            log.log("lock", "تم أخذ القفل\(signed ? " (موقّع)" : "")")

            // 2) إعادة فحص etag والبيان ضد ما نُزّل أصلاً
            statusText = "جارٍ التحقق من نسخة الخادم قبل الرفع…"
            let currentList = try await listContainersInternal(
                session: session, lockExt: lockExt, signed: signed
            )
            guard let current = currentList.first(where: { $0.id == save.container.id }) else {
                throw XboxError.message("الحاوية لم تعد موجودة على الخادم، أعد التنزيل")
            }
            if let originalETag = save.container.etag, current.etag != originalETag {
                throw XboxError.message("تغيّرت الحاوية على الخادم منذ التنزيل (etag مختلف)، أعد التنزيل قبل الرفع")
            }
            let (currentManifest, _) = try await fetchManifest(
                session: session, fileName: save.container.id, lockExt: lockExt, signed: signed
            )
            guard currentManifest == save.manifest else {
                throw XboxError.message("تغيّر بيان الحاوية على الخادم منذ التنزيل، أعد التنزيل قبل الرفع")
            }
            log.log("upload", "إعادة الفحص سليمة: etag والبيان مطابقان للأصل")

            // 3) ذرات جديدة للملفات المعدلة فقط
            var newManifest = save.manifest
            for (name, data) in modifiedAtoms.sorted(by: { $0.key < $1.key }) {
                let newGUID = try await uploadAtom(
                    session: session, lockExt: lockExt, signed: signed, name: name, data: data
                )
                newManifest[name] = newGUID
            }

            // 4) تحديث savedgame
            statusText = "جارٍ تحديث الحاوية على الخادم…"
            let suffix = ",savedGame"
            let baseName = save.container.id.hasSuffix(suffix)
                ? String(save.container.id.dropLast(suffix.count))
                : save.container.id
            let atomsArray: [[String: String]] = newManifest
                .sorted(by: { $0.key < $1.key })
                .map { ["name": $0.key, "atom": $0.value] }
            let updateBody = try JSONSerialization.data(
                withJSONObject: ["atoms": atomsArray], options: [.sortedKeys]
            )
            var updateHeaders: [String: String] = [:]
            if let etag = save.container.etag {
                updateHeaders["If-Match"] = etag
            }
            let updateURL = "\(root)/savedgames/\(percentEncode(baseName))"
                + "?clientFileTime=\(percentEncode(iso8601NowUTC()))"
                + "&displayName=\(percentEncode(save.container.displayName))"
            let updateResult = try await titleRequest(
                stage: "savedgame-update",
                method: "PUT",
                urlString: updateURL,
                session: session,
                lockExt: lockExt,
                signed: signed,
                extraHeaders: updateHeaders,
                jsonBody: updateBody
            )
            try requireSuccess(stage: "savedgame-update", result: updateResult)
            savesUploaded = true
            log.log("savedgame-update", "تم تحديث الحاوية")

            // 5) قراءة تحقق: البيان ثم SHA256 للذرات المعدلة
            statusText = "جارٍ التحقق بعد الرفع…"
            let (readManifest, _) = try await fetchManifest(
                session: session, fileName: save.container.id, lockExt: lockExt, signed: signed
            )
            for name in modifiedAtoms.keys {
                guard readManifest[name] == newManifest[name] else {
                    throw XboxError.message("التحقق بعد الرفع فشل: بيان \(name) لا يشير إلى الذرة الجديدة")
                }
            }
            for (name, data) in modifiedAtoms.sorted(by: { $0.key < $1.key }) {
                guard let guid = newManifest[name] else {
                    throw XboxError.message("التحقق بعد الرفع فشل: لا GUID جديد لـ \(name)")
                }
                let readBack = try await downloadAtom(
                    session: session, guid: guid, lockExt: lockExt, signed: signed
                )
                guard sha256Hex(readBack) == sha256Hex(data) else {
                    throw XboxError.message("التحقق بعد الرفع فشل: SHA256 لـ \(name) لا يطابق المرفوع")
                }
                log.log("verify", "\(name): SHA256 مطابق (\(sha256Hex(data).prefix(12))…)")
            }
        } catch {
            primaryError = error
        }

        // 6) لا نرسل DELETE إذا رفض Xbox إنشاء القفل برمز 2016.
        // هذا رفض صريح قبل إنشاء القفل، وليس قفلاً عالقاً على الخادم.
        if isDefinitivePlatformLockDenial(primaryError) {
            UserDefaults.standard.removeObject(forKey: pendingLockDefaultsKey)
            log.log("unlock", "Xbox رفض إنشاء القفل (2016)؛ لم يُنشأ قفل خادمي، حُذف سجل القفل المحلي دون DELETE")
        } else {
            // فك القفل بعد نجاح اكتسابه، أو بعد نتيجة غير حاسمة تستلزم التنظيف.
            do {
                let unlockResult = try await titleRequest(
                stage: "unlock",
                method: "DELETE",
                urlString: "\(root)/lock?newSavesUploaded=\(savesUploaded ? "true" : "false")",
                session: session,
                lockExt: lockExt,
                signed: signed
            )
            if (200..<300).contains(unlockResult.status) {
                UserDefaults.standard.removeObject(forKey: pendingLockDefaultsKey)
                log.log("unlock", "تم فك القفل (newSavesUploaded=\(savesUploaded))")
            } else {
                log.log("unlock", "فشل فك القفل: HTTP \(unlockResult.status)، بقي القفل مسجلاً محلياً")
                if primaryError == nil && locked {
                    primaryError = XboxError.message(
                        "تم الرفع والتحقق، لكن فشل فك القفل (HTTP \(unlockResult.status))"
                    )
                }
            }
            } catch {
                log.log("unlock", "تعذّر إرسال فك القفل، بقي القفل مسجلاً محلياً")
                if primaryError == nil && locked {
                    primaryError = XboxError.message("تم الرفع والتحقق، لكن تعذّر فك القفل")
                }
            }
        }

        if let primaryError {
            throw primaryError
        }
    }

    private func isDefinitivePlatformLockDenial(_ error: Error?) -> Bool {
        guard let xboxError = error as? XboxError,
              case let .http(stage, status, code) = xboxError else { return false }
        return stage == "lock" && status == 403 && code == "2016"
    }

    /// رفع ذرة واحدة جديدة: إنشاء → كتل 4MiB إلى Azure Blob → commit.
    /// يرجع GUID الذرة الجديدة (أحرف كبيرة).
    private func uploadAtom(
        session: XboxSession,
        lockExt: String,
        signed: Bool,
        name: String,
        data: Data
    ) async throws -> String {
        let root = titleStorageRoot(session)
        let newAtom = UUID().uuidString.uppercased()
        statusText = "جارٍ رفع \(name)…"

        let createBody = try JSONSerialization.data(
            withJSONObject: ["size": data.count], options: [.sortedKeys]
        )
        let createResult = try await titleRequest(
            stage: "atom-create",
            method: "POST",
            urlString: "\(root)/atoms/\(newAtom)",
            session: session,
            lockExt: lockExt,
            signed: signed,
            jsonBody: createBody
        )
        try requireSuccess(stage: "atom-create", result: createResult)
        guard let createJSON = parseObject(createResult.data) else {
            throw XboxError.message("رد إنشاء الذرة \(name) غير مفهوم")
        }
        let blobURIString = ["blobUri", "blobURI", "uri", "url"]
            .compactMap { createJSON[$0] as? String }
            .first
        guard let blobURIString, let blobURL = URL(string: blobURIString),
              let host = blobURL.host,
              host == "blob.core.windows.net" || host.hasSuffix(".blob.core.windows.net") else {
            throw XboxError.message("رابط تخزين الذرة \(name) مفقود أو غير موثوق")
        }

        let blockSize = 4 * 1024 * 1024
        var blockIDs: [String] = []
        if data.isEmpty {
            log.log("atom-upload", "\(name): ذرة فارغة، بلا كتل")
        } else {
            let blockCount = (data.count + blockSize - 1) / blockSize
            for index in 0..<blockCount {
                let start = index * blockSize
                let end = min(start + blockSize, data.count)
                let chunk = data.subdata(in: start..<end)
                let blockID = littleEndian32Base64(UInt32(index))
                blockIDs.append(blockID)
                let separator = blobURIString.contains("?") ? "&" : "?"
                let blockURLString = blobURIString + separator
                    + "comp=block&blockid=\(percentEncode(blockID))"
                // طلب Azure مباشر: بلا Authorization وبلا توقيع Xbox
                let blockResult = try await perform(
                    stage: "atom-block",
                    method: "PUT",
                    url: try makeURL(blockURLString),
                    headers: [
                        "Content-Type": "application/octet-stream",
                        "x-ms-blob-type": "BlockBlob"
                    ],
                    body: chunk,
                    signWithAuthorization: nil,
                    timeout: 300
                )
                try requireSuccess(stage: "atom-block", result: blockResult)
                log.log("atom-block", "\(name): كتلة \(index + 1)/\(blockCount) (\(chunk.count) بايت)")
            }
        }

        let commitBody = try JSONSerialization.data(
            withJSONObject: ["blockIds": blockIDs, "size": data.count],
            options: [.sortedKeys]
        )
        let commitResult = try await titleRequest(
            stage: "atom-commit",
            method: "POST",
            urlString: "\(root)/atoms/\(newAtom)?commit=true",
            session: session,
            lockExt: lockExt,
            signed: signed,
            jsonBody: commitBody
        )
        try requireSuccess(stage: "atom-commit", result: commitResult)
        log.log("atom-upload", "\(name): \(data.count) بايت، SHA256 يبدأ بـ \(sha256Hex(data).prefix(12))")
        return newAtom
    }

    private func littleEndian32Base64(_ value: UInt32) -> String {
        let bytes: [UInt8] = [
            UInt8(value & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 24) & 0xFF)
        ]
        return Data(bytes).base64EncodedString()
    }

    private func iso8601NowUTC() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
        return formatter.string(from: Date())
    }
}

// MARK: - WebAuthPresenter

final class WebAuthPresenter: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = WebAuthPresenter()
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first(where: { $0.isKeyWindow }) ?? ASPresentationAnchor()
    }
}
