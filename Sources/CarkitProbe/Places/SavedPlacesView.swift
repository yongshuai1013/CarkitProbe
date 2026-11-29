import SwiftUI

/// 清單 3：收藏與歷史清單（照 wloc SavedPlacesView 形）。
///
/// 收藏行：點按套用；筆圖示或長按選單改備註（即改顯示名）；
/// 長按選單可刪除。歷史行：點按套用，可整表清除。
struct SavedPlacesView: View {
    @ObservedObject var store: PlaceStore
    var onApply: (LocationTarget) -> Void

    @State private var renamingTarget: LocationTarget?
    @State private var renameText = ""

    var body: some View {
        List {
            Section(header: Text("收藏")) {
                if store.favourites.isEmpty {
                    Text("尚無收藏。在開發者路選點或搜尋結果裡可以收藏地點。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                ForEach(store.favourites) { target in
                    favouriteRow(target)
                }
            }

            Section(header: Text("歷史")) {
                if store.history.isEmpty {
                    Text("尚無歷史。套用過的地點會記在這裡。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                ForEach(store.history) { target in
                    Button {
                        onApply(target)
                    } label: {
                        placeRow(target)
                    }
                    .buttonStyle(.plain)
                }
                if !store.history.isEmpty {
                    Button("清除歷史", role: .destructive) {
                        store.clearHistory()
                    }
                }
            }
        }
        .sheet(item: $renamingTarget) { target in
            RenameFavouriteView(
                originalName: target.name,
                onCancel: { renamingTarget = nil },
                onSave: { newName in
                    store.renameFavourite(target, to: newName)
                    renamingTarget = nil
                }
            )
        }
    }

    private func favouriteRow(_ target: LocationTarget) -> some View {
        HStack {
            Button {
                onApply(target)
            } label: {
                placeRow(target)
            }
            .buttonStyle(.plain)
            Spacer()
            Button {
                renameText = target.name
                renamingTarget = target
            } label: {
                Image(systemName: "pencil")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("修改備註")
        }
        .contextMenu {
            Button {
                renameText = target.name
                renamingTarget = target
            } label: {
                Label("修改備註", systemImage: "pencil")
            }
            Button(role: .destructive) {
                store.removeFavourite(target)
            } label: {
                Label("刪除收藏", systemImage: "trash")
            }
        }
    }

    private func placeRow(_ target: LocationTarget) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(target.name)
            Text(coordinateText(target))
                .font(.caption)
                .foregroundColor(.secondary)
            if !target.subtitle.isEmpty && target.subtitle != target.name {
                Text(target.subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func coordinateText(_ target: LocationTarget) -> String {
        String(format: "%.6f, %.6f", target.latitude, target.longitude)
    }
}

/// 改備註小表單（iOS 15 形：以 sheet 呈現，避免舊式 Alert 無法放輸入框）。
private struct RenameFavouriteView: View {
    let originalName: String
    var onCancel: () -> Void
    var onSave: (String) -> Void
    @State private var text: String = ""

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("備註名稱（如：公司、家）")) {
                    TextField("備註名稱", text: $text)
                }
            }
            .navigationTitle("修改備註")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("儲存") { onSave(text) }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear { text = originalName }
        }
        .navigationViewStyle(.stack)
    }
}
