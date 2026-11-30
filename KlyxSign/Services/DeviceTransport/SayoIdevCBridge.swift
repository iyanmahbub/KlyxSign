//
//  SayoIdevCBridge.swift
//  KlyxSign
//
//  The C ABI declared in `Engines/KlyxSignerUI/Sources/sayoidev.h`, implemented in
//  Swift so `Engines/KlyxSignerUI` compiles unchanged.
//
//  Six symbols, no more:
//
//      SayoCancel *sayo_idev_cancel_new(void);
//      void sayo_idev_cancel_signal(const SayoCancel *c);
//      void sayo_idev_cancel_free(SayoCancel *c);
//      int32_t sayo_idev_pair_host(const char *name, const char *model, const char *out_path,
//                                  sayo_idev_ready_cb ready, sayo_idev_pin_cb pin, void *ctx,
//                                  const SayoCancel *cancel, char *err, size_t err_len);
//      int32_t sayo_idev_check(const char *pairing_path, const char *addr, uint16_t port,
//                              char *out, size_t out_len, char *err, size_t err_len);
//      int32_t sayo_idev_install(const char *pairing_path, const char *addr, uint16_t port,
//                                const char *ipa_path, sayo_idev_progress_cb progress, void *ctx,
//                                char *err, size_t err_len);
//
//  Three ABI details are load-bearing and worth stating plainly:
//
//   * `SayoCancel` is an opaque C struct, so `sayo_idev.h` only ever passes the
//     pointer back to us. These functions take and return `UnsafeRawPointer` /
//     `UnsafeMutableRawPointer`, which is the same ABI as a pointer to an
//     incomplete struct on every platform this builds for. The handle itself is a
//     retained Swift object.
//   * Every function is synchronous, because the vendored caller invokes it on a
//     detached thread and expects it to block. The Swift implementations are
//     `async`, so each entry point hops onto the cooperative executor and waits —
//     see `blocking(_:)` for why that is safe here.
//   * Error and output strings are written into the caller's buffer, truncated to
//     `len - 1` and always NUL-terminated, exactly as the previous implementation
//     did. A NULL pointer with a zero length means "I do not want the output" and
//     is not an error; a NULL required argument is, and reports "missing argument"
//     so the host-side ABI smoke test can tell us apart from a stub.
//
//  `sayo_idev_string_free` is an addition, not a replacement: the one-shot
//  callbacks hand out `strdup`-allocated strings, and a caller that wants to free
//  them has no declared way to. It is exported so that remains true even if a
//  future header adopts it.
//

import Foundation
import KlyxShared

// MARK: - Cancellation token

/// Backs the opaque `SayoCancel *`. Retained for the caller, released by
/// `sayo_idev_cancel_free`, and signalled from any thread by
/// `sayo_idev_cancel_signal`.
private final class CancelToken {
    private let lock = NSLock()
    private var signalled = false

    func signal() {
        lock.lock()
        signalled = true
        lock.unlock()
    }

    var isSignalled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return signalled
    }
}

// MARK: - Exports

@_cdecl("sayo_idev_cancel_new")
func klyxIdevCancelNew() -> UnsafeMutableRawPointer? {
    Unmanaged.passRetained(CancelToken()).toOpaque()
}

@_cdecl("sayo_idev_cancel_signal")
func klyxIdevCancelSignal(_ cancel: UnsafeRawPointer?) {
    guard let cancel else { return }
    Unmanaged<CancelToken>.fromOpaque(cancel).takeUnretainedValue().signal()
}

@_cdecl("sayo_idev_cancel_free")
func klyxIdevCancelFree(_ cancel: UnsafeMutableRawPointer?) {
    guard let cancel else { return }
    Unmanaged<CancelToken>.fromOpaque(cancel).release()
}

/// Frees a string handed out by the one-shot callbacks. A no-op on NULL, so it is
/// safe to call on every path.
@_cdecl("sayo_idev_string_free")
func klyxIdevStringFree(_ text: UnsafeMutablePointer<CChar>?) {
    guard let text else { return }
    free(UnsafeMutableRawPointer(text))
}

// MARK: - pair_host

