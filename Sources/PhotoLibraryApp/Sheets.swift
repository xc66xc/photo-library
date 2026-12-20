import PhotoLibraryCore
import SwiftUI

struct FolderEditorSheet: View {
    let request: FolderEditorRequest
    @EnvironmentObject private var model: PhotoLibraryViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var localError: String?
    @State private var isSaving = false

    init(request: FolderEditorRequest) {
        self.request = request
        _name = State(initialValue: request.initialName)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeader(title: request.title, subtitle: subtitle) {
                dismiss()
            }
            Divider().overlay(AppTheme.borderSoft)

            VStack(alignment: .leading, spacing: 8) {
                Text("文件夹名称")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(AppTheme.textSoft)
                TextField("例如：旅行", text: $name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .padding(.horizontal, 11)
                    .frame(height: 40)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(AppTheme.surface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .stroke(localError == nil ? AppTheme.border : AppTheme.danger, lineWidth: 1)
                    )
                    .onSubmit(submit)
                if let localError {
                    Text(localError)
                        .font(.system(size: 11))
                        .foregroundStyle(AppTheme.danger)
                } else {
                    Text("名称不能为空，也不能包含“/”“:”或“\\”。")
                        .font(.system(size: 10))
                        .foregroundStyle(AppTheme.textFaint)
                }
            }
            .padding(22)

            Divider().overlay(AppTheme.borderSoft)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(PanelButtonStyle())
                Button(request.confirmTitle, action: submit)
                    .buttonStyle(PanelButtonStyle(prominent: true))
                    .disabled(isSaving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 20)
            .frame(height: 66)
            .background(AppTheme.surfaceMuted.opacity(0.65))
        }
        .frame(width: 430)
        .background(AppTheme.surface)
    }

    private var subtitle: String {
        switch request.mode {
        case .create(let parentID):
            if let parentID,
               let folder = model.snapshot.folders.first(where: { $0.id == parentID }) {
                let path = model.folderPath(for: parentID) ?? folder.name
                return "建立在“\(path)”下面"
            }
            return "建立一个一级分类文件夹"
        case .rename:
            return "项目分类和故事不会改变"
        }
    }

    private func submit() {
        guard !isSaving else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            localError = "请输入文件夹名称。"
            return
        }
        if trimmed.contains("/")
            || trimmed.contains(":")
            || trimmed.contains("\\")
            || trimmed == "."
            || trimmed == ".." {
            localError = "名称不能包含“/”“:”或“\\”。"
            return
        }
        localError = nil
        isSaving = true
        Task {
            let succeeded = await model.submitFolderEditor(name: trimmed)
            isSaving = false
            if succeeded {
                dismiss()
            } else {
                localError = "保存失败，请检查是否存在同级同名文件夹。"
            }
        }
    }
}

struct MovePhotosSheet: View {
    let request: MovePhotosRequest
    @EnvironmentObject private var model: PhotoLibraryViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var selectedFolderID: UUID?
    @State private var isMoving = false

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(
                title: "更换文件夹",
                subtitle: "为已选择的 \(request.photoIDs.count) 个项目选择新的分类位置"
            ) {
                dismiss()
            }
            Divider().overlay(AppTheme.borderSoft)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    FolderPickBranch(parentID: nil, depth: 0, selectedFolderID: $selectedFolderID)
                        .padding(6)
                        .background(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(AppTheme.surface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .stroke(AppTheme.borderSoft, lineWidth: 1)
                        )

                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(AppTheme.accent)
                        Text(
                            selectedFolderID == nil
                                ? "每个项目只能属于一个文件夹。请选择一个目标文件夹。"
                                : "每个项目只能属于一个文件夹。确认后会从原分类移出，并放入“\(model.folderPath(for: selectedFolderID) ?? "")”。"
                        )
                        .font(.system(size: 11))
                        .foregroundStyle(AppTheme.accentStrong)
                    }
                    .padding(11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(AppTheme.accentSoft)
                    )
                }
                .padding(20)
            }
            .frame(maxHeight: 360)

            Divider().overlay(AppTheme.borderSoft)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(PanelButtonStyle())
                Button(confirmTitle) {
                    guard let selectedFolderID else { return }
                    isMoving = true
                    Task {
                        let succeeded = await model.movePhotos(
                            ids: request.photoIDs,
                            to: selectedFolderID
                        )
                        isMoving = false
                        if succeeded { dismiss() }
                    }
                }
                .buttonStyle(PanelButtonStyle(prominent: true))
                .disabled(selectedFolderID == nil || isMoving)
            }
            .padding(.horizontal, 20)
            .frame(height: 66)
            .background(AppTheme.surfaceMuted.opacity(0.65))
        }
        .frame(width: 520)
        .background(AppTheme.surface)
    }

    private var confirmTitle: String {
        guard let selectedFolderID,
              let folder = model.snapshot.folders.first(where: { $0.id == selectedFolderID }) else {
            return "放入文件夹"
        }
        return "放入“\(folder.name)”"
    }
}

