//
//  AppleAccountTwoFactor.swift
//  KlyxSign/Services/AppleID
//
//  JSON-first and legacy trusted-device verification for Apple Account enrollment.
//

import Foundation
import KlyxShared

extension AppleAccount {

    // swiftlint:disable:next function_parameter_count
    static func verifyTwoFactor(
        kind: SecondFactor,
        dsid: String,
        idmsToken: String,
        anisette: AnisetteBundle,
        session: GrandSlamTwoFactorProtocol.SessionHeaders,
        twoFactorProvider: @escaping @MainActor (AppleTwoFactorChallenge) async throws -> String,
        urlSession: URLSession = .shared
    ) async throws {
        let authToken = Data("\(dsid):\(idmsToken)".utf8).base64EncodedString()
        let requestResult = try await requestTwoFactorCode(
            kind: kind,
            anisette: anisette,
            identityToken: authToken,
            session: session,
            urlSession: urlSession
        )

        let code = try await twoFactorProvider(kind == .sms ? .smsCode : .trustedDeviceCode)
        guard TwoFactorDiagnostics.isValidCode(code) else {
            throw KlyxSignError("Enter a 6-digit ASCII verification code.")
        }
        try await submitTwoFactorCode(
            code,
            kind: kind,
            anisette: anisette,
            identityToken: authToken,
            session: requestResult.session,
            initiallyUsingLegacyFlow: requestResult.usesLegacyFlow,
            urlSession: urlSession
        )
    }

    private static func requestTwoFactorCode(
        kind: SecondFactor,
        anisette: AnisetteBundle,
        identityToken: String,
        session: GrandSlamTwoFactorProtocol.SessionHeaders,
        urlSession: URLSession
    ) async throws -> (session: GrandSlamTwoFactorProtocol.SessionHeaders, usesLegacyFlow: Bool) {
        guard session.isComplete else {
            guard kind == .trustedDevice else {
                throw KlyxSignError("Apple did not return the X-Apple-ID-Session-Id and scnt values required for two-factor verification. Sign in again or try another Anisette server.")
            }
            let legacyResponse = try await requestLegacyTrustedDeviceCode(
                anisette: anisette,
                identityToken: identityToken,
                urlSession: urlSession
            )
            var legacySession = session
            legacySession.merge(GrandSlamTwoFactorProtocol.sessionHeaders(from: legacyResponse))
            return (legacySession, true)
        }

        let requestHeaders = GrandSlamTwoFactorProtocol.twoFactorHeaders(
            anisetteHeaders: anisette.headers,
            identityToken: identityToken,
            session: session
        )
        guard let url = URL(string: GrandSlamTwoFactorProtocol.path(kind: kind, step: .requestCode)) else {
            throw KlyxSignError("Invalid 2FA code-request URL.")
        }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = GrandSlamTwoFactorProtocol.method(kind: kind, step: .requestCode)
        request.httpBody = try GrandSlamTwoFactorProtocol.body(kind: kind, step: .requestCode)
        for (header, value) in requestHeaders { request.setValue(value, forHTTPHeaderField: header) }

        let (requestData, response) = try await sendTwoFactorRequest(
            request,
            kind: kind,
            action: "Code request",
            urlSession: urlSession
        )
        var activeSession = session
        activeSession.merge(GrandSlamTwoFactorProtocol.sessionHeaders(from: response))
        let useLegacyFlow = GrandSlamTwoFactorProtocol.shouldUseLegacyTrustedDeviceFallback(
            kind: kind,
            status: response.statusCode
        )

        if useLegacyFlow {
            let legacyResponse = try await requestLegacyTrustedDeviceCode(
                anisette: anisette,
                identityToken: identityToken,
                urlSession: urlSession
            )
            activeSession.merge(GrandSlamTwoFactorProtocol.sessionHeaders(from: legacyResponse))
        } else if !(200..<300).contains(response.statusCode) {
            throw KlyxSignError(TwoFactorDiagnostics.responseFailure(
                status: response.statusCode,
                body: requestData,
                factor: kind,
                action: "Code request"
            ))
        } else if let failure = TwoFactorDiagnostics.responseEnvelopeFailure(
            body: requestData,
            factor: kind,
            action: "Code request"
        ) {
            throw KlyxSignError(failure)
        }
        return (activeSession, useLegacyFlow)
    }

