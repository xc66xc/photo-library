import AppKit
import AVKit
import PhotoLibraryCore
import SwiftUI

struct InspectorView: View {
    @EnvironmentObject private var model: PhotoLibraryViewModel

    var body: some View {
        Group {
            if let photo = model.singleSelectedPhoto {
                SinglePhotoInspector(photo: photo)
            } else if model.isMultiSelecting || !model.selectedPhotoIDs.isEmpty {
                BatchInspector()
            } else {
                EmptyInspector()
            }
        }
        .background(AppTheme.surface)
    }
}

private struct EmptyInspector: View {
    @EnvironmentObject private var model: PhotoLibraryViewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(model.isTrashSelected ? "废纸篓" : "媒体详情")
                    .font(.system(size: 13, weight: .bold))
                Spacer()
            }
            .padding(.leading, 20)
            .padding(.trailing, 12)
            .frame(height: 54)

            Divider().overlay(AppTheme.borderSoft)

            VStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(AppTheme.accentSoft)
                        .frame(width: 72, height: 72)
                    Image(systemName: model.isTrashSelected ? "trash" : "photo.on.rectangle.angled")
                        .font(.system(size: 27, weight: .medium))
                        .foregroundStyle(AppTheme.accent)
                }
                Text(
                    model.isTrashSelected
                        ? (model.trashCount == 0 ? "废纸篓是空的" : "选择一项后恢复或删除")
                        : "选择一项查看详情"
                )
                    .font(.system(size: 17, weight: .bold))
                Text(
                    model.isTrashSelected
                        ? "恢复后回到原文件夹，原文件夹已删除则进入未分类；永久删除会移除本地原件。"
                        : "点击照片、视频或 Live Photo，这里会显示预览、分类位置和故事。"
                )
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.textSoft)
                    .multilineTextAlignment(.center)
                    .lineSpacing(2)
                    .padding(.horizontal, 26)
            }
            .padding(.top, 68)

            Spacer()
        }
    }
}

private struct SinglePhotoInspector: View {
    let photo: Photo
    @EnvironmentObject private var model: PhotoLibraryViewModel
    @State private var showsEnlarged = false

    private var path: String? {
        model.folderPath(for: photo.folderID)
    }

