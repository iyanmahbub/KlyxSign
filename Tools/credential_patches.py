"""Post-presentation vendor deltas for credential registration and migration.

Called by klyx-engine-patches.py; its checked, idempotent replace() helper
refuses an unexpected upstream shape rather than partly applying semantics.
"""


def apply(replace):
    changes = [
        ("Services.swift",
         '''    static func set(_ value: String, for key: String) {''',
         '''    @discardableResult
    static func set(_ value: String, for key: String) -> OSStatus {'''),
        ("Services.swift",
         '''        SecItemDelete(q as CFDictionary)
        var add = q
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)''',
         '''        let fields: [String: Any] = [kSecValueData as String: data,
                                     kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let update = SecItemUpdate(q as CFDictionary, fields as CFDictionary)
        guard update == errSecItemNotFound else { return update }
        return SecItemAdd(q.merging(fields) { _, new in new } as CFDictionary, nil)
    }

    static func storeVerified(_ value: String, for key: String) throws {
        let status = set(value, for: key)
        guard status == errSecSuccess else { throw SayoError("Keychain write failed (OSStatus \\(status)). The identity was not saved.") }
        guard read(key, service: service).value == value else { throw SayoError("Keychain read-back failed. The identity was not saved.") }'''),
        ("Services.swift",
         '''        if let current = read(key, service: service) { return current }
        guard let legacy = read(key, service: legacyService) else { return nil }
        set(legacy, for: key)
        return legacy''',
         '''        let current = read(key, service: service)
        // Locked/denied is not "missing". Never replace an unreadable item.
        guard current.status == errSecItemNotFound else { return current.value }
        guard let legacy = read(key, service: legacyService).value,
              set(legacy, for: key) == errSecSuccess else { return nil }
        return read(key, service: service).value'''),
        ("Services.swift",
         '''private static func read(_ key: String, service: String) -> String?''',
         '''private static func read(_ key: String, service: String) -> (status: OSStatus, value: String?)'''),
        ("Services.swift",
         '''        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)''',
         '''        let status = SecItemCopyMatching(q as CFDictionary, &out)
        guard status == errSecSuccess, let data = out as? Data else { return (status, nil) }
        return (status, String(data: data, encoding: .utf8))'''),
        ("AppState.swift",
         '''        if !devCerts.isEmpty && !devCerts.contains(identity.certificate) {''',
         '''        if !devCerts.contains(identity.certificate) {'''),
        ("AppState.swift",
         '''        try p12.write(to: dir.appendingPathComponent("cert.p12"))
        try profile.write(to: dir.appendingPathComponent("profile.mobileprovision"))
        Keychain.set(password, for: "p12." + id.uuidString)''',
         '''        let passwordKey = "p12." + id.uuidString
        do {
            let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            try p12.write(to: dir.appendingPathComponent("cert.p12"), options: options)
            try profile.write(to: dir.appendingPathComponent("profile.mobileprovision"), options: options)
            try Keychain.storeVerified(password, for: passwordKey)
        } catch {
            // Only this new UUID. Never replace, unselect or delete another identity.
            Keychain.delete(passwordKey)
            try? Paths.fm.removeItem(at: dir)
            throw error
        }'''),
        ("AppState.swift",
         '''              let m = try? Data(contentsOf: dir.appendingPathComponent(c.profileFile)) else { return nil }
        return (p, m, Keychain.get("p12." + c.id.uuidString) ?? "")''',
         '''              let m = try? Data(contentsOf: dir.appendingPathComponent(c.profileFile)),
              let password = Keychain.get("p12." + c.id.uuidString) else { return nil }
        return (p, m, password)'''),
        ("AppleID.swift",
         '''    static func saveSession(_ s: AppleSession, for id: UUID) {
        if let d = try? JSONEncoder().encode(s), let str = String(data: d, encoding: .utf8) {
            Keychain.set(str, for: "appleid.session." + id.uuidString)
        }
    }''',
         '''    static func saveSession(_ s: AppleSession, for id: UUID) throws {
        let data = try JSONEncoder().encode(s)
        try Keychain.storeVerified(String(decoding: data, as: UTF8.self), for: "appleid.session." + id.uuidString)
    }'''),
        ("AppleIDViews.swift",
         '''            Keychain.set(tag, for: "appleid.keytag." + id.uuidString)
            add(L("Certificate ready"))''',
         '''            // Publish the account record only after its credentials have been read back.
            add(L("Certificate ready"))'''),
        ("AppleIDViews.swift",
         '''            try der.write(to: dir.appendingPathComponent("cert.der"))
            AppleAccount.saveSession(s, for: id)
            Keychain.set(password, for: "appleid.password." + id.uuidString)''',
         '''            do {
                try der.write(to: dir.appendingPathComponent("cert.der"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                try Keychain.storeVerified(tag, for: "appleid.keytag." + id.uuidString)
                try AppleAccount.saveSession(s, for: id)
                try Keychain.storeVerified(password, for: "appleid.password." + id.uuidString)
            } catch {
                for prefix in ["appleid.keytag.", "appleid.session.", "appleid.password."] { Keychain.delete(prefix + id.uuidString) }
                try? FileManager.default.removeItem(at: dir)
                // The account's signing key can belong to other enrollments; keep it.
                throw error
            }'''),
    ]
    return [(name + " credential lifecycle", replace("Engines/KlyxSignerUI/Sources/" + name,
                                                     old, new, "credential lifecycle"))
            for name, old, new in changes]
