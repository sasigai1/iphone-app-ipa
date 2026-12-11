import SwiftUI

struct MeView: View {
    @EnvironmentObject var app: AppState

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
                    MeItem(title: "本地数据 · 备份与导出", icon: "externaldrive.fill.badge.timemachine", color: Theme.pink, sub: "本机快照 · 导出/导入 JSON · 恢复", dest: AnyView(BackupsView()))
                ])
                group("其他", [
                    MeItem(title: "设置", icon: "gearshape.fill", color: .gray, sub: "通知 · 后台采集 · 外观 · 数据保留", dest: AnyView(SettingsView())),
                    MeItem(title: "关于舆情哨兵", icon: "info.circle.fill", color: Theme.cyan, sub: "版本与功能 · 各平台采集方式", dest: AnyView(AboutView()))
                ])
            }
            .padding(16)
        }
        .background(RadarBackground())
        .navigationTitle("我的")
    }

    private var profile: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(Theme.accentGradient).frame(width: 58, height: 58)
                Image(systemName: "iphone.radiowaves.left.and.right").font(.system(size: 24, weight: .bold)).foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("本机模式").font(.title3.bold())
                HStack(spacing: 6) {
                    Pill(text: "无服务器", color: Theme.cyan, icon: "lock.shield")
                    Pill(text: app.liveConnected ? "引擎运行中" : "引擎空闲", color: app.liveConnected ? Theme.green : .gray)
                }
                Text("采集、分析、预警全部在本机完成").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
        }
        .glass(padding: 16, radius: 22, tint: Theme.violet)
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
