import SwiftUI

// 设置类页面的样式（参考 Claude App 的设置页）：
// 黑色线条图标 + 黑字，右边的数值灰色，分区标题是小号灰字，行高统一。

/// 线条图标 + 文字。颜色跟随所在的行：普通行是黑色，删除类按钮仍是红色。
struct SettingsLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 14) {
            configuration.icon
                .font(.system(size: 19, weight: .regular))
                .symbolRenderingMode(.monochrome)
                .frame(width: 26)
            configuration.title
                // 分隔线从文字开始，和图二一样
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
    }
}

extension LabelStyle where Self == SettingsLabelStyle {
    static var settings: SettingsLabelStyle { SettingsLabelStyle() }
}

extension View {
    /// 设置页的分区标题：小号灰字
    func settingsHeader() -> some View {
        self
            .font(.system(size: 14))
            .foregroundStyle(.secondary)
            .textCase(nil)
    }

    /// 设置类列表：线条图标、统一行高
    func settingsList() -> some View {
        self
            .labelStyle(.settings)
            .environment(\.defaultMinListRowHeight, 52)
    }
}

/// 设置页的分区（标题用小号灰字）
struct SettingsSection<Content: View, Footer: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content
    @ViewBuilder var footer: () -> Footer

    var body: some View {
        Section {
            content()
        } header: {
            Text(title)
                .settingsHeader()
        } footer: {
            footer()
        }
    }
}

extension SettingsSection where Footer == EmptyView {
    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
        self.footer = { EmptyView() }
    }
}

extension SettingsSection {
    init(_ title: String,
         @ViewBuilder content: @escaping () -> Content,
         @ViewBuilder footer: @escaping () -> Footer) {
        self.title = title
        self.content = content
        self.footer = footer
    }
}
