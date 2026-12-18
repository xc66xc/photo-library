# 本地照片管理

<img src="assets/app-icon.png" width="128" alt="照片库应用图标">

一款完全在 macOS 本地运行的本地媒体管理软件。照片、视频和 iPhone Live Photo 通过多层文件夹统一整理，“所有媒体”会直接显示完整分类路径或“未分类”；每个项目还可以保存一段属于自己的故事。

## 项目预览

实际 macOS 应用界面：左侧分类树，中间媒体网格与完整分类路径，右侧预览和故事编辑。

![照片库主界面](assets/preview/01-library-main.webp)

## 功能

- 从本机导入照片、MP4、MOV、M4V 视频与 iPhone Live Photo，原件复制到应用管理的本地媒体库。
- 同一批导入中，同目录、同基名的图片与 MOV 会自动合并为一个 Live Photo 项目。
- 建立任意层级的分类文件夹；每个媒体项目只能属于 0 个或 1 个文件夹。
- 在“所有媒体”查看每个项目的完整分类路径或“未分类”，并可按全部、已分类、未分类筛选。
- 支持单击、Command 多选和 Shift 连选，批量更换文件夹或移出分类。
- 每个项目保存一份故事，停止输入后自动保存，移动文件夹不会丢失。
- 网格显示视频与 Live Photo 的类型和时长；详情页可播放视频，Live Photo 点击“播放实况”播放配对 MOV。
- 删除分类文件夹时删除整个文件夹子树，其中项目全部回到“未分类”。
- 全量导出：一个 ZIP 包含全部媒体，包内平铺，同名自动重命名；Live Photo 始终作为同基名照片 + MOV 配对保留。
- 分类导出：一个 ZIP 包含全部分类层级，保留空文件夹，排除未分类项目；没有分类时提示先建立分类。
- 删除项目时先二次确认；删除 Live Photo 会同时删除照片、配对 MOV、缩略图和故事。

## 本地数据

默认照片库位于：

```text
~/Pictures/照片库/
  library.sqlite
  originals/
  thumbnails/
```

开发或测试时可通过 `PHOTO_LIBRARY_ROOT` 环境变量指定其他目录。应用不包含账号、云同步、遥测或网络请求。

## 使用

1. 点击“导入媒体”或按 Command-O，选择本机图片、视频或一组 Live Photo 文件。
2. 在左侧点击“+”建立一级文件夹；右键文件夹可建立子文件夹、重命名或删除。
3. 在“所有照片”中选择一张或多张照片，在右侧“更换文件夹”完成分类。
4. 单选照片后可编辑故事，停止输入约 0.45 秒自动写入本地数据库。
5. 点击“全量导出”或“分类导出”，确认范围后选择 ZIP 保存位置。
6. 点击左下角“本地照片库”可在 Finder 中打开照片库目录。

图片缩略图与元数据读取使用系统 ImageIO，视频和 Live Photo MOV 使用 AVFoundation。JPEG、PNG、HEIC、TIFF 等系统可解码图片以及 MP4、MOV、M4V 可被导入；相机 RAW 的兼容范围取决于 macOS 自带解码器，尚未逐机型验证。

## 构建与测试

需要 macOS 13 或更新系统与 Swift 6 工具链。当前在 Apple Silicon Mac 上构建和验证，尚未验证 Intel 或 Universal Binary。

```sh
swift build
swift run PhotoLibraryTestRunner
bash build-app.sh
```

应用生成在 `dist/照片库.app`，使用本机临时签名，未接入 Developer ID 签名或 Apple 公证。核心测试包括：图片与视频导入、Live Photo 配对、数据库 v1→v2 迁移、完整分类路径、单归属移动、故事持久化、文件夹子树删除、删除配对文件清理、全量平铺导出、分类目录导出和空目录保留。

## 当前限制

- 当前是 `0.1.0` 的 macOS 本地 MVP，尚未发布可下载安装包。
- 导入当前按文件顺序处理；大批量导入的后台并发会在后续版本继续优化。
- 动态图片目前只识别 Live Photo；GIF、动态 WebP、APNG 不按动态图片播放。
- Live Photo 目前按“同一批、同一目录、相同基名的图片 + MOV”规则配对，暂不解析 Photos 数据库资产标识。
- 尚未提供文件夹拖放分类、搜索、重复照片合并和照片编辑。
- 项目已取消自动生成首版 Release，后续发布由单独版本升级触发。

## 赞赏支持

本项目免费开源。如果这些内容对你有帮助，可以自愿支持后续开发；赞赏不会影响功能、许可或交付方式。

| 支付宝 | 微信支付 |
| :---: | :---: |
| <img src="assets/donate/alipay.png" width="180" alt="支付宝赞赏码"> | <img src="assets/donate/wechat-pay.png" width="180" alt="微信支付赞赏码"> |

## 许可证

[MIT](LICENSE)