private struct FolderPickBranch: View {
    let parentID: UUID?
    let depth: Int
    @Binding var selectedFolderID: UUID?
    @EnvironmentObject private var model: PhotoLibraryViewModel

    var body: some View {
        VStack(spacing: 2) {
            ForEach(model.childFolders(of: parentID)) { folder in
                Button {
                    selectedFolderID = folder.id
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: selectedFolderID == folder.id ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(
                                selectedFolderID == folder.id ? AppTheme.accent : AppTheme.textFaint
                            )
                        Image(systemName: "folder")
                            .font(.system(size: 13, weight: .medium))
                        Text(folder.name)
                            .font(.system(size: 12, weight: selectedFolderID == folder.id ? .semibold : .medium))
                            .lineLimit(1)
                        Spacer()
                    }
                    .foregroundStyle(selectedFolderID == folder.id ? AppTheme.accentStrong : AppTheme.text)
                    .padding(.leading, CGFloat(depth) * 20 + 9)
                    .padding(.trailing, 10)
                    .frame(height: 36)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(selectedFolderID == folder.id ? AppTheme.accentSoft : Color.clear)
                    )
                }
                .buttonStyle(.plain)

                FolderPickBranch(
                    parentID: folder.id,
                    depth: depth + 1,
                    selectedFolderID: $selectedFolderID
                )
            }
        }
    }
}

struct ExportSheet: View {
    let request: ExportSheetRequest
    @EnvironmentObject private var model: PhotoLibraryViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var mode: ExportMode

    init(request: ExportSheetRequest) {
        self.request = request
        _mode = State(initialValue: request.mode)
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(
                title: "导出媒体",
                subtitle: "选择导出范围，媒体原件会写入一个 ZIP 压缩包"
            ) {
                dismiss()
            }
            Divider().overlay(AppTheme.borderSoft)

            VStack(alignment: .leading, spacing: 17) {
                HStack(spacing: 4) {
                    modeButton(.all, title: "全量导出", subtitle: "导出全部媒体，包内全部平铺")
                    modeButton(.categories, title: "分类导出", subtitle: "导出全部分类，保留文件夹层级")
                }
                .padding(4)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(AppTheme.sidebar)
                )

                summaryCard

                if mode == .all {
                    notice(
                        "全部 \(model.totalPhotoCount) 项正常媒体都会进入压缩包，包括未分类项目；废纸篓不参与导出。Live Photo 的照片与 MOV 会以同名配对文件保留。",
                        color: AppTheme.accentSoft,
                        foreground: AppTheme.accentStrong,
                        icon: "info.circle"
                    )
                } else if model.snapshot.folders.isEmpty {
                    notice(
                        "还没有分类文件夹。请先建立分类，再进行分类导出。",
                        color: Color.orange.opacity(0.14),
                        foreground: Color.orange.opacity(0.9),
                        icon: "exclamationmark.triangle"
                    )
                } else {
                    notice(
                        "只导出已建立分类中的 \(model.classifiedCount) 项正常媒体；未分类和废纸篓中的媒体不会进入压缩包。空文件夹会保留。",
                        color: AppTheme.accentSoft,
                        foreground: AppTheme.accentStrong,
                        icon: "info.circle"
                    )
                }
            }
            .padding(22)

