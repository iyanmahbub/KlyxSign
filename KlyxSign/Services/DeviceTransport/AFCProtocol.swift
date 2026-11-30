//
//  AFCProtocol.swift
//  KlyxSign
//
//  The numeric vocabulary of the Apple File Conduit service: operation codes,
//  open modes and status codes.
//
//  Kept apart from the framing code for the same reason the lockdown keys live in
//  `LockdownFramer.swift`: a magic number that appears twice in a codebase will
//  eventually disagree with itself. Here each appears exactly once, and every
//  unrecognised code still reaches the user as a number instead of being swallowed.
//

import Foundation

// MARK: - AFC protocol vocabulary

/// AFC operation codes, as published for the Apple File Conduit service.
enum AFCOperation: UInt64 {
    case status = 1
    case data = 2
    case readDirectory = 3
    case makeDirectory = 4
    case fileOpen = 5
    case fileOpenResult = 6
    case read = 7
    case write = 8
    case close = 9
    case fileSize = 10
    case fileTell = 11
    case fileTellResult = 12
    case fileLock = 13
    case setFileTime = 14
    case fileSetSize = 15
    case fileInfo = 16
    case deviceInfo = 17
}

/// `FILE_OPEN` modes. The device rejects anything outside this set.
enum AFCOpenMode: UInt64 {
    case readOnly = 1
    case readWrite = 2
    case writeOnly = 3
    case write = 4
    case append = 5
}

/// AFC status codes. Only the ones we can act on are named; the rest keep their
/// number so a failure still tells the user something.
enum AFCStatus {
    static let success: UInt64 = 0
    static let tooMuchData: UInt64 = 13
    static let endOfData: UInt64 = 14
    static let objectNotFound: UInt64 = 8
    static let objectExists: UInt64 = 16
    static let directoryDoesNotExist: UInt64 = 33

    static func describe(_ code: UInt64) -> String {
        switch code {
        case success: return "success"
        case 2: return "invalid operation header"
        case 3: return "device out of resources"
        case 4: return "device read error"
        case 5: return "device write error"
        case 6: return "unknown packet type"
        case 7: return "invalid argument"
        case 8: return "object not found"
        case 9: return "object is a directory"
        case 10: return "permission denied"
        case 11: return "service not connected"
        case 12: return "operation timed out"
        case 13: return "too much data"
        case 14: return "end of data"
        case 15: return "operation not supported"
        case 16: return "object already exists"
        case 17: return "object busy"
        case 18: return "no space left on device"
        case 19: return "operation would block"
        case 20: return "device I/O error"
        case 21: return "operation interrupted"
        case 22: return "operation already in progress"
        case 23: return "device internal error"
        case 30: return "multiplexer error"
        case 31: return "device out of memory"
        case 32: return "not enough data"
        case 33: return "directory does not exist"
        default: return "AFC error \(code)"
        }
    }
}
