import SwiftUI

struct MeView: View {
    @EnvironmentObject var app: AppState
    @State private var confirmLogout = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                profile
                group("数据采集", [
                    MeItem(title: "平台账号 / Cookie", icon: "key.horizontal.fill", color: Theme.amber, sub: "App 内登录自动获取 Cookie", dest: AnyView(CookieManagerView())),
                    MeItem(title: "平台健康与开关", icon: "waveform.path.ecg.rectangle.fill", color: Theme.green, sub: "成功率 · 启停渠道 · 能力", dest: AnyView(PlatformsView())),
                    MeItem(title: "内容与人物追踪", icon: "scope", color: Theme.cyan, sub: "互动快照 · 生命周期", dest: AnyView(TrackingView()))
                ])
                group("智能与系统", [
                    MeItem(title: "学习与自适应", icon: "brain.head.profile", color: Theme.violet, sub: "情感校准 · 预警阈值 · 采集频率", dest: AnyView(LearningView())),
                    MeItem(title: "系统状态", icon: "cpu.fill", color: Theme.blue, sub: "运行统计 · 错误日志 · 审计", dest: AnyView(SystemView())),
                    MeItem(title: "备份与恢复", icon: "externaldrive.fill.badge.timemachine", color: Theme.pink, sub: "手动备份 · 一键恢复", dest: AnyView(BackupsView()))
                ])
                if app.isAdmin {
                    group("管理", [
                        MeItem(title: "用户管理", icon: "person.2.fill", color: Theme.red, sub: "角色 · 启停 · 重置密码 · 强制下线", dest: AnyView(UsersView()))
                    ])
                }
                group("其他", [
                    MeItem(title: "设置", icon: "gearshape.fill", color: .gray, sub: "通知 · 外观 · 服务器参数", dest: AnyView(SettingsView())),
                    MeItem(title: "隐藏云盘", icon: "lock.icloud.fill", color: Theme.violet, sub: "二级口令访问", dest: AnyView(DriveView())),
                    MeItem(title: "关于舆情哨兵", icon: "info.circle.fill", color: Theme.cyan, sub: "版本与功能", dest: AnyView(AboutView()))
                ])
                Button(role: .destructive) { confirmLogout = true } label: {
                    Label("退出登录", systemImage: "rectangle.portrait.and.arrow.right").frame(maxWidth: .infinity)
                }
                .buttonStyle(PrimaryButtonStyle(color: Theme.red.opacity(0.85)))
                .padding(.top, 4)
            }
            .padding(16)
        }
        .background(RadarBackground())
        .navigationTitle("我的")
        .confirmationDialog("确定退出登录？", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("退出", role: .destructive) { Task { await app.logout() } }
        }
    }

    private var profile: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(Theme.accentGradient).frame(width: 58, height: 58)
                Text(String(app.username.prefix(1)).uppercased()).font(.system(size: 26, weight: .heavy, design: .rounded)).foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(app.username.isEmpty ? "未知用户" : app.username).font(.title3.bold())
                HStack(spacing: 6) {
                    Pill(text: roleName(app.role), color: app.isAdmin ? Theme.red : Theme.cyan, icon: "person.badge.shield.checkmark")
                    Pill(text: app.liveConnected ? "实时在线" : "离线", color: app.liveConnected ? Theme.green : .gray)
                }
                Text(app.server).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
        }
        .glass(padding: 16, radius: 22, tint: Theme.violet)
    }

    private func roleName(_ r: String) -> String {
        switch r { case "admin": return "管理员"; case "viewer": return "只读"; default: return "用户" }
    }

    private func group(_ title: String, _ items: [MeItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.caption.weight(.bold)).foregroundStyle(.secondary).padding(.leading, 4)
            VStack(spacing: 0) {
                ForEach(items) { it in
                    NavigationLink { it.dest } label: {
                        HStack(spacing: 12) {
                            Image(systemName: it.icon)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 32, height: 32)
                                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(it.color.gradient))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(it.title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary)
                                Text(it.sub).font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if it.id != items.last?.id { Divider().padding(.leading, 44).opacity(0.4) }
                }
            }
            .glass(padding: 12)
        }
    }
}

struct MeItem: Identifiable {
    let id = UUID()
    let title: String
    let icon: String
    let color: Color
    let sub: String
    let dest: AnyView
}
