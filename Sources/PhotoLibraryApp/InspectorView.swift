import AppKit
import PhotoLibraryCore
import SwiftUI

struct InspectorView: View {
    @EnvironmentObject private var model: PhotoLibraryViewModel

    var body: some View {
        Group {
            if let photo = model.singleSelectedPhoto {
                SinglePhotoInspector(photo: photo)
            } else {
                BatchInspector()
            }
        }
        .background(AppTheme.surface)
    }
}

private struct SinglePhotoInspector: View {
    let photo: Photo
    @EnvironmentObject private var model: PhotoLibraryViewModel

    private var path: String? {
        model.folderPath(for: photo.folderID)
    }

    var body: some View {
        VStack(spacing: 0) {
            inspectorHeader
            Divider().overlay(AppTheme.borderSoft)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    PhotoPreviewView(photo: photo)
                        .aspectRatio(3 / 2, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .shadow(color: Color.black.opacity(0.13), radius: 12, y: 5)

                    VStack(alignment: .leading, spacing: 5) {
                        Text(photo.originalName)
                            .font(.system(size: 14, weight: .bold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text("\(photo.width) × \(photo.height) · \(model.formattedSize(photo.fileSize)) · \(model.formattedDate(photo.capturedAt ?? photo.importedAt))")
                            .font(.system(size: 10))
                            .foregroundStyle(AppTheme.textFaint)
                            .lineLimit(1)
                    }
                    .padding(.top, 14)
                    .padding(.bottom, 16)

                    Divider().overlay(AppTheme.borderSoft)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("分类位置")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(AppTheme.textSoft)
                        HStack(spacing: 8) {
                            Image(systemName: photo.folderID == nil ? "tray" : "folder")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(photo.folderID == nil ? AppTheme.textFaint : AppTheme.accent)
                            Text(path ?? "未分类")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(photo.folderID == nil ? AppTheme.textSoft : AppTheme.text)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 4)
                            Button(photo.folderID == nil ? "选择文件夹" : "更换") {
                                model.presentMoveSheet(photoIDs: [photo.id])
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(AppTheme.accentStrong)
                            .padding(.horizontal, 8)
                            .frame(height: 28)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(AppTheme.accentSoft)
                            )
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 45)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(AppTheme.surface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(AppTheme.border, lineWidth: 1)
                        )
                    }
                    .padding(.top, 16)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("照片故事")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(AppTheme.textSoft)
                        TextEditor(
                            text: Binding(
                                get: { model.storyDraft },
                                set: { model.editStory($0) }
                            )
                        )
                        .font(.system(size: 12))
                        .foregroundStyle(AppTheme.text)
                        .scrollContentBackground(.hidden)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 5)
                        .frame(minHeight: 148)
                        .background(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(AppTheme.surface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .stroke(AppTheme.border, lineWidth: 1)
                        )

                        HStack(spacing: 6) {
                            Circle()
                                .fill(saveStateColor)
                                .frame(width: 7, height: 7)
                            Text(saveStateText)
                                .font(.system(size: 10))
                                .foregroundStyle(AppTheme.textSoft)
                            if model.storySaveState == .failed {
                                Button("重试") {
                                    model.retryStorySave()
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(AppTheme.danger)
                            }
                        }
                    }
                    .padding(.top, 16)
                    .padding(.bottom, 20)
                }
                .padding(.horizontal, 20)
                .padding(.top, 18)
            }
            .scrollIndicators(.hidden)

            Divider().overlay(AppTheme.borderSoft)
            footer
        }
    }

    private var inspectorHeader: some View {
        HStack {
            Text("照片详情")
                .font(.system(size: 13, weight: .bold))
            Spacer()
            Button {
                model.clearSelection()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
            }
            .buttonStyle(QuietIconButtonStyle())
            .help("关闭详情")
        }
        .padding(.leading, 20)
        .padding(.trailing, 12)
        .frame(height: 54)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button("更换文件夹") {
                model.presentMoveSheet(photoIDs: [photo.id])
            }
            .buttonStyle(PanelButtonStyle())
            .frame(maxWidth: .infinity)

            if photo.folderID != nil {
                Button("移出分类") {
                    Task { await model.removePhotosFromFolders(ids: [photo.id]) }
                }
                .buttonStyle(PanelButtonStyle())
            }

            Button {
                model.presentDeletePhotos(ids: [photo.id])
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(AppTheme.danger)
            }
            .buttonStyle(PanelButtonStyle())
            .help("删除照片")
        }
        .padding(.horizontal, 18)
        .frame(height: 68)
        .background(AppTheme.surface.opacity(0.94))
    }

    private var saveStateText: String {
        switch model.storySaveState {
        case .saved: return "刚刚已保存"
        case .saving: return "正在保存…"
        case .failed: return "保存失败，请重试"
        }
    }

    private var saveStateColor: Color {
        switch model.storySaveState {
        case .saved: return AppTheme.accent
        case .saving: return AppTheme.textFaint
        case .failed: return AppTheme.danger
        }
    }
}

private struct PhotoPreviewView: View {
    let photo: Photo
    @EnvironmentObject private var model: PhotoLibraryViewModel
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Rectangle().fill(AppTheme.sidebar)
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .task(id: photo.id) {
            image = await model.originalPreview(for: photo)
        }
    }
}

private struct BatchInspector: View {
    @EnvironmentObject private var model: PhotoLibraryViewModel

    private var ids: [UUID] {
        Array(model.selectedPhotoIDs)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("批量操作")
                    .font(.system(size: 13, weight: .bold))
                Spacer()
                Button {
                    model.clearSelection()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                }
                .buttonStyle(QuietIconButtonStyle())
            }
            .padding(.leading, 20)
            .padding(.trailing, 12)
            .frame(height: 54)

            Divider().overlay(AppTheme.borderSoft)

            VStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(AppTheme.accentSoft)
                        .frame(width: 66, height: 66)
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(AppTheme.accent)
                }
                Text("已选择 \(ids.count) 张照片")
                    .font(.system(size: 18, weight: .bold))
                Text("可以一次为这些照片更换文件夹，或让它们全部回到“未分类”。")
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.textSoft)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18)

                VStack(spacing: 8) {
                    Button("更换文件夹") {
                        model.presentMoveSheet(photoIDs: ids)
                    }
                    .buttonStyle(PanelButtonStyle(prominent: true))
                    .frame(maxWidth: .infinity)

                    Button("移出分类") {
                        Task { await model.removePhotosFromFolders(ids: ids) }
                    }
                    .buttonStyle(PanelButtonStyle())
                    .frame(maxWidth: .infinity)

                    Button("删除所选照片") {
                        model.presentDeletePhotos(ids: ids)
                    }
                    .buttonStyle(PanelButtonStyle())
                    .foregroundStyle(AppTheme.danger)
                    .frame(maxWidth: .infinity)
                }
                .padding(.top, 10)
                .padding(.horizontal, 20)
            }
            .padding(.top, 42)

            Spacer()
        }
    }
}