/// Waits for this iPhone to pair: advertises a pairable host, shows the code, and
/// writes the pairing record. Returns 0, -1 (error) or -2 (cancelled).
@_cdecl("sayo_idev_pair_host")
func klyxIdevPairHost(_ name: UnsafePointer<CChar>?,
                      _ model: UnsafePointer<CChar>?,
                      _ outputPath: UnsafePointer<CChar>?,
                      _ ready: (@convention(c) (UInt16, UnsafePointer<CChar>?, UnsafeMutableRawPointer?) -> Void)?,
                      _ pin: (@convention(c) (UnsafePointer<CChar>?, UnsafeMutableRawPointer?) -> Void)?,
                      _ context: UnsafeMutableRawPointer?,
                      _ cancel: UnsafeRawPointer?,
                      _ error: UnsafeMutablePointer<CChar>?,
                      _ errorLength: Int) -> Int32 {
    guard let name, let outputPath else {
        writeBuffer("missing argument", into: error, capacity: errorLength)
        return -1
    }
    // `name` is the Bonjour instance name the iPhone lists; `model` is reserved by
    // the header for a device model string and no caller fills it in. It is part of
    // the ABI, so it stays in the signature and out of the exchange.
    guard let hostName = optionalString(name) else {
        writeBuffer("missing argument", into: error, capacity: errorLength)
        return -1
    }
    guard isTransportAvailable(error, capacity: errorLength) else { return -1 }

    let server = PairingHostServer(name: hostName,
                                   outputURL: URL(fileURLWithPath: String(cString: outputPath)))
    let token = cancel.map { Unmanaged<CancelToken>.fromOpaque($0).takeUnretainedValue() }
    let readyRelay = ReadyRelay(callback: ready, context: context)
    let pinRelay = PinRelay(callback: pin, context: context)

    let outcome = blocking {
        try await server.run(ready: { port, json in readyRelay.dispatch(port: port, json: json) },
                             pin: { code in pinRelay.dispatch(code) },
                             isCancelled: { token?.isSignalled ?? false })
    }
    server.stop()

    switch outcome {
    case .success:
        return 0
    case .failure(let failure):
        return report(failure, cancelled: token?.isSignalled ?? false,
                      into: error, capacity: errorLength)
    }
}

// MARK: - check

/// Opens the pairing tunnel and reports how many services the device lists.
/// Returns 0 with a summary in `out`, -1 with a reason in `err`.
@_cdecl("sayo_idev_check")
func klyxIdevCheck(_ pairingPath: UnsafePointer<CChar>?,
                   _ address: UnsafePointer<CChar>?,
                   _ port: UInt16,
                   _ output: UnsafeMutablePointer<CChar>?,
                   _ outputLength: Int,
                   _ error: UnsafeMutablePointer<CChar>?,
                   _ errorLength: Int) -> Int32 {
    guard let pairingPath, let address else {
        writeBuffer("missing argument", into: error, capacity: errorLength)
        return -1
    }
    guard output != nil || outputLength == 0 else {
        writeBuffer("missing argument", into: error, capacity: errorLength)
        return -1
    }
    guard isTransportAvailable(error, capacity: errorLength) else { return -1 }

    let endpoint = TunnelEndpoint(host: String(cString: address), port: port)
    guard endpoint.isValid else {
        writeBuffer("invalid tunnel address \(endpoint.description)",
                    into: error, capacity: errorLength)
        return -1
    }
    let service = PairingService(endpoint: endpoint,
                                 recordURL: URL(fileURLWithPath: String(cString: pairingPath)))

    let outcome = blocking { () async throws -> [String] in
        defer { service.cancel() }
        let record = try? service.loadRecord()
        try await service.openSession(record: record)
        return try await service.discoverServices()
    }

    switch outcome {
    case .success(let services):
        writeBuffer(serviceSummary(services), into: output, capacity: outputLength)
        return 0
    case .failure(let failure):
        return report(failure, into: error, capacity: errorLength)
    }
}

// MARK: - install

