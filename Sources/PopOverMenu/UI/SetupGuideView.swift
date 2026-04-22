import SwiftUI

struct SetupGuideView: View {
    let onComplete: () -> Void
    let onSkip: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Text("首次使用配置")
                .font(.headline)

            VStack(alignment: .leading, spacing: 8) {
                Text("请按住 ⌘ 键，完成以下两步：")
                Text("1. 将 📦 拖到所有第三方图标的最右侧（系统图标左侧）")
                Text("2. 将 | 拖到 📦 的左侧")
                    .foregroundColor(.secondary)
                Text("3. | 左侧的所有图标都会被收纳进面板")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .font(.body)

            Text("拖好后点击「完成配置」")
                .font(.caption)
                .foregroundColor(.secondary)

            HStack(spacing: 12) {
                Button("跳过") {
                    onSkip()
                }
                .buttonStyle(.plain)
                .foregroundColor(.secondary)

                Button("完成配置") {
                    onComplete()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding()
        .frame(width: 320, height: 220)
    }
}
