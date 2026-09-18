//
//  AppleDeveloperPortalClient.swift
//  KlyxSign/Services/AppleID
//
//  Apple Developer Services `QH65B2` XML-plist transport for team discovery,
//  development certificate management, device registration, App IDs, and
//  provisioning profile downloads.
//

import Foundation
import KlyxShared

enum AppleDeveloperPortalClient {

    private static let qhEndpointBase = "https://developerservices2.apple.com/services/QH65B2"
    private static let xcodeAppIDToken = "ba2ec180e6ca6e6c6a542255453b24d6e6e5b2be0cc48bc1b0d8ad64cfe0228f"

    struct RemoteCertEntry: Sendable {
        var certificateID: String
        var summary: AppleDevelopmentCertificateSummary
    }

    static func fetchPrimaryTeam(
        dsid: String,
        xcodeToken: String,
        anisetteHeaders: [String: String]
    ) async throws -> (teamID: String, teamName: String) {
        let reply = try await callQH65B2(
            action: "listTeams.action",
            body: [:],
            dsid: dsid,
            xcodeToken: xcodeToken,
            anisetteHeaders: anisetteHeaders
        )
        guard let teams = reply["teams"] as? [[String: Any]],
              let first = teams.first,
              let teamID = first["teamId"] as? String else {
            throw KlyxSignError("No Apple Developer team found for this Apple ID.")
        }
        let name = (first["name"] as? String) ?? teamID
        return (teamID, name)
    }

    static func listDevelopmentCertificates(
        session: AppleAccount.SessionCredentials,
        anisetteHeaders: [String: String]
    ) async throws -> [RemoteCertEntry] {
        let reply = try await callQH65B2(
            action: "listAllDevelopmentCerts.action",
            body: ["teamId": session.teamID],
            dsid: session.dsid,
            xcodeToken: session.xcodeToken,
            anisetteHeaders: anisetteHeaders
        )
        let certs = (reply["certificates"] as? [[String: Any]]) ?? []
        return certs.compactMap { item in
            guard let serial = item["serialNumber"] as? String else { return nil }
            let certID = (item["certificateId"] as? String) ?? serial
            let machine = (item["machineName"] as? String) ?? (item["name"] as? String) ?? "Xcode"
            let expires = item["expirationDate"] as? Date
            return RemoteCertEntry(
                certificateID: certID,
                summary: AppleDevelopmentCertificateSummary(
                    serialNumber: serial,
                    machineName: machine,
                    expiresAt: expires
                )
            )
        }
    }

    static func revokeDevelopmentCertificate(
        serialNumber: String,
        session: AppleAccount.SessionCredentials,
        anisetteHeaders: [String: String]
    ) async throws {
        _ = try await callQH65B2(
            action: "revokeDevelopmentCert.action",
            body: ["teamId": session.teamID, "serialNumber": serialNumber],
            dsid: session.dsid,
            xcodeToken: session.xcodeToken,
            anisetteHeaders: anisetteHeaders
        )
    }

    static func submitDevelopmentCSR(
        csrPEM: String,
        session: AppleAccount.SessionCredentials,
        anisetteHeaders: [String: String]
    ) async throws -> Data {
        let submitReply = try await callQH65B2(
            action: "submitDevelopmentCSR.action",
            body: [
                "teamId": session.teamID,
                "csrContent": csrPEM,
                "machineName": "KlyxSign",
                "machineId": UUID().uuidString
            ],
            dsid: session.dsid,
            xcodeToken: session.xcodeToken,
            anisetteHeaders: anisetteHeaders
        )
        if let certRequest = submitReply["certRequest"] as? [String: Any],
           let certData = certRequest["certContent"] as? Data {
            return certData
        }
        let all = try await callQH65B2(
            action: "listAllDevelopmentCerts.action",
            body: ["teamId": session.teamID],
            dsid: session.dsid,
            xcodeToken: session.xcodeToken,
            anisetteHeaders: anisetteHeaders
        )
        if let certs = all["certificates"] as? [[String: Any]],
           let newest = certs.first,
           let content = newest["certContent"] as? Data {
            return content
        }
        throw KlyxSignError("Apple Developer Services accepted the CSR but returned no certificate DER.")
    }

    static func ensureDeviceRegistered(
        udid: String,
        session: AppleAccount.SessionCredentials,
        anisetteHeaders: [String: String]
    ) async throws {
        let listReply = try await callQH65B2(
            action: "listDevices.action",
            body: ["teamId": session.teamID],
            dsid: session.dsid,
            xcodeToken: session.xcodeToken,
            anisetteHeaders: anisetteHeaders
        )
        let devices = (listReply["devices"] as? [[String: Any]]) ?? []
        if devices.contains(where: { ($0["deviceNumber"] as? String)?.caseInsensitiveCompare(udid) == .orderedSame }) {
            return
        }
        _ = try await callQH65B2(
            action: "addDevice.action",
            body: [
                "teamId": session.teamID,
                "deviceNumber": udid,
                "name": "iPhone"
            ],
            dsid: session.dsid,
            xcodeToken: session.xcodeToken,
            anisetteHeaders: anisetteHeaders
        )
    }

