import PhotoLibraryCore
import SwiftUI

struct SidebarView: View {
    @EnvironmentObject private var model: PhotoLibraryViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            brand

            Button {
                model.selectFolder(nil)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 15, weight: .medium))
                    Text("所有媒体")
                    Spacer()
                    Text("\(model.totalPhotoCount)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(
                            !model.isTrashSelected && model.activeFolderID == nil
                                ? AppTheme.accent
                                : AppTheme.textFaint
                        )
                }
                .padding(.horizontal, 10)
                .frame(height: 40)
                .foregroundStyle(
                    !model.isTrashSelected && model.activeFolderID == nil
                        ? AppTheme.accentStrong
                        : AppTheme.text.opacity(0.82)
                )
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(
                            !model.isTrashSelected && model.activeFolderID == nil
                                ? AppTheme.surface
                                : Color.clear
                        )
                )
            }
            .buttonStyle(.plain)

            Button {
                model.selectTrash()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "trash")
                        .font(.system(size: 15, weight: .medium))
                    Text("废纸篓")
                    Spacer()
                    Text("\(model.trashCount)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(model.isTrashSelected ? AppTheme.accent : AppTheme.textFaint)
                }
                .padding(.horizontal, 10)
                .frame(height: 40)
                .foregroundStyle(model.isTrashSelected ? AppTheme.accentStrong : AppTheme.text.opacity(0.82))
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(model.isTrashSelected ? AppTheme.surface : Color.clear)
                )
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
            .help("查看和恢复废纸篓中的媒体")

            HStack {
                Text("分类文件夹")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(AppTheme.textFaint)
                Spacer()
                Button {
                    model.toggleAllFolders()
                } label: {
                    Image(systemName: model.hasExpandedFolders ? "chevron.up.2" : "chevron.down.2")
                        .font(.system(size: 10, weight: .bold))
                }
                .buttonStyle(QuietIconButtonStyle())
                .disabled(!model.canToggleAllFolders)
                .help(model.hasExpandedFolders ? "收起全部一级及子文件夹" : "展开全部一级文件夹")
                .accessibilityLabel(model.hasExpandedFolders ? "收起全部文件夹" : "展开全部一级文件夹")

                Button {
                    model.presentCreateRootFolder()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .bold))
                }
                .buttonStyle(QuietIconButtonStyle())
                .help("新建一级文件夹")
            }
            .padding(.top, 22)
            .padding(.horizontal, 8)

            ScrollView {
                FolderBranchView(parentID: nil, depth: 0)
                    .padding(.top, 5)
            }
            .scrollIndicators(.hidden)

            storageCard
        }
        .padding(.horizontal, 14)
        .padding(.top, 18)
        .padding(.bottom, 14)
        .background(AppTheme.sidebar)
    }

    private var brand: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(AppTheme.accent)
                    .frame(width: 34, height: 34)
                Image(systemName: "photo.fill.on.rectangle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("照片库")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(AppTheme.text)
                Text("本地保存 · 私有空间")
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.textFaint)
            }
            Spacer()
        }
        .padding(.horizontal, 7)
        .padding(.bottom, 14)
    }

    private var storageCard: some View {
        Button {
            model.openLibraryFolder()
        } label: {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(AppTheme.sidebar.opacity(0.72))
                        .frame(width: 30, height: 30)
                    Image(systemName: "externaldrive")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(AppTheme.textSoft)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("本地照片库")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(AppTheme.text)
                    Text("\(model.storedPhotoCount) 项 · \(model.formattedSize(model.totalOriginalBytes))")
                        .font(.system(size: 10))
                        .foregroundStyle(AppTheme.textFaint)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.white.opacity(0.34))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(Color.black.opacity(0.06), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .help("在 Finder 中打开照片库")
    }
}

private struct FolderBranchView: View {
    let parentID: UUID?
    let depth: Int
    @EnvironmentObject private var model: PhotoLibraryViewModel

    var body: some View {
        VStack(spacing: 1) {
            ForEach(model.childFolders(of: parentID)) { folder in
                FolderRowView(folder: folder, depth: depth)
                if model.isFolderExpanded(folder.id) {
                    FolderBranchView(parentID: folder.id, depth: depth + 1)
                }
            }
        }
    }
}

private struct FolderRowView: View {
    let folder: PhotoFolder
    let depth: Int
    @EnvironmentObject private var model: PhotoLibraryViewModel

    private var hasChildren: Bool {
        !model.childFolders(of: folder.id).isEmpty
    }

    private var isSelected: Bool {
        model.activeFolderID == folder.id && !model.isTrashSelected
    }

    var body: some View {
        HStack(spacing: 6) {
            Button {
                model.toggleFolderExpansion(folder.id)
            } label: {
                Image(systemName: model.isFolderExpanded(folder.id) ? "chevron.down" : "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .frame(width: 13, height: 24)
            }
            .buttonStyle(.plain)
            .opacity(hasChildren ? 1 : 0)
            .disabled(!hasChildren)

            Image(systemName: isSelected ? "folder.fill" : "folder")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isSelected ? AppTheme.accent : AppTheme.textSoft)

            Text(folder.name)
                .font(
                    .system(
                        size: 13,
                        weight: isSelected ? .semibold : .medium
                    )
                )
                .lineLimit(1)
                .foregroundStyle(isSelected ? AppTheme.accentStrong : AppTheme.text.opacity(0.82))

            Spacer(minLength: 3)

            Text("\(model.photoCount(in: folder))")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(isSelected ? AppTheme.accent : AppTheme.textFaint)
        }
        .padding(.leading, CGFloat(depth) * 15 + 7)
        .padding(.trailing, 8)
        .frame(height: 34)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? AppTheme.accentSoft : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            model.selectFolder(folder.id)
        }
        .contextMenu {
            Button("新建子文件夹") {
                model.presentCreateChildFolder(parentID: folder.id)
            }
            Button("重命名") {
                model.presentRenameFolder(folder)
            }
            Divider()
            Button("删除文件夹", role: .destructive) {
                model.presentDeleteFolder(folder)
            }
        }
        .help(model.folderPath(for: folder.id) ?? folder.name)
    }
}