/// Uploads and installs an IPA through the pairing tunnel.
/// Returns 0 on completion, -1 with a reason in `err`.
@_cdecl("sayo_idev_install")
func klyxIdevInstall(_ pairingPath: UnsafePointer<CChar>?,
                     _ address: UnsafePointer<CChar>?,
                     _ port: UInt16,
                     _ ipaPath: UnsafePointer<CChar>?,
                     _ progress: (@convention(c) (UInt64, UnsafePointer<CChar>?, UnsafeMutableRawPointer?) -> Void)?,
                     _ context: UnsafeMutableRawPointer?,
                     _ error: UnsafeMutablePointer<CChar>?,
                     _ errorLength: Int) -> Int32 {
    guard let pairingPath, let address, let ipaPath else {
        writeBuffer("missing argument", into: error, capacity: errorLength)
        return -1
    }
    guard isTransportAvailable(error, capacity: errorLength) else { return -1 }

    let endpoint = TunnelEndpoint(host: String(cString: address), port: port)
    guard endpoint.isValid else {
        writeBuffer("invalid tunnel address \(endpoint.description)",
                    into: error, capacity: errorLength)
        return -1
    }
    let transport = AppInstallerTransport(
        endpoint: endpoint,
        recordURL: URL(fileURLWithPath: String(cString: pairingPath))
    )
    let relay = ProgressRelay(callback: progress, context: context)
    let archive = URL(fileURLWithPath: String(cString: ipaPath))

    let outcome = blocking {
        try await transport.install(ipaAt: archive) { percent, stage in
            relay.dispatch(percent: percent, stage: stage)
        }
    }

    switch outcome {
    case .success:
        return 0
    case .failure(let failure):
        return report(failure, into: error, capacity: errorLength)
    }
}

// MARK: - Shared helpers

/// Result codes the header documents.
private enum BridgeStatus {
    static let success: Int32 = 0
    static let error: Int32 = -1
    static let cancelled: Int32 = -2
}

private enum BridgeError: LocalizedError {
    case incomplete

    var errorDescription: String? { "The pairing transport did not finish." }
}

/// Simulator builds have no LocalDevVPN and no pairing service. Refusing with a
/// named reason is what the previous stub did, and it is still the right answer:
/// a connection timeout here would describe the wrong problem.
private func isTransportAvailable(_ error: UnsafeMutablePointer<CChar>?, capacity: Int) -> Bool {
    #if targetEnvironment(simulator)
    writeBuffer("Pairing is unavailable in the iOS Simulator.", into: error, capacity: capacity)
    return false
    #else
    return true
    #endif
}

/// Maps a Swift failure onto the header's return codes and error buffer.
private func report(_ failure: Error,
                    cancelled: Bool = false,
                    into error: UnsafeMutablePointer<CChar>?,
                    capacity: Int) -> Int32 {
    if cancelled || failure is CancellationError {
        writeBuffer("cancelled", into: error, capacity: capacity)
        return BridgeStatus.cancelled
    }
    if let pairingError = failure as? PairingServiceError, case .cancelled = pairingError {
        writeBuffer("cancelled", into: error, capacity: capacity)
        return BridgeStatus.cancelled
    }
    if let tunnelError = failure as? TunnelError, case .cancelled = tunnelError {
        writeBuffer("cancelled", into: error, capacity: capacity)
        return BridgeStatus.cancelled
    }
    writeBuffer(describe(failure), into: error, capacity: capacity)
    return BridgeStatus.error
}

/// The message the C caller sees. Every transport error is `LocalizedError`; the
/// fallback keeps an unexpected error from being swallowed.
private func describe(_ failure: Error) -> String {
    if let localized = failure as? LocalizedError, let text = localized.errorDescription {
        return text
    }
    return failure.localizedDescription
}

/// Copies `text` into a caller-owned C buffer, truncating to `capacity - 1` bytes
/// and always NUL-terminating. A NULL buffer means the caller wants no output.
private func writeBuffer(_ text: String, into buffer: UnsafeMutablePointer<CChar>?, capacity: Int) {
    guard let buffer, capacity > 0 else { return }
    let bytes = Array(text.utf8.prefix(capacity - 1))
    for (index, byte) in bytes.enumerated() {
        buffer[index] = CChar(bitPattern: byte)
    }
    buffer[bytes.count] = 0
}

private func optionalString(_ pointer: UnsafePointer<CChar>?) -> String? {
    guard let pointer else { return nil }
    let text = String(cString: pointer)
    return text.isEmpty ? nil : text
}

/// What `sayo_idev_check` writes into `out`.
private func serviceSummary(_ services: [String]) -> String {
    // Deliberately plain: the vendored caller prefixes its own check mark.
    guard !services.isEmpty else { return "0 services over the pairing tunnel" }
    return "\(services.count) service(s) over the pairing tunnel: "
        + services.joined(separator: ", ")
}