            Divider().overlay(AppTheme.borderSoft)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(PanelButtonStyle())

                if mode == .categories && model.snapshot.folders.isEmpty {
                    Button("新建分类文件夹") {
                        model.exportSheetRequest = nil
                        dismiss()
                        DispatchQueue.main.async {
                            model.presentCreateRootFolder()
                        }
                    }
                    .buttonStyle(PanelButtonStyle(prominent: true))
                } else {
                    Button("开始导出") {
                        let exportMode = mode
                        model.exportSheetRequest = nil
                        dismiss()
                        DispatchQueue.main.async {
                            model.chooseExportDestination(mode: exportMode)
                        }
                    }
                    .buttonStyle(PanelButtonStyle(prominent: true))
                    .disabled(mode == .all && model.totalPhotoCount == 0)
                }
            }
            .padding(.horizontal, 20)
            .frame(height: 66)
            .background(AppTheme.surfaceMuted.opacity(0.65))
        }
        .frame(width: 610)
        .background(AppTheme.surface)
    }

    private func modeButton(_ value: ExportMode, title: String, subtitle: String) -> some View {
        Button {
            mode = value
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 12, weight: .bold))
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.textSoft)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(mode == value ? AppTheme.surface : Color.clear)
                    .shadow(color: mode == value ? Color.black.opacity(0.11) : Color.clear, radius: 2, y: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("本次将导出")
                    .font(.system(size: 12, weight: .bold))
                Spacer()
                Text(
                    mode == .all
                        ? "\(model.totalPhotoCount) 项媒体"
                        : "\(model.snapshot.folders.count) 个文件夹 · \(model.classifiedCount) 项媒体"
                )
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(AppTheme.accent)
            }

            VStack(alignment: .leading, spacing: 7) {
                if mode == .all {
                    summaryRow(icon: "photo.on.rectangle.angled", text: "所有媒体", count: "\(model.totalPhotoCount) 项")
                    summaryRow(icon: "tray", text: "未分类项目同样包含", count: "\(model.unclassifiedCount) 项")
                } else if model.snapshot.folders.isEmpty {
                    Text("尚未建立分类文件夹")
                        .font(.system(size: 11))
                        .foregroundStyle(AppTheme.textSoft)
                } else {
                    ForEach(model.childFolders(of: nil).prefix(6)) { folder in
                        summaryRow(
                            icon: "folder",
                            text: folder.name,
                            count: "\(model.photoCount(in: folder)) 项"
                        )
                    }
                    if model.childFolders(of: nil).count > 6 {
                        Text("另有 \(model.childFolders(of: nil).count - 6) 个一级文件夹")
                            .font(.system(size: 10))
                            .foregroundStyle(AppTheme.textFaint)
                    }
                }
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(AppTheme.surfaceMuted.opacity(0.72))
            )
        }
        .padding(15)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(AppTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(AppTheme.borderSoft, lineWidth: 1)
        )
    }

    private func summaryRow(icon: String, text: String, count: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(AppTheme.textSoft)
                .frame(width: 14)
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
            Spacer()
            Text(count)
                .font(.system(size: 10))
                .foregroundStyle(AppTheme.textFaint)
        }
    }

    private func notice(_ text: String, color: Color, foreground: Color, icon: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
            Text(text)
                .font(.system(size: 10))
                .lineSpacing(2)
            Spacer(minLength: 0)
        }
        .foregroundStyle(foreground)
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(color)
        )
    }
}

