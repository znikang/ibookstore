import SwiftUI

/// 家長密碼畫面：解鎖、第一次設定、變更密碼共用。
/// 標題刻意寫得很中性，小孩誤觸叫出來也看不出用途。
struct SecretUnlockView: View {
    enum Mode { case unlock, setup, change, remove }

    @Environment(SecretVault.self) private var vault
    @Environment(\.dismiss) private var dismiss

    let mode: Mode

    @State private var current = ""
    @State private var newPassword = ""
    @State private var confirm = ""
    @State private var message: String? = nil
    @State private var shake = 0
    @FocusState private var focused: Field?

    private enum Field { case current, new, confirm }

    var body: some View {
        NavigationStack {
            Form {
                switch mode {
                case .unlock:
                    Section {
                        SecureField("密碼", text: $current)
                            .focused($focused, equals: .current)
                            .submitLabel(.go)
                            .onSubmit(submit)
                    } footer: { footer }
                case .setup:
                    Section {
                        SecureField("新密碼（至少 \(SecretVault.minimumPasswordLength) 碼）", text: $newPassword)
                            .focused($focused, equals: .new)
                            .submitLabel(.next)
                            .onSubmit { focused = .confirm }
                        SecureField("再輸入一次", text: $confirm)
                            .focused($focused, equals: .confirm)
                            .submitLabel(.done)
                            .onSubmit(submit)
                    } header: {
                        Text("設定家長密碼")
                    } footer: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("在書上長按選「移到秘密書櫃」就能把書藏起來，沒輸入密碼時完全看不到。")
                            Text("之後要看秘密書：點右上角齒輪輸入密碼，或在「I我家書架」標題上長按 1 秒。")
                            if let message { Text(message).foregroundStyle(.red) }
                        }
                    }
                case .remove:
                    Section {
                        SecureField("目前密碼", text: $current)
                            .focused($focused, equals: .current)
                            .submitLabel(.done)
                            .onSubmit(submit)
                    } footer: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("移除後，你放進秘密書櫃的書會全部變回一般的書，所有人都看得到。")
                            Text("書單裡設定為秘密書的書會繼續隱藏，要重新設定密碼才看得到。")
                            if let message { Text(message).foregroundStyle(.red) }
                        }
                    }
                case .change:
                    Section("目前密碼") {
                        SecureField("目前密碼", text: $current)
                            .focused($focused, equals: .current)
                    }
                    Section {
                        SecureField("新密碼（至少 \(SecretVault.minimumPasswordLength) 碼）", text: $newPassword)
                            .focused($focused, equals: .new)
                        SecureField("再輸入一次", text: $confirm)
                            .focused($focused, equals: .confirm)
                            .onSubmit(submit)
                    } header: {
                        Text("新密碼")
                    } footer: { footer }
                }
            }
            .modifier(ShakeEffect(animatableData: CGFloat(shake)))
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(confirmTitle, role: mode == .remove ? .destructive : nil, action: submit)
                        .disabled(!canSubmit)
                }
            }
            .onAppear { focused = mode == .setup ? .new : .current }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private var footer: some View {
        if let message { Text(message).foregroundStyle(.red) }
    }

    private var title: String {
        switch mode {
        case .unlock: return "輸入密碼"
        case .setup: return "家長密碼"
        case .change: return "變更密碼"
        case .remove: return "移除家長密碼"
        }
    }

    private var confirmTitle: String {
        switch mode {
        case .unlock: return "確定"
        case .remove: return "移除"
        case .setup, .change: return "儲存"
        }
    }

    private var canSubmit: Bool {
        switch mode {
        case .unlock, .remove: return !current.isEmpty
        case .setup: return !newPassword.isEmpty && !confirm.isEmpty
        case .change: return !current.isEmpty && !newPassword.isEmpty && !confirm.isEmpty
        }
    }

    private func submit() {
        guard canSubmit else { return }
        switch mode {
        case .unlock:
            handle(vault.unlock(with: current))
        case .remove:
            handle(vault.removePassword(current: current))
        case .setup, .change:
            guard newPassword.count >= SecretVault.minimumPasswordLength else {
                return fail("密碼至少要 \(SecretVault.minimumPasswordLength) 碼。")
            }
            guard newPassword == confirm else {
                return fail("兩次輸入的密碼不一樣。")
            }
            handle(vault.setPassword(newPassword, current: mode == .change ? current : nil))
        }
    }

    private func handle(_ result: SecretVault.UnlockResult) {
        switch result {
        case .success:
            dismiss()
        case .wrongPassword(let remaining):
            fail("密碼錯誤，還可以再試 \(remaining) 次。")
        case .lockedOut(let seconds):
            fail("錯誤次數太多，請 \(seconds) 秒後再試。")
        }
    }

    private func fail(_ text: String) {
        message = text
        current = ""
        withAnimation(.default) { shake += 1 }
    }
}

/// 輸錯時左右晃一下。
private struct ShakeEffect: GeometryEffect {
    var animatableData: CGFloat
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 8 * sin(animatableData * .pi * 4), y: 0))
    }
}