// MARK: - Blocking bridge

/// Runs async work to completion on the calling (non-main) thread.
///
/// The C entry points must block, and the transport is written with `async/await`.
/// Blocking the cooperative pool is normally a deadlock risk, so this is only ever
/// entered from a thread the caller already detached — which is exactly how the
/// vendored caller uses it (`Thread.detachNewThread` for pairing, `Task.detached`
/// for check and install). The pool keeps a spare width, and the inner task never
/// blocks on anything but the network.
private func blocking<T>(_ operation: @escaping () async throws -> T) -> Result<T, Error> {
    let semaphore = DispatchSemaphore(value: 0)
    let box = ResultBox<T>()
    Task.detached(priority: .userInitiated) {
        do {
            box.store(.success(try await operation()))
        } catch {
            box.store(.failure(error))
        }
        semaphore.signal()
    }
    semaphore.wait()
    return box.load() ?? .failure(BridgeError.incomplete)
}

private final class ResultBox<T> {
    private let lock = NSLock()
    private var stored: Result<T, Error>?

    func store(_ result: Result<T, Error>) {
        lock.lock()
        stored = result
        lock.unlock()
    }

    func load() -> Result<T, Error>? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}

// MARK: - Callback relays

/// A reusable NUL-terminated buffer. The high-frequency progress callback would
/// otherwise leak one `strdup` per chunk, and the header gives the receiver no way
/// to free what it is handed; one buffer that is rewritten before each call is
/// both bounded and sufficient, because C callbacks copy before returning.
private final class CStringSlot {
    private let capacity: Int
    private let storage: UnsafeMutablePointer<CChar>

    init(capacity: Int = 256) {
        let size = max(2, capacity)
        self.capacity = size
        self.storage = UnsafeMutablePointer<CChar>.allocate(capacity: size)
        storage.update(repeating: 0, count: size)
    }

    deinit {
        storage.deallocate()
    }

    func write(_ text: String) -> UnsafePointer<CChar>? {
        let bytes = Array(text.utf8.prefix(capacity - 1))
        for (index, byte) in bytes.enumerated() {
            storage[index] = CChar(bitPattern: byte)
        }
        storage[bytes.count] = 0
        return UnsafePointer(storage)
    }
}

private final class ProgressRelay {
    private let callback: (@convention(c) (UInt64, UnsafePointer<CChar>?, UnsafeMutableRawPointer?) -> Void)?
    private let context: UnsafeMutableRawPointer?
    private let slot = CStringSlot()

    init(callback: (@convention(c) (UInt64, UnsafePointer<CChar>?, UnsafeMutableRawPointer?) -> Void)?,
         context: UnsafeMutableRawPointer?) {
        self.callback = callback
        self.context = context
    }

    func dispatch(percent: Int, stage: String) {
        guard let callback else { return }
        callback(UInt64(clamping: percent), slot.write(stage), context)
    }
}

/// One-shot callbacks hand out `strdup`-allocated copies, because the receiver may
/// hold on to them past the call. `sayo_idev_string_free` is exported for exactly
/// these; the vendored caller copies immediately, so nothing is expected to leak.
private final class ReadyRelay {
    private let callback: (@convention(c) (UInt16, UnsafePointer<CChar>?, UnsafeMutableRawPointer?) -> Void)?
    private let context: UnsafeMutableRawPointer?

    init(callback: (@convention(c) (UInt16, UnsafePointer<CChar>?, UnsafeMutableRawPointer?) -> Void)?,
         context: UnsafeMutableRawPointer?) {
        self.callback = callback
        self.context = context
    }

    func dispatch(port: UInt16, json: String) {
        guard let callback else { return }
        callback(port, strdup(json), context)
    }
}

private final class PinRelay {
    private let callback: (@convention(c) (UnsafePointer<CChar>?, UnsafeMutableRawPointer?) -> Void)?
    private let context: UnsafeMutableRawPointer?

    init(callback: (@convention(c) (UnsafePointer<CChar>?, UnsafeMutableRawPointer?) -> Void)?,
         context: UnsafeMutableRawPointer?) {
        self.callback = callback
        self.context = context
    }

    func dispatch(_ code: String) {
        guard let callback else { return }
        callback(strdup(code), context)
    }
}