    private static func requestLegacyTrustedDeviceCode(
        anisette: AnisetteBundle,
        identityToken: String,
        urlSession: URLSession
    ) async throws -> HTTPURLResponse {
        guard let request = try GrandSlamTwoFactorProtocol.legacyRequest(
            kind: .trustedDevice,
            step: .requestCode,
            anisetteHeaders: anisette.headers,
            identityToken: identityToken
        ) else {
            throw KlyxSignError("The legacy verification route is only available for trusted-device challenges.")
        }
        let (data, response) = try await sendTwoFactorRequest(
            request,
            kind: .trustedDevice,
            action: "Legacy code request",
            urlSession: urlSession
        )
        guard (200..<300).contains(response.statusCode) else {
            throw KlyxSignError(TwoFactorDiagnostics.responseFailure(
                status: response.statusCode,
                body: data,
                factor: .trustedDevice,
                action: "Legacy code request"
            ))
        }
        if let failure = TwoFactorDiagnostics.responseEnvelopeFailure(
            body: data,
            factor: .trustedDevice,
            action: "Legacy code request"
        ) {
            throw KlyxSignError(failure)
        }
        return response
    }

    // swiftlint:disable:next function_parameter_count
    private static func submitTwoFactorCode(
        _ code: String,
        kind: SecondFactor,
        anisette: AnisetteBundle,
        identityToken: String,
        session: GrandSlamTwoFactorProtocol.SessionHeaders,
        initiallyUsingLegacyFlow: Bool,
        urlSession: URLSession
    ) async throws {
        var usingLegacyFlow = initiallyUsingLegacyFlow
        var request = try makeTwoFactorSubmitRequest(
            code,
            kind: kind,
            anisette: anisette,
            identityToken: identityToken,
            session: session,
            useLegacyFlow: usingLegacyFlow
        )
        var (responseData, response) = try await sendTwoFactorRequest(
            request,
            kind: kind,
            action: "Code verification",
            urlSession: urlSession
        )

        if !usingLegacyFlow,
           GrandSlamTwoFactorProtocol.shouldUseLegacyTrustedDeviceFallback(
                kind: kind,
                status: response.statusCode
           ) {
            request = try makeTwoFactorSubmitRequest(
                code,
                kind: kind,
                anisette: anisette,
                identityToken: identityToken,
                session: session,
                useLegacyFlow: true
            )
            (responseData, response) = try await sendTwoFactorRequest(
                request,
                kind: kind,
                action: "Legacy code verification",
                urlSession: urlSession
            )
            usingLegacyFlow = true
        }

        guard (200..<300).contains(response.statusCode) else {
            throw KlyxSignError(TwoFactorDiagnostics.responseFailure(
                status: response.statusCode,
                body: responseData,
                factor: kind,
                action: "Code verification"
            ))
        }
        if usingLegacyFlow,
           let failure = TwoFactorDiagnostics.legacyValidationFailure(body: responseData) {
            throw KlyxSignError(failure)
        } else if let failure = TwoFactorDiagnostics.responseEnvelopeFailure(
            body: responseData,
            factor: kind,
            action: "Code verification"
        ) {
            throw KlyxSignError(failure)
        }
    }

    // swiftlint:disable:next function_parameter_count
    private static func makeTwoFactorSubmitRequest(
        _ code: String,
        kind: SecondFactor,
        anisette: AnisetteBundle,
        identityToken: String,
        session: GrandSlamTwoFactorProtocol.SessionHeaders,
        useLegacyFlow: Bool
    ) throws -> URLRequest {
        if useLegacyFlow {
            guard let request = try GrandSlamTwoFactorProtocol.legacyRequest(
                kind: kind,
                step: .submitCode,
                anisetteHeaders: anisette.headers,
                identityToken: identityToken,
                code: code
            ) else {
                throw KlyxSignError("The legacy verification route is only available for trusted-device challenges.")
            }
            return request
        }

        guard let url = URL(string: GrandSlamTwoFactorProtocol.path(kind: kind, step: .submitCode)) else {
            throw KlyxSignError("Invalid 2FA verification URL.")
        }
        let headers = GrandSlamTwoFactorProtocol.twoFactorHeaders(
            anisetteHeaders: anisette.headers,
            identityToken: identityToken,
            session: session
        )
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = GrandSlamTwoFactorProtocol.method(kind: kind, step: .submitCode)
        request.httpBody = try GrandSlamTwoFactorProtocol.body(kind: kind, step: .submitCode, code: code)
        for (header, value) in headers { request.setValue(value, forHTTPHeaderField: header) }
        return request
    }

    private static func sendTwoFactorRequest(
        _ request: URLRequest,
        kind: SecondFactor,
        action: String,
        urlSession: URLSession
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        let (data, rawResponse): (Data, URLResponse)
        do {
            (data, rawResponse) = try await urlSession.data(for: request)
        } catch {
            throw KlyxSignError(TwoFactorDiagnostics.networkFailure(
                factor: kind,
                action: action,
                error: error
            ))
        }
        guard let response = rawResponse as? HTTPURLResponse else {
            throw KlyxSignError("Apple's \(action.lowercased()) returned a non-HTTP response.")
        }
        return (data, response)
    }
}