    static func ensureAppID(
        bundleID: String,
        displayName: String,
        session: AppleAccount.SessionCredentials,
        anisetteHeaders: [String: String]
    ) async throws -> String {
        let listReply = try await callQH65B2(
            action: "listAppIds.action",
            body: ["teamId": session.teamID],
            dsid: session.dsid,
            xcodeToken: session.xcodeToken,
            anisetteHeaders: anisetteHeaders
        )
        let appIDs = (listReply["appIds"] as? [[String: Any]]) ?? []
        if let existing = appIDs.first(where: { ($0["identifier"] as? String) == bundleID }),
           let appIdId = existing["appIdId"] as? String {
            return appIdId
        }
        let cleanName = String(displayName.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || $0 == " "
        })
        let addReply = try await callQH65B2(
            action: "addAppId.action",
            body: [
                "teamId": session.teamID,
                "identifier": bundleID,
                "name": cleanName.isEmpty ? "KlyxApp" : cleanName
            ],
            dsid: session.dsid,
            xcodeToken: session.xcodeToken,
            anisetteHeaders: anisetteHeaders
        )
        guard let appIdDict = addReply["appId"] as? [String: Any],
              let appIdId = appIdDict["appIdId"] as? String else {
            throw KlyxSignError("Failed registering App ID \(bundleID) with Apple Developer Services.")
        }
        return appIdId
    }

    static func downloadProvisioningProfile(
        appIDId: String,
        session: AppleAccount.SessionCredentials,
        anisetteHeaders: [String: String]
    ) async throws -> Data {
        let reply = try await callQH65B2(
            action: "downloadTeamProvisioningProfile.action",
            body: ["teamId": session.teamID, "appIdId": appIDId],
            dsid: session.dsid,
            xcodeToken: session.xcodeToken,
            anisetteHeaders: anisetteHeaders
        )
        guard let profDict = reply["provisioningProfile"] as? [String: Any],
              let encodedProfile = profDict["encodedProfile"] as? Data,
              !encodedProfile.isEmpty else {
            throw KlyxSignError("Apple Developer Services did not return a provisioning profile.")
        }
        return encodedProfile
    }

    static func postPlist(
        to url: URL,
        body: [String: Any],
        headers: [String: String]
    ) async throws -> [String: Any] {
        try await postPlistWithResponse(to: url, body: body, headers: headers).propertyList
    }

    static func postPlistWithResponse(
        to url: URL,
        body: [String: Any],
        headers: [String: String]
    ) async throws -> (propertyList: [String: Any], headers: [String: String]) {
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.httpBody = try PropertyListSerialization.data(fromPropertyList: body, format: .xml, options: 0)
        req.setValue("text/x-xml-plist", forHTTPHeaderField: "Content-Type")
        for (hk, hv) in headers {
            req.setValue(hv, forHTTPHeaderField: hk)
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw KlyxSignError("Apple returned a non-HTTP response from \(url.host ?? "Apple server").")
        }
        guard (200..<300).contains(http.statusCode) else {
            if url.host?.caseInsensitiveCompare("gsa.apple.com") == .orderedSame {
                throw KlyxSignError(GrandSlamAuthDiagnostics.httpFailureMessage(status: http.statusCode, body: data))
            }
            throw KlyxSignError("Request to \(url.host ?? "Apple server") failed (HTTP \(http.statusCode)).")
        }
        let parsed = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        guard let dict = parsed as? [String: Any] else {
            throw KlyxSignError("Expected XML plist dictionary from \(url.host ?? "Apple server").")
        }
        var responseHeaders: [String: String] = [:]
        for (rawName, rawValue) in http.allHeaderFields {
            guard let name = rawName as? String, let value = rawValue as? String else { continue }
            responseHeaders[name] = value
        }
        return (dict, responseHeaders)
    }

    private static func callQH65B2(
        action: String,
        body: [String: Any],
        dsid: String,
        xcodeToken: String,
        anisetteHeaders: [String: String]
    ) async throws -> [String: Any] {
        guard let url = URL(string: "\(qhEndpointBase)/ios/\(action)?clientId=XABBG36SBA") else {
            throw KlyxSignError("Invalid QH65B2 endpoint URL.")
        }
        var payload = body
        payload["clientId"] = "XABBG36SBA"
        payload["protocolVersion"] = "QH65B2"
        payload["requestId"] = UUID().uuidString.uppercased()

        var headers = anisetteHeaders
        headers["X-Apple-GS-Token"] = xcodeToken
        headers["X-Apple-I-Identity-Id"] = dsid
        headers["X-Apple-App-Info"] = xcodeAppIDToken
        headers["Accept"] = "text/x-xml-plist"
        return try await postPlist(to: url, body: payload, headers: headers)
    }
}
