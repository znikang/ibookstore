import SwiftUI

/// 上方的分類篩選列。「全部」顯示所有書；點某個分類會把它隱藏（可同時隱藏多個），再點一次恢復。
struct CategoryBar: View {
    let sections: [ShelfSection]
    let hidden: Set<String>
    let onToggle: (String) -> Void
    let onShowAll: () -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                allChip
                ForEach(sections) { section in
                    chip(section)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    private var allChip: some View {
        let selected = hidden.isEmpty
        return Button(action: onShowAll) {
            Text("全部")
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background(Capsule().fill(selected ? Color.accentColor : Color(.secondarySystemBackground)))
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.15), value: selected)
    }

    /// 分類標籤：顯示中＝一般樣式；被隱藏＝變灰加刪除線。
    private func chip(_ section: ShelfSection) -> some View {
        let isHidden = hidden.contains(section.id)
        return Button { onToggle(section.id) } label: {
            Text(section.name)
                .font(.subheadline)
                .strikethrough(isHidden, color: .secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .foregroundStyle(isHidden ? Color.secondary : Color.primary)
                .background(Capsule().fill(Color(.secondarySystemBackground)))
                .opacity(isHidden ? 0.5 : 1)
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.15), value: isHidden)
    }
}
