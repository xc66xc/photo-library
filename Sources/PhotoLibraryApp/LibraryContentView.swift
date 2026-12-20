import AppKit
import PhotoLibraryCore
import SwiftUI

struct LibraryContentView: View {
    @EnvironmentObject private var model: PhotoLibraryViewModel

    private let columns = [
        GridItem(.adaptive(minimum: 186, maximum: 248), spacing: 14, alignment: .top)
    ]

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(AppTheme.borderSoft)

            if model.isTrashSelected {
                if model.visiblePhotos.isEmpty {
                    EmptyFolderView()
                } else {
                    photoGrid
                }
            } else if model.totalPhotoCount == 0, model.trashCount == 0 {
                EmptyLibraryView()
            } else if model.visiblePhotos.isEmpty {
                EmptyFolderView()
            } else {
                photoGrid
            }
        }
        .background(AppTheme.canvas)
    }

    private var header: some View {
        VStack(spacing: 15) {
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(model.currentTitle)
                        .font(.system(size: 25, weight: .bold))
                        .foregroundStyle(AppTheme.text)
                        .lineLimit(1)
                    if model.isTrashSelected {
                        Text(
                            "共 \(model.trashCount) 项 · \(model.formattedSize(model.trashTotalBytes)) · 原文件夹已删除则恢复到未分类"
                        )
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(AppTheme.textSoft)
                            .lineLimit(1)
                    } else if let path = model.currentTitleDetail {
                        Text(path)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(AppTheme.textSoft)
                            .lineLimit(1)
                    } else {
                        Text("共 \(model.totalPhotoCount) 项 · 已分类 \(model.classifiedCount) · 未分类 \(model.unclassifiedCount)")
                            .font(.system(size: 12))
                            .foregroundStyle(AppTheme.textSoft)
                    }
                }

                Spacer()

                if model.isTrashSelected {
                    Button("清空废纸篓") {
                        model.presentEmptyTrash()
                    }
                    .buttonStyle(PanelButtonStyle())
                    .foregroundStyle(AppTheme.danger)
                    .disabled(model.trashCount == 0)
                } else {
                    HStack(spacing: 8) {
                        Button {
                            model.chooseAndImport()
                        } label: {
                            Label("导入媒体", systemImage: "square.and.arrow.down")
                        }
                        .buttonStyle(PanelButtonStyle(prominent: true))
                        .disabled(model.isImporting || model.isExporting)

                        Button {
                            model.chooseFolderAndImport()
                        } label: {
                            Label("导入文件夹", systemImage: "folder.badge.plus")
                        }
                        .buttonStyle(PanelButtonStyle())
                        .disabled(model.isImporting || model.isExporting)

                        Button {
                            model.startApplePhotosImport()
                        } label: {
                            Label("Apple 照片", systemImage: "photo.stack")
                        }
                        .buttonStyle(PanelButtonStyle())
                        .disabled(model.isImporting || model.isExporting)
                        .help("从 macOS“照片”App 的系统图库增量导入")

                        Button("全量导出") {
                            model.presentExportSheet(mode: .all)
                        }
                        .buttonStyle(PanelButtonStyle())
                        .disabled(model.isImporting || model.isExporting)

                        Button("分类导出") {
                            model.presentExportSheet(mode: .categories)
                        }
                        .buttonStyle(PanelButtonStyle())
                        .disabled(model.isImporting || model.isExporting)
                    }
                }
            }

            HStack {
                if model.isTrashSelected {
                    HStack(spacing: 6) {
                        Image(systemName: "trash")
                            .font(.system(size: 10, weight: .semibold))
                        Text("废纸篓中的媒体不参与导出；永久删除后无法恢复。")
                            .lineLimit(1)
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(AppTheme.textSoft)
                } else {
                    HStack(spacing: 3) {
                        filterButton(.all, count: model.totalPhotoCount)
                        filterButton(.classified, count: model.classifiedCount)
                        filterButton(.unclassified, count: model.unclassifiedCount)
                        if model.duplicateCount > 0 {
                            filterButton(.duplicates, count: model.duplicateCount)
                        }
                    }
                    .padding(3)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(AppTheme.sidebar)
                    )
                    .fixedSize(horizontal: true, vertical: false)
                }

                Spacer()

                HStack(spacing: 10) {
                    if !model.isTrashSelected {
                        duplicateScanButton
                    }

                    Button {
                        model.toggleMultiSelectMode()
                    } label: {
                        Label(
                            model.isMultiSelecting ? "完成" : "多选",
                            systemImage: model.isMultiSelecting
                                ? "checkmark.circle.fill"
                                : "checkmark.circle"
                        )
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(
                            model.isMultiSelecting ? AppTheme.accentStrong : AppTheme.textSoft
                        )
                        .padding(.horizontal, 9)
                        .frame(height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(model.isMultiSelecting ? AppTheme.accentSoft : AppTheme.surface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(
                                    model.isMultiSelecting ? AppTheme.accent.opacity(0.35) : AppTheme.border,
                                    lineWidth: 1
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .help(model.isMultiSelecting ? "退出多选" : "进入多选，可直接点击多个项目")

                    ViewThatFits(in: .horizontal) {
                        Text("按导入时间 · 最新在前")
                        Text("最新在前")
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(AppTheme.textSoft)
                    .help("按导入时间 · 最新在前")
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 14)
        .background(AppTheme.surface.opacity(0.78))
    }

    private var duplicateScanButton: some View {
        Button {
            model.startManualDuplicateScan()
        } label: {
            HStack(spacing: 5) {
                if model.isDuplicateScanning {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.8)
                        .frame(width: 12, height: 12)
                } else {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11, weight: .semibold))
                }
                Text(model.isDuplicateScanning ? "查重中" : "查重")
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(AppTheme.textSoft)
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(AppTheme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(AppTheme.border, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(model.isDuplicateScanning || model.isImporting || model.isExporting)
        .opacity(model.isDuplicateScanning || model.isImporting || model.isExporting ? 0.62 : 1)
        .help(model.duplicateScanHelpText)
    }

    private func filterButton(_ filter: PhotoFilter, count: Int) -> some View {
        Button {
            model.setFilter(filter)
        } label: {
            HStack(spacing: 5) {
                Text(filter.title)
                Text("\(count)")
                    .fontWeight(.semibold)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(model.filter == filter ? AppTheme.text : AppTheme.textSoft)
            .padding(.horizontal, 10)
            .frame(height: 27)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(model.filter == filter ? AppTheme.surface : Color.clear)
                    .shadow(
                        color: model.filter == filter ? Color.black.opacity(0.1) : Color.clear,
                        radius: 2,
                        y: 1
                    )
            )
        }
        .buttonStyle(.plain)
    }

    private var photoGrid: some View {
        ScrollView {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                ForEach(model.visiblePhotos) { photo in
                    PhotoCardView(
                        photo: photo,
                        path: model.folderPath(for: photo.folderID),
                        isSelected: model.selectedPhotoIDs.contains(photo.id),
                        isMultiSelecting: model.isMultiSelecting,
                        isDuplicate: model.duplicatePhotoIDs.contains(photo.id)
                    )
                    .environmentObject(model)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 28)
        }
        .background(AppTheme.canvas)
    }
}

private struct PhotoCardView: View {
    let photo: Photo
    let path: String?
    let isSelected: Bool
    let isMultiSelecting: Bool
    let isDuplicate: Bool
    @EnvironmentObject private var model: PhotoLibraryViewModel
    @State private var image: NSImage?

    private var targetPhotoIDs: [UUID] {
        model.selectedPhotoIDs.contains(photo.id)
            ? Array(model.selectedPhotoIDs)
            : [photo.id]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(AppTheme.sidebar)
                .aspectRatio(4 / 3, contentMode: .fit)
                .overlay {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .transition(.opacity)
                } else {
                    Image(systemName: placeholderSymbol)
                        .font(.system(size: 25, weight: .light))
                        .foregroundStyle(AppTheme.textFaint.opacity(0.75))
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(Color.black.opacity(0.08), lineWidth: 1)
            )
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(AppTheme.accent, lineWidth: 3)
                        .padding(-4)
                }
            }
            .overlay(alignment: .topLeading) {
                if isSelected || isMultiSelecting {
                    ZStack {
                        Circle()
                            .fill(isSelected ? AppTheme.accent : Color.black.opacity(0.32))
                        if isSelected {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                        } else {
                            Circle()
                                .stroke(Color.white.opacity(0.95), lineWidth: 1.5)
                                .padding(2)
                        }
                    }
                    .frame(width: 22, height: 22)
                    .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                    .padding(10)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !photo.story.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Image(systemName: "text.bubble.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 25, height: 25)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.black.opacity(0.58))
                        )
                        .padding(9)
                }
            }
            .overlay(alignment: .topTrailing) {
                if isDuplicate {
                    Text("重复")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .frame(height: 22)
                        .background(
                            Capsule(style: .continuous)
                                .fill(AppTheme.danger)
                        )
                        .padding(9)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if photo.mediaKind != .photo {
                    HStack(spacing: 4) {
                        Image(systemName: photo.mediaKind == .livePhoto ? "livephoto" : "play.fill")
                            .font(.system(size: 9, weight: .bold))
                        if photo.mediaKind == .livePhoto {
                            Text("实况")
                        }
                        Text(model.formattedDuration(photo.duration))
                            .monospacedDigit()
                    }
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .frame(height: 23)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.black.opacity(0.62))
                    )
                    .padding(9)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                if let path {
                    Label(path, systemImage: "folder")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(AppTheme.text.opacity(0.72))
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Text("未分类")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(AppTheme.textSoft)
                        .padding(.horizontal, 7)
                        .frame(height: 20)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(AppTheme.sidebar)
                        )
                }

                HStack(spacing: 4) {
                    Text(photo.originalName)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("·")
                    Text(displayDate)
                }
                .font(.system(size: 10))
                .foregroundStyle(AppTheme.textFaint)
            }
            .padding(.top, 8)
        }
        .padding(.bottom, 1)
        .contentShape(Rectangle())
        .onTapGesture {
            model.selectPhoto(photo, modifiers: NSEvent.modifierFlags)
        }
        .task(id: photo.id) {
            image = await model.thumbnail(for: photo)
        }
        .contextMenu {
            if photo.isTrashed {
                Button("恢复") {
                    Task { await model.restorePhotos(ids: targetPhotoIDs) }
                }
                Divider()
                Button("永久删除…", role: .destructive) {
                    model.presentDeletePhotos(ids: targetPhotoIDs)
                }
            } else {
                Button("更换文件夹…") {
                    model.presentMoveSheet(photoIDs: targetPhotoIDs)
                }
                if photo.folderID != nil {
                    Button("移出分类") {
                        Task { await model.removePhotosFromFolders(ids: targetPhotoIDs) }
                    }
                }
                Divider()
                Button("移到废纸篓") {
                    Task { await model.trashPhotos(ids: targetPhotoIDs) }
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(kindLabel)，\(photo.originalName)，\(path ?? "未分类")\(isDuplicate ? "，重复" : "")"
        )
    }

    private var placeholderSymbol: String {
        switch photo.mediaKind {
        case .photo: return "photo"
        case .video: return "video"
        case .livePhoto: return "livephoto"
        }
    }

    private var kindLabel: String {
        switch photo.mediaKind {
        case .photo: return "照片"
        case .video: return "视频"
        case .livePhoto: return "实况照片"
        }
    }

    private var displayDate: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: photo.capturedAt ?? photo.importedAt)
    }
}

private struct EmptyLibraryView: View {
    @EnvironmentObject private var model: PhotoLibraryViewModel

    var body: some View {
        VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(AppTheme.accentSoft)
                    .frame(width: 78, height: 78)
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 31, weight: .medium))
                    .foregroundStyle(AppTheme.accent)
            }
            Text("还没有媒体")
                .font(.system(size: 21, weight: .bold))
            Text("导入照片或视频后，它们会先出现在“所有媒体”中并标记为未分类。")
                .font(.system(size: 12))
                .foregroundStyle(AppTheme.textSoft)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            HStack(spacing: 9) {
                Button {
                    model.chooseAndImport()
                } label: {
                    Label("导入第一批媒体", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(PanelButtonStyle(prominent: true))

                Button {
                    model.chooseFolderAndImport()
                } label: {
                    Label("导入整个文件夹", systemImage: "folder.badge.plus")
                }
                .buttonStyle(PanelButtonStyle())

                Button {
                    model.startApplePhotosImport()
                } label: {
                    Label("从 Apple 照片导入", systemImage: "photo.stack")
                }
                .buttonStyle(PanelButtonStyle())
            }
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.canvas)
    }
}