struct DeleteFolderSheet: View {
    let request: DeleteFolderRequest
    @EnvironmentObject private var model: PhotoLibraryViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var isDeleting = false

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "删除文件夹", subtitle: "媒体本身不会被删除") {
                dismiss()
            }
            Divider().overlay(AppTheme.borderSoft)
            VStack(alignment: .leading, spacing: 13) {
                Text(
                    request.childFolderCount > 0
                        ? "将删除“\(request.folder.name)”及其中的 \(request.childFolderCount) 个子文件夹。"
                        : "将删除文件夹“\(request.folder.name)”。"
                )
                .font(.system(size: 14, weight: .semibold))
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "arrow.uturn.backward.circle")
                        .foregroundStyle(AppTheme.accent)
                    Text(impactText)
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.accentStrong)
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(AppTheme.accentSoft)
                )
            }
            .padding(22)

            Divider().overlay(AppTheme.borderSoft)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(PanelButtonStyle())
                Button("删除文件夹") {
                    isDeleting = true
                    Task {
                        await model.confirmDeleteFolder(request)
                        isDeleting = false
                        dismiss()
                    }
                }
                .buttonStyle(PanelButtonStyle(prominent: true))
                .tint(AppTheme.danger)
                .disabled(isDeleting)
            }
            .padding(.horizontal, 20)
            .frame(height: 66)
            .background(AppTheme.surfaceMuted.opacity(0.65))
        }
        .frame(width: 460)
        .background(AppTheme.surface)
    }

    private var impactText: String {
        var lines: [String] = []
        if request.photoCount > 0 {
            lines.append("里面的 \(request.photoCount) 个正常项目会保留，并全部回到“未分类”。")
        }
        if request.trashedPhotoCount > 0 {
            lines.append("废纸篓中的 \(request.trashedPhotoCount) 个项目会保留，恢复时将进入“未分类”。")
        }
        if lines.isEmpty {
            return "这个文件夹里没有媒体项目。"
        }
        return lines.joined(separator: "\n")
    }
}

struct DeletePhotosSheet: View {
    let request: DeletePhotosRequest
    @EnvironmentObject private var model: PhotoLibraryViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var isDeleting = false

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(
                title: request.isEmptyTrash ? "清空废纸篓" : "永久删除媒体",
                subtitle: "此操作不能撤销"
            ) {
                dismiss()
            }
            Divider().overlay(AppTheme.borderSoft)
            VStack(alignment: .leading, spacing: 12) {
                Text(
                    request.isEmptyTrash
                        ? "将永久删除废纸篓中的 \(request.photoIDs.count) 个媒体项目"
                        : "将永久删除所选的 \(request.photoIDs.count) 个媒体项目"
                )
                    .font(.system(size: 14, weight: .semibold))
                Text(
                    "本地媒体库中的原件、缩略图和故事都会一起删除；Live Photo 会同时删除配对 MOV。删除后未来导入相同内容时会重新导入。"
                )
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.danger)
                    .padding(11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(AppTheme.danger.opacity(0.09))
                    )
            }
            .padding(22)

            Divider().overlay(AppTheme.borderSoft)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(PanelButtonStyle())
                Button(request.isEmptyTrash ? "清空废纸篓" : "永久删除") {
                    isDeleting = true
                    Task {
                        await model.confirmDeletePhotos(request)
                        isDeleting = false
                        dismiss()
                    }
                }
                .buttonStyle(PanelButtonStyle(prominent: true))
                .tint(AppTheme.danger)
                .disabled(isDeleting)
            }
            .padding(.horizontal, 20)
            .frame(height: 66)
            .background(AppTheme.surfaceMuted.opacity(0.65))
        }
        .frame(width: 440)
        .background(AppTheme.surface)
    }
}

private struct SheetHeader<Accessory: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let accessory: () -> Accessory

    init(
        title: String,
        subtitle: String,
        @ViewBuilder accessory: @escaping () -> Accessory
    ) {
        self.title = title
        self.subtitle = subtitle
        self.accessory = accessory
    }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(AppTheme.text)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.textSoft)
            }
            Spacer()
            accessory()
        }
        .padding(.leading, 24)
        .padding(.trailing, 16)
        .padding(.vertical, 20)
    }
}

private extension SheetHeader where Accessory == AnyView {
    init(title: String, subtitle: String, onClose: @escaping () -> Void) {
        self.init(title: title, subtitle: subtitle, accessory: {
            AnyView(
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                }
                .buttonStyle(QuietIconButtonStyle())
            )
        })
    }
}
