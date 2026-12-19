import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: PhotoLibraryViewModel

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                SidebarView()
                    .frame(width: 230)

                Divider()

                LibraryContentView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if model.isInspectorVisible {
                    Divider()
                    InspectorView()
                        .frame(width: 330)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .background(AppTheme.canvas)

            if model.isBootstrapping {
                BusyOverlay(title: "正在打开照片库…", detail: nil, progress: nil)
            } else if model.isImporting {
                BusyOverlay(
                    title: "正在导入媒体",
                    detail: model.importProgress.map {
                        "\($0.completed) / \($0.total) · \($0.currentFileName)"
                    },
                    progress: model.importProgress.map { progress in
                        progress.total == 0 ? 0 : Double(progress.completed) / Double(progress.total)
                    },
                    onCancel: { model.cancelImport() }
                )
            } else if model.isExporting {
                BusyOverlay(
                    title: "正在导出压缩包…",
                    detail: "可随时取消，未完成的临时包会清理",
                    progress: nil,
                    onCancel: { model.cancelExport() }
                )
            }
        }
        .frame(minWidth: 1024, minHeight: 700)
        .background(AppTheme.canvas)
        .animation(.easeInOut(duration: 0.16), value: model.isInspectorVisible)
        .task {
            await model.bootstrap()
        }
        .sheet(item: $model.folderEditorRequest) { request in
            FolderEditorSheet(request: request)
                .environmentObject(model)
        }
        .sheet(item: $model.moveRequest) { request in
            MovePhotosSheet(request: request)
                .environmentObject(model)
        }
        .sheet(item: $model.exportSheetRequest) { request in
            ExportSheet(request: request)
                .environmentObject(model)
        }
        .sheet(item: $model.deleteFolderRequest) { request in
            DeleteFolderSheet(request: request)
                .environmentObject(model)
        }
        .sheet(item: $model.deletePhotosRequest) { request in
            DeletePhotosSheet(request: request)
                .environmentObject(model)
        }
        .alert(item: $model.alert) { alert in
            if alert.opensPhotoSettings {
                Alert(
                    title: Text(alert.title),
                    message: Text(alert.message),
                    primaryButton: .default(Text("打开系统设置")) {
                        model.openPhotoPrivacySettings()
                    },
                    secondaryButton: .cancel(Text("好"))
                )
            } else {
                Alert(
                    title: Text(alert.title),
                    message: Text(alert.message),
                    dismissButton: .default(Text("好"))
                )
            }
        }
    }
}

private struct BusyOverlay: View {
    let title: String
    let detail: String?
    let progress: Double?
    var onCancel: (() -> Void)? = nil

    var body: some View {
        ZStack {
            Color.black.opacity(0.18)
                .ignoresSafeArea()

            VStack(spacing: 13) {
                if let progress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .tint(AppTheme.accent)
                        .frame(width: 240)
                } else {
                    ProgressView()
                        .controlSize(.large)
                }
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(AppTheme.textSoft)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if let onCancel {
                    Button("取消") {
                        onCancel()
                    }
                    .buttonStyle(PanelButtonStyle())
                }
            }
            .padding(.horizontal, 30)
            .padding(.vertical, 24)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(AppTheme.surface)
                    .shadow(color: Color.black.opacity(0.18), radius: 26, y: 10)
            )
        }
    }
}
