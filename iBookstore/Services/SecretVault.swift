import Foundation
import CryptoKit
import Observation

/// 秘密書櫃（家長鎖）。
///
/// - 密碼只存加鹽雜湊，放在 Keychain（僅限本機、裝置解鎖時可讀）。
/// - 被鎖住的書在未解鎖時完全不會出現在任何畫面。
/// - App 進背景或閒置一段時間後自動上鎖。
/// - 連續輸錯會暫時鎖定，避免小孩亂猜。
@MainActor
@Observable
final class SecretVault {
    enum UnlockResult: Equatable {
        case success
        case wrongPassword(remainingAttempts: Int)
        case lockedOut(seconds: Int)
    }

    /// 解鎖後多久沒操作就自動上鎖。
    static let autoLockInterval: TimeInterval = 5 * 60
    static let minimumPasswordLength = 4
    private static let maxAttempts = 5
    private static let lockoutDuration: TimeInterval = 30

    private static let account = "vault"
    private static let installedKey = "vault.installed"

    private struct Stored: Codable {
        var salt: Data
        var hash: Data
        var lockedIDs: [String]
    }

    private(set) var hasPassword = false
    private(set) var isUnlocked = false
    private(set) var lockedIDs: Set<String> = []

    @ObservationIgnored private var salt = Data()
    @ObservationIgnored private var hash = Data()
    @ObservationIgnored private var failedAttempts = 0
    @ObservationIgnored private var lockoutUntil: Date?
    @ObservationIgnored private var autoLockTask: Task<Void, Never>?
    /// 正在閱讀時暫停閒置上鎖（切到背景仍會立刻上鎖）。
    @ObservationIgnored var pausesAutoLock = false {
        didSet { if !pausesAutoLock { touch() } }
    }

    init() {
        // Keychain 在刪除 App 後仍會保留；重新安裝時清掉舊的密碼。
        if !UserDefaults.standard.bool(forKey: Self.installedKey) {
            Keychain.delete(Self.account)
            UserDefaults.standard.set(true, forKey: Self.installedKey)
        }
        if let data = Keychain.read(Self.account),
           let stored = try? JSONDecoder().decode(Stored.self, from: data) {
            salt = stored.salt
            hash = stored.hash
            lockedIDs = Set(stored.lockedIDs)
            hasPassword = !hash.isEmpty
        }
    }

    // MARK: - 查詢

    func isLocked(_ id: String) -> Bool { lockedIDs.contains(id) }

    // MARK: - 解鎖 / 上鎖

    func unlock(with password: String) -> UnlockResult {
        let result = verify(password)
        if result == .success {
            isUnlocked = true
            touch()
        }
        return result
    }

    /// 檢查密碼。解鎖、改密碼、移除密碼共用同一個錯誤次數限制，避免被拿來亂猜。
    private func verify(_ password: String) -> UnlockResult {
        if let until = lockoutUntil, until > .now {
            return .lockedOut(seconds: Int(until.timeIntervalSinceNow.rounded(.up)))
        }
        guard hasPassword, Self.derive(password, salt: salt) == hash else {
            failedAttempts += 1
            if failedAttempts >= Self.maxAttempts {
                failedAttempts = 0
                lockoutUntil = .now.addingTimeInterval(Self.lockoutDuration)
                return .lockedOut(seconds: Int(Self.lockoutDuration))
            }
            return .wrongPassword(remainingAttempts: Self.maxAttempts - failedAttempts)
        }
        failedAttempts = 0
        lockoutUntil = nil
        return .success
    }

    func lock() {
        autoLockTask?.cancel()
        autoLockTask = nil
        isUnlocked = false
    }

    /// 使用者有操作時呼叫，重新計算自動上鎖時間。
    func touch() {
        guard isUnlocked else { return }
        autoLockTask?.cancel()
        autoLockTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.autoLockInterval))
            guard !Task.isCancelled, let self else { return }
            if self.pausesAutoLock { self.touch() } else { self.lock() }
        }
    }

    // MARK: - 密碼

    /// 第一次設定時 `current` 傳 nil；變更密碼時必須提供舊密碼。
    func setPassword(_ newPassword: String, current: String?) -> UnlockResult {
        if hasPassword {
            let result = verify(current ?? "")
            guard result == .success else { return result }
        }
        salt = Self.randomSalt()
        hash = Self.derive(newPassword, salt: salt)
        hasPassword = true
        isUnlocked = true
        touch()
        persist()
        return .success
    }

    /// 移除家長密碼：手動藏起來的書全部變回一般書。
    /// 書單標記 secret 的書仍會隱藏，直到重新設定密碼。
    func removePassword(current: String) -> UnlockResult {
        let result = verify(current)
        guard result == .success else { return result }
        salt = Data()
        hash = Data()
        lockedIDs = []
        hasPassword = false
        lock()
        Keychain.delete(Self.account)
        return .success
    }

    // MARK: - 鎖定書籍

    func setLocked(_ locked: Bool, id: String) {
        guard hasPassword else { return }
        if locked {
            lockedIDs.insert(id)
        } else {
            // 只有家長模式下才能把書移出秘密書櫃
            guard isUnlocked else { return }
            lockedIDs.remove(id)
        }
        persist()
    }

    // MARK: - 私有

    private func persist() {
        let stored = Stored(salt: salt, hash: hash, lockedIDs: lockedIDs.sorted())
        if let data = try? JSONEncoder().encode(stored) {
            Keychain.save(data, account: Self.account)
        }
    }

    private static func randomSalt() -> Data {
        Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
    }

    /// 加鹽並重複雜湊，讓暴力破解變慢。
    private static func derive(_ password: String, salt: Data) -> Data {
        var digest = Data(SHA256.hash(data: salt + Data(password.utf8)))
        for _ in 0..<20_000 {
            digest = Data(SHA256.hash(data: digest + salt))
        }
        return digest
    }
}
