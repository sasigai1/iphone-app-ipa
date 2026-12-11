import SwiftUI

struct LoginView: View {
    @EnvironmentObject var app: AppState
    @State private var server = Prefs.server
    @State private var username = Prefs.lastUsername
    @State private var password = ""
    @State private var displayName = ""
    @State private var registerMode = false
    @State private var busy = false
    @State private var error: String?
    @State private var pulse = false
    @FocusState private var focus: Field?

    enum Field { case server, user, pass, display }

    var body: some View {
        ZStack {
            RadarBackground()
            ScrollView {
                VStack(spacing: 22) {
                    logo.padding(.top, 50)
                    VStack(spacing: 14) {
                        field("服务器地址", icon: "server.rack", text: $server, f: .server, keyboard: .URL)
                        field(registerMode ? "用户名（3-32位字母/数字/下划线）" : "用户名（仅密码登录可留空）", icon: "person.fill", text: $username, f: .user)
                        if registerMode {
                            field("显示名称（可选）", icon: "person.text.rectangle", text: $displayName, f: .display)
                        }
                        HStack(spacing: 10) {
                            Image(systemName: "lock.fill").foregroundStyle(Theme.cyan).frame(width: 22)
                            SecureField(registerMode ? "密码（至少6位）" : "密码", text: $password)
                                .focused($focus, equals: .pass)
                                .submitLabel(.go)
                                .onSubmit { submit() }
                        }
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.subtle))

                        if let e = error {
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                Text(e).font(.footnote)
                                Spacer()
                            }
                            .foregroundStyle(Theme.red)
                            .transition(.opacity)
                        }

                        Button(action: submit) {
                            HStack {
                                if busy { ProgressView().tint(.white) }
                                Text(registerMode ? "注册账号" : "登录")
                            }
                        }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(busy)

                        Button {
                            withAnimation(.spring()) { registerMode.toggle(); error = nil }
                        } label: {
                            Text(registerMode ? "已有账号？返回登录" : "没有账号？注册新用户")
                                .font(.footnote.weight(.medium))
                        }
                        .padding(.top, 2)
                    }
                    .glass(padding: 20, radius: 24)
                    .padding(.horizontal, 20)

                    Text("连接你部署的舆情监控服务端 · 支持 http / https")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                .padding(.bottom, 40)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private var logo: some View {
        VStack(spacing: 12) {
            ZStack {
                ForEach(0..<3) { i in
                    Circle()
                        .stroke(Theme.cyan.opacity(0.35 - Double(i) * 0.1), lineWidth: 1.5)
                        .frame(width: CGFloat(70 + i * 34), height: CGFloat(70 + i * 34))
                        .scaleEffect(pulse ? 1.08 : 0.94)
                        .animation(.easeInOut(duration: 1.8).repeatForever().delay(Double(i) * 0.25), value: pulse)
                }
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 40, weight: .semibold))
                    .foregroundStyle(Theme.accentGradient)
            }
            .frame(height: 150)
            .onAppear { pulse = true }
            Text("舆情哨兵").font(.system(size: 32, weight: .heavy, design: .rounded))
                .foregroundStyle(Theme.accentGradient)
            Text("全网舆情 · 实时雷达").font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private func field(_ ph: String, icon: String, text: Binding<String>, f: Field, keyboard: UIKeyboardType = .default) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(Theme.cyan).frame(width: 22)
            TextField(ph, text: text)
                .keyboardType(keyboard)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focus, equals: f)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.subtle))
    }

    private func submit() {
        guard !busy else { return }
        focus = nil
        error = nil
        if password.isEmpty { error = "请输入密码"; return }
        busy = true
        Task {
            defer { busy = false }
            do {
                if registerMode {
                    try await app.register(server: server, username: username, password: password, displayName: displayName)
                    Haptics.success()
                    Toast.show("注册成功，正在登录…")
                }
                try await app.login(server: server, username: username, password: password)
                Haptics.success()
            } catch {
                Haptics.error()
                withAnimation { self.error = error.localizedDescription }
            }
        }
    }
}
