//
//  LocalTransferServer+WebDAV.swift
//  KlyxSign/Services
//
//  WebDAV endpoint handler, disk range-streaming, and HTTP/1.1 response writer
//  for `LocalTransferServer`.
//

import Foundation
import KlyxShared
import Network

extension LocalTransferServer {

    func handleWebDAV(_ request: HTTPRequest, on connection: NWConnection) {
        guard LocalTransferService.webDAVMethodAllowed(request.method) else {
            Self.respond(connection, status: 405, body: "Method not allowed on /dav/.",
                         extraHeaders: ["Allow": "OPTIONS, PROPFIND, PUT, GET, DELETE, POST, HEAD"])
            return
        }
        if request.method == "OPTIONS" {
            Self.respond(connection, status: 200, body: "",
                         extraHeaders: ["DAV": "1, 2",
                                        "Allow": "OPTIONS, PROPFIND, PUT, GET, DELETE, POST, HEAD"])
            return
        }
        guard LocalTransferService.isAuthorized(headers: request.headers, pin: sessionPIN, token: token) else {
            Self.respond(connection, status: 401, body: "Enter the 6-digit session PIN shown in KlyxSign.",
                         extraHeaders: ["WWW-Authenticate": "Bearer"])
            return
        }

        let inbox = KlyxPaths.stagedIPAs
        switch request.method {
        case "PROPFIND":
            let entries = Self.davEntries(in: inbox, forPath: request.path)
            let xml = LocalTransferService.propfindXML(entries: entries, href: request.path)
            Self.respond(connection, status: 207, body: xml, contentType: "application/xml; charset=utf-8")
        case "PUT":
            guard let name = LocalTransferService.davFileName(from: request.path) else {
                Self.respond(connection, status: 400, body: "Unusable filename.")
                return
            }
            guard LocalTransferService.acceptsFile(named: name, data: request.body) else {
                Self.respond(connection, status: 415,
                             body: "Only .ipa, .deb, .dylib, .p12 and .mobileprovision files are accepted.")
                return
            }
            let dest = inbox.appendingPathComponent(name)
            let existed = FileManager.default.fileExists(atPath: dest.path)
            do {
                try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
                try request.body.write(to: dest, options: .atomic)
                let digest = LocalTransferService.sha256Hex(of: request.body)
                let summary = LANReceivedFile(
                    id: UUID().uuidString,
                    fileName: name,
                    sizeBytes: Int64(request.body.count),
                    sha256Hex: digest,
                    receivedAt: Date(),
                    kind: LocalTransferService.fileKind(named: name)
                )
                onFileAccepted(dest, summary)
                Self.respond(connection, status: existed ? 204 : 201, body: "",
                             extraHeaders: ["X-Klyx-SHA256": digest])
            } catch {
                Self.respond(connection, status: 500, body: "Could not save: \(error.localizedDescription)")
            }
        case "GET", "HEAD":
            guard let name = LocalTransferService.davFileName(from: request.path) else {
                Self.respond(connection, status: 404, body: "Not found.")
                return
            }
            let file = inbox.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: file.path) else {
                Self.respond(connection, status: 404, body: "Not found.")
                return
            }
            Self.streamFile(on: connection, fileURL: file,
                            rangeHeader: request.headers["range"],
                            headOnly: request.method == "HEAD")
        case "DELETE":
            guard let name = LocalTransferService.davFileName(from: request.path) else {
                Self.respond(connection, status: 404, body: "Not found.")
                return
            }
            let file = inbox.appendingPathComponent(name)
            do {
                try FileManager.default.removeItem(at: file)
                Self.respond(connection, status: 204, body: "")
            } catch {
                Self.respond(connection, status: 404, body: "Not found.")
            }
        default:
            Self.respond(connection, status: 405, body: "Method not allowed on /dav/.")
        }
    }

    // MARK: - Disk Streaming & HTTP Responses

    nonisolated private static func davEntries(in inbox: URL, forPath path: String) -> [LocalTransferService.WebDAVEntry] {
        let fm = FileManager.default
        if let name = LocalTransferService.davFileName(from: path), path != "/dav/", path != "/dav" {
            let file = inbox.appendingPathComponent(name)
            guard let attrs = try? fm.attributesOfItem(atPath: file.path) else { return [] }
            let size = (attrs[.size] as? Int64) ?? 0
            let modified = (attrs[.modificationDate] as? Date) ?? Date()
            return [LocalTransferService.WebDAVEntry(name: name, isCollection: false, size: size, modified: modified)]
        }
        let urls = (try? fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)) ?? []
        return urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).map { url in
            let attrs = try? fm.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? Int64) ?? 0
            let modified = (attrs?[.modificationDate] as? Date) ?? Date()
            return LocalTransferService.WebDAVEntry(name: url.lastPathComponent, isCollection: false, size: size, modified: modified)
        }
    }

    nonisolated private static func streamFile(on connection: NWConnection, fileURL: URL,
                                               rangeHeader: String?, headOnly: Bool) {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            respond(connection, status: 404, body: "Not found.")
            return
        }
        let total = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int64) ?? 0
        switch HTTPByteRange.parse(rangeHeader, totalLength: total) {
        case .unsatisfiable:
            try? handle.close()
            respond(connection, status: 416, body: "", extraHeaders: ["Content-Range": "bytes */\(total)"])
        case .full, .invalid:
            sendRange(on: connection, handle: handle, start: 0, end: total - 1, total: total,
                      status: 200, headOnly: headOnly)
        case .satisfiable(let range):
            sendRange(on: connection, handle: handle, start: range.start, end: range.end, total: total,
                      status: 206, headOnly: headOnly)
        }
    }

    // swiftlint:disable:next function_parameter_count
    nonisolated private static func sendRange(on connection: NWConnection, handle: FileHandle,
                                              start: Int64, end: Int64, total: Int64,
                                              status: Int, headOnly: Bool) {
        let length = max(0, end - start + 1)
        var head = "HTTP/1.1 \(status) \(HTTPRequest.reason(status))\r\n"
        head += "Content-Type: application/octet-stream\r\nAccept-Ranges: bytes\r\n"
        if status == 206 {
            head += "Content-Range: bytes \(start)-\(end)/\(total)\r\n"
        }
        head += "Content-Length: \(length)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
        if headOnly || length == 0 {
            try? handle.close()
            connection.cancel()
            return
        }
        do {
            try handle.seek(toOffset: UInt64(start))
        } catch {
            try? handle.close()
            connection.cancel()
            return
        }
        var remaining = length
        func pump() {
            let chunkSize = Int(min(Int64(256 * 1024), remaining))
            guard chunkSize > 0 else {
                try? handle.close()
                connection.cancel()
                return
            }
            do {
                let chunk = try handle.read(upToCount: chunkSize) ?? Data()
                guard !chunk.isEmpty else {
                    try? handle.close()
                    connection.cancel()
                    return
                }
                remaining -= Int64(chunk.count)
                connection.send(content: chunk, completion: .contentProcessed { _ in
                    pump()
                })
            } catch {
                try? handle.close()
                connection.cancel()
            }
        }
        pump()
    }

    nonisolated static func respond(_ connection: NWConnection, status: Int, body: String,
                                    contentType: String = "text/plain; charset=utf-8",
                                    extraHeaders: [String: String] = [:]) {
        let payload = Data(body.utf8)
        var head = "HTTP/1.1 \(status) \(HTTPRequest.reason(status))\r\n"
        head += "Content-Type: \(contentType)\r\n"
        head += "Content-Length: \(payload.count)\r\n"
        for (name, value) in extraHeaders.sorted(by: { $0.key < $1.key }) {
            head += "\(name): \(value)\r\n"
        }
        head += "Cache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n"
        var out = Data(head.utf8)
        out.append(payload)

        connection.send(content: out, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