private struct EmptyFolderView: View {
    @EnvironmentObject private var model: PhotoLibraryViewModel

    var body: some View {
        VStack(spacing: 12) {
            if model.isTrashSelected {
                Image(systemName: "trash")
                    .font(.system(size: 38, weight: .light))
                    .foregroundStyle(AppTheme.textFaint)
                Text("废纸篓是空的")
                    .font(.system(size: 17, weight: .semibold))
                Text("被移到废纸篓的媒体会显示在这里；恢复时原文件夹不存在则进入未分类。")
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.textSoft)
            } else if model.totalPhotoCount == 0, model.trashCount > 0 {
                Image(systemName: "trash")
                    .font(.system(size: 38, weight: .light))
                    .foregroundStyle(AppTheme.textFaint)
                Text("所有媒体都在废纸篓")
                    .font(.system(size: 17, weight: .semibold))
                Text("可以从废纸篓恢复媒体，或继续导入新的照片和视频。")
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.textSoft)
                Button("打开废纸篓") {
                    model.selectTrash()
                }
                .buttonStyle(PanelButtonStyle())
            } else if model.filter == .duplicates {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 38, weight: .light))
                    .foregroundStyle(AppTheme.accent)
                Text("当前没有重复媒体")
                    .font(.system(size: 17, weight: .semibold))
                Text("删除或整理重复项后，这里会自动清空。")
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.textSoft)
                Button("查看全部媒体") {
                    model.setFilter(.all)
                }
                .buttonStyle(PanelButtonStyle())
            } else {
                Image(systemName: "folder")
                    .font(.system(size: 38, weight: .light))
                    .foregroundStyle(AppTheme.textFaint)
                Text(model.activeFolderID == nil ? "当前筛选下没有媒体" : "这个文件夹还是空的")
                    .font(.system(size: 17, weight: .semibold))
                Text(model.activeFolderID == nil ? "切换上方筛选查看其他媒体。" : "在“所有媒体”中选择项目，然后使用“更换文件夹”移动到这里。")
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.textSoft)
                if model.activeFolderID == nil, model.filter != .all {
                    Button("查看全部媒体") {
                        model.setFilter(.all)
                    }
                    .buttonStyle(PanelButtonStyle())
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.canvas)
    }
}