    var body: some View {
        VStack(spacing: 0) {
            inspectorHeader
            Divider().overlay(AppTheme.borderSoft)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    MediaPreviewView(photo: photo)
                        .id(photo.id)
                        .aspectRatio(3 / 2, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .shadow(color: Color.black.opacity(0.13), radius: 12, y: 5)

                    HStack {
                        Spacer()
                        Button {
                            showsEnlarged = true
                        } label: {
                            Label("放大", systemImage: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(AppTheme.accentStrong)
                                .padding(.horizontal, 10)
                                .frame(height: 31)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(AppTheme.accentSoft)
                                )
                        }
                        .buttonStyle(.plain)
                        .help("放大查看")
                    }
                    .padding(.top, 11)

                    VStack(alignment: .leading, spacing: 5) {
                        Text(photo.originalName)
                            .font(.system(size: 14, weight: .bold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(metadataText)
                            .font(.system(size: 10))
                            .foregroundStyle(AppTheme.textFaint)
                            .lineLimit(1)
                    }
                    .padding(.top, 9)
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
                            if photo.isTrashed {
                                Text(path == nil ? "恢复后为未分类" : "恢复后回原文件夹")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(AppTheme.textFaint)
                            } else {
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
                        Text("媒体故事")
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
                        .disabled(photo.isTrashed)
                        .opacity(photo.isTrashed ? 0.72 : 1)

                        if photo.isTrashed {
                            Text("恢复后可继续编辑故事")
                                .font(.system(size: 10))
                                .foregroundStyle(AppTheme.textFaint)
                        } else {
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
        .sheet(isPresented: $showsEnlarged) {
            EnlargedMediaSheet(photo: photo)
                .environmentObject(model)
        }
    }

    private var metadataText: String {
        let kindText: String
        switch photo.mediaKind {
        case .photo:
            kindText = "照片"
        case .video:
            kindText = "视频 · \(model.formattedDuration(photo.duration))"
        case .livePhoto:
            kindText = "实况照片 · \(model.formattedDuration(photo.duration))"
        }
        return "\(kindText) · \(photo.width) × \(photo.height) · \(model.formattedSize(photo.fileSize)) · \(model.formattedDate(photo.capturedAt ?? photo.importedAt))"
    }

    private var inspectorHeader: some View {
        HStack {
            Text(photo.isTrashed ? "废纸篓详情" : "媒体详情")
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
        Group {
            if photo.isTrashed {
                HStack(spacing: 8) {
                    Button("恢复") {
                        Task { await model.restorePhotos(ids: [photo.id]) }
                    }
                    .buttonStyle(PanelButtonStyle(prominent: true))
                    .frame(maxWidth: .infinity)

                    Button {
                        model.presentDeletePhotos(ids: [photo.id])
                    } label: {
                        Label("永久删除", systemImage: "trash")
                            .foregroundStyle(AppTheme.danger)
                    }
                    .buttonStyle(PanelButtonStyle())
                    .help("永久删除媒体")
                }
            } else {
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
                        Task { await model.trashPhotos(ids: [photo.id]) }
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(AppTheme.danger)
                    }
                    .buttonStyle(PanelButtonStyle())
                    .help("移到废纸篓")
                }
            }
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

private struct MediaPreviewView: View {
    let photo: Photo
    var fitContent = false
    @EnvironmentObject private var model: PhotoLibraryViewModel

    var body: some View {
        switch photo.mediaKind {
        case .photo, .livePhoto:
            stillPreview
        case .video:
            VideoPlayerView(url: model.originalURL(for: photo))
        }
    }

    @ViewBuilder
    private var stillPreview: some View {
        if photo.mediaKind == .livePhoto {
            LivePhotoPreviewView(
                photo: photo,
                motionURL: model.motionURL(for: photo),
                fitContent: fitContent
            )
        } else {
            StaticImagePreview(photo: photo, fitContent: fitContent)
        }
    }
}

private struct StaticImagePreview: View {
    let photo: Photo
    var fitContent = false
    @EnvironmentObject private var model: PhotoLibraryViewModel
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Rectangle().fill(fitContent ? Color.black : AppTheme.sidebar)
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFitOrFill(fitContent)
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

private struct VideoPlayerView: View {
    let url: URL
    @State private var player = AVPlayer()

    var body: some View {
        PlayerView(player: player)
            .background(Color.black)
            .onAppear {
                player.replaceCurrentItem(with: AVPlayerItem(url: url))
            }
            .onDisappear {
                player.pause()
            }
    }
}

private struct LivePhotoPreviewView: View {
    let photo: Photo
    let motionURL: URL?
    var fitContent = false
    @EnvironmentObject private var model: PhotoLibraryViewModel
    @State private var image: NSImage?
    @State private var player = AVPlayer()
    @State private var isPlayingMotion = false

    var body: some View {
        ZStack {
            Rectangle().fill(fitContent ? Color.black : AppTheme.sidebar)
            if isPlayingMotion {
                PlayerView(player: player)
                    .background(Color.black)
            } else if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFitOrFill(fitContent)
            } else {
                ProgressView()
                    .controlSize(.small)
            }

            if !isPlayingMotion {
                Button {
                    playMotion()
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "livephoto")
                        Text("播放实况")
                    }
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.black.opacity(0.68))
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .stroke(Color.white.opacity(0.28), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .disabled(motionURL == nil)
                .help(motionURL == nil ? "配对视频不可用" : "播放 Live Photo")
            }
        }
        .task(id: photo.id) {
            isPlayingMotion = false
            player.pause()
            image = await model.originalPreview(for: photo)
        }
        .onDisappear {
            player.pause()
        }
    }

    private func playMotion() {
        guard let motionURL else { return }
        player.replaceCurrentItem(with: AVPlayerItem(url: motionURL))
        isPlayingMotion = true
        player.play()
    }
}

private struct EnlargedMediaSheet: View {
    let photo: Photo
    @EnvironmentObject private var model: PhotoLibraryViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(photo.originalName)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(kindLabel)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.62))
                }
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(
                            Circle().fill(Color.white.opacity(0.14))
                        )
                }
                .buttonStyle(.plain)
                .help("关闭放大预览")
            }
            .padding(.horizontal, 22)
            .frame(height: 62)
            .background(Color.black)

            Divider().overlay(Color.white.opacity(0.14))

            MediaPreviewView(photo: photo, fitContent: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 900, idealWidth: 1120, minHeight: 650, idealHeight: 780)
        .background(Color.black)
        .preferredColorScheme(.dark)
    }

    private var kindLabel: String {
        switch photo.mediaKind {
        case .photo:
            return "照片"
        case .video:
            return "视频 · \(model.formattedDuration(photo.duration))"
        case .livePhoto:
            return "实况照片 · \(model.formattedDuration(photo.duration))"
        }
    }
}

private extension Image {
    @ViewBuilder
    func scaledToFitOrFill(_ fit: Bool) -> some View {
        if fit {
            scaledToFit()
        } else {
            scaledToFill()
        }
    }
}

private struct PlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = false
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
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
                Text(
                    model.isTrashSelected
                        ? (model.isMultiSelecting ? "废纸篓多选" : "废纸篓批量操作")
                        : (model.isMultiSelecting ? "多选媒体" : "批量操作")
                )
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
                    Image(
                        systemName: model.isTrashSelected
                            ? (ids.isEmpty ? "trash" : "trash.fill")
                            : (ids.isEmpty ? "checkmark.circle" : "checkmark.circle.fill")
                    )
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(AppTheme.accent)
                }
                Text(
                    ids.isEmpty
                        ? (model.isTrashSelected ? "选择要恢复或删除的媒体" : "选择要一起处理的媒体")
                        : "已选择 \(ids.count) 个媒体项目"
                )
                    .font(.system(size: 18, weight: .bold))
                Text(
                    model.isTrashSelected
                        ? "可以一次恢复所选媒体，或永久删除所选媒体。"
                        : (ids.isEmpty
                            ? "直接点击照片、视频或 Live Photo 卡片即可勾选或取消，不需要按住 Command。"
                            : "可以一次把它们放入同一个文件夹，或全部移出分类。")
                )
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.textSoft)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18)

                VStack(spacing: 8) {
                    if model.isTrashSelected {
                        Button("恢复所选") {
                            Task { await model.restorePhotos(ids: ids) }
                        }
                        .buttonStyle(PanelButtonStyle(prominent: true))
                        .frame(maxWidth: .infinity)
                        .disabled(ids.isEmpty)

                        Button("永久删除所选") {
                            model.presentDeletePhotos(ids: ids)
                        }
                        .buttonStyle(PanelButtonStyle())
                        .foregroundStyle(AppTheme.danger)
                        .frame(maxWidth: .infinity)
                        .disabled(ids.isEmpty)
                    } else {
                        Button("一起放入文件夹") {
                            model.presentMoveSheet(photoIDs: ids)
                        }
                        .buttonStyle(PanelButtonStyle(prominent: true))
                        .frame(maxWidth: .infinity)
                        .disabled(ids.isEmpty)

                        Button("移出分类") {
                            Task { await model.removePhotosFromFolders(ids: ids) }
                        }
                        .buttonStyle(PanelButtonStyle())
                        .frame(maxWidth: .infinity)
                        .disabled(ids.isEmpty)

                        Button("移到废纸篓") {
                            Task { await model.trashPhotos(ids: ids) }
                        }
                        .buttonStyle(PanelButtonStyle())
                        .foregroundStyle(AppTheme.danger)
                        .frame(maxWidth: .infinity)
                        .disabled(ids.isEmpty)
                    }
                }
                .padding(.top, 10)
                .padding(.horizontal, 20)
            }
            .padding(.top, 42)

            Spacer()
        }
    }
}
