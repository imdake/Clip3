# 参与 Clip3 开发

欢迎提交可复现的问题、翻译、文档和代码改进。请用虚构内容演示问题。涉及数据泄露、权限或密钥的风险请按[安全反馈说明](SECURITY.md)私下报告。

## 本地检查

Clip3 面向 macOS 14 及以上版本。开发请安装带有 `swift format` 的完整 Xcode。在项目根目录运行与 [CI](.github/workflows/ci.yml) 相同的命令。

```sh
make check
```

该命令依次检查 Swift 格式、运行 Swift Package 测试、构建 Debug 和 Release 应用，并校验 Info.plist、随包许可文件及代码签名。构建产物默认位于 `.build/xcode/`，命令会打印应用路径。若当前命令行使用独立的 Command Line Tools，可为本次命令指定 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer make check`。

| 命令 | 用途 |
| --- | --- |
| `make format` | 按 [.swift-format](.swift-format) 就地整理 `Package.swift`、`Sources/`、`Tests/` 和 `Scripts/` 中的 Swift 文件 |
| `make lint` | 只检查，不改写。任何格式或规则问题都会使检查失败 |
| `make test` | 只运行核心与集成测试 |
| `make build` / `make release` | 只构建并校验指定配置的应用 |
| `make readme-preview` | 用示例数据重新绘制[中英文 README 的全部配图](docs/images/) |

自动化测试无需真实模型密钥。**Debug 和 Release 构建都使用 `cn.likexin.clip3`，共用历史目录、偏好设置和钥匙串服务名。** 手动测试建议使用独立的 macOS 测试账户，先退出其他正在运行的版本，避免并行写入和快捷键冲突。自动化检查不能代替目标应用的实际插入测试。

## 代码导航

| 从哪里开始 | 对应代码 |
| --- | --- |
| 启动、菜单栏与全局快捷键 | [Clip3App](Sources/Clip3/Clip3App.swift) · [HotKeyManager](Sources/Clip3/HotKeyManager.swift) |
| 采集、去重、容量和持久化 | [AppState](Sources/Clip3/AppState.swift) · [ClipboardCodec](Sources/Clip3/ClipboardCodec.swift) · [History](Sources/Clip3Core/History.swift) · [HistoryRepository](Sources/Clip3Core/HistoryRepository.swift) |
| 历史面板、搜索、预览与设置 | [HistoryPanel](Sources/Clip3/HistoryPanel.swift) · [HistorySearchField](Sources/Clip3/HistorySearchField.swift) · [ContentPreviewController](Sources/Clip3/ContentPreviewController.swift) · [SettingsView](Sources/Clip3/SettingsView.swift) |
| 从点击到原输入框 | [HistoryAction](Sources/Clip3/HistoryAction.swift) · [PanelController](Sources/Clip3/PanelController.swift) · [InsertionTarget](Sources/Clip3/InsertionTarget.swift) · [TextInsertion](Sources/Clip3/TextInsertion.swift) |
| 临时借用和恢复剪贴板 | [TemporaryPasteboard](Sources/Clip3/TemporaryPasteboard.swift) · [PasteCommand](Sources/Clip3/PasteCommand.swift) |
| 本地 OCR、模型调用与凭证 | [AIController](Sources/Clip3/AIController.swift) · [LocalOCRClient](Sources/Clip3/LocalOCRClient.swift) · [ChatCompletionsClient](Sources/Clip3Core/ChatCompletionsClient.swift) · [CredentialStore](Sources/Clip3/CredentialStore.swift) |
| 多语言与测试 | [Localization](Sources/Clip3Core/Localization.swift) · [核心测试](Tests/Clip3CoreTests/) · [集成测试](Tests/Clip3IntegrationTests/) |

## 代码与注释

使用四空格缩进，目标行宽 120。尽量把格式整理与行为修改分开提交。提交前运行 `make lint`，如有差异，用 `make format` 整理并检查改动。

用 `///` 说明类型与接口的用途、调用条件和失败行为。复杂文件按职责使用 `// MARK: -` 分段。行内注释解释关键约束，例如为什么焦点变化要取消投递、为什么不确定是否粘贴成功时不能重试。修改行为时同步更新对应注释和测试。

## 固定本机签名

经常更新日用版本时，在本机钥匙串中保留同一份专用于 Clip3 的自签代码签名证书及其私钥。可用「钥匙串访问 → 证书助理 → 创建证书」选择「自签名根证书」和「代码签名」。无需把证书设为系统全局信任，也无需把私钥导出到项目中。

1. 用 `security find-identity -p codesigning` 查看身份。在匹配列表中核对证书名称与指纹。自签身份可能不会列在已受信任的有效身份中。
2. 在项目根目录创建 `Config/LocalSigning.sha1`，只写一行该证书的 40 位大写十六进制 SHA-1 指纹，不带空格、冒号或引号。此文件已加入 `.gitignore`。
3. 运行 `make local-release`。命令只构建和验证，不会替换、启动或授权应用。首次从临时签名切换后，按[更新后重新授权](docs/GUIDE.md#更新后重新授权)检查权限。

一旦配置了指纹，`make build`、`make release` 和 `make check` 都会在 Xcode 构建后调用 `Scripts/LocalSigning.sh`，按固定指纹重签，保留 Debug 的调试权限。证书或私钥不可用时构建失败。没有配置时普通构建沿用临时签名，若检测到 `/Applications/Clip3.app` 已使用证书签名则会拒绝退回临时签名。

脚本核对每个架构的签名与叶证书指纹，再按 [Apple TN3127](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements) 双向验证已安装的证书签名版和新产物是否满足彼此的指定要求。遇到不兼容时，先检查是否换了证书或误用了另一个应用副本。请勿安装构建失败后留下的中间产物。此流程专用于本机自签身份，公开分发需单独走 Developer ID 签名与公证流程。

## 开发与验证

- 核心逻辑放在 `Sources/Clip3Core/`，AppKit、SwiftUI 和系统服务适配放在 `Sources/Clip3/`。修改用户可见文案时，同步核对简体中文、繁体中文和英文。
- 修复缺陷时，尽量在 `Tests/Clip3CoreTests/` 或 `Tests/Clip3IntegrationTests/` 补充能复现问题的测试。使用命名剪贴板、临时目录、独立偏好设置和模拟服务，避免读写日常数据或调用真实模型。
- 修改插入逻辑时，分别验证光标、文字选区和不支持的控件。核对目标文稿的实际内容与光标位置。直接写入不应改动剪贴板，临时粘贴应尝试恢复且保留期间的新复制。另测明确选择复制的路径。
- 验证网页插入时，在项目根目录运行 `open Tests/Manual/INSERTION-CHECK.html`，按[测试页](Tests/Manual/INSERTION-CHECK.html)的说明检查单行、多行和富文本输入框。
- 修改权限、存储、网络或日志行为时，说明数据流变化，并同步更新[隐私说明](PRIVACY.md)。

## 更新中英文 README

修改安装步骤、快捷键、权限或默认行为时，请同步更新[中文版](README.md)和[英文版](README.en.md)，并核对界面中的实际菜单名称。

[生成脚本](Scripts/RenderReadme.swift)在独立进程内用虚构海报、路线和自定义指令离屏绘制界面。脚本使用命名剪贴板、内存历史和预设识别文字，无需配置模型服务。运行 `make readme-preview` 后，分别检查中英文封面、欢迎页、文本筛选、图片识别设置和 AI 指令。注意搜索结果的最后一项和表单底部的说明是否完整。不同 macOS 版本的字体和窗口外观会有差异，无需仅为系统差异更新图片。

应用和菜单栏图标由 [BrandArtwork](Sources/Clip3/BrandArtwork.swift) 绘制。可将各尺寸导出到本地预览目录，确认后再替换资源目录中同名的 PNG，保留原来的 `Contents.json`。

```sh
mkdir -p .build/tools
xcrun swiftc Sources/Clip3/BrandArtwork.swift Scripts/GenerateIcons.swift -o .build/tools/clip3-icons
.build/tools/clip3-icons Artifacts/Brand
```

## 提交改动

提交时说明改动目的、验证结果和未覆盖的环境。请勿提交密钥、个人配置、真实剪贴板、构建产物或签名材料。

代码与随附文档采用 [MIT 许可证](LICENSE)。图标设计及生成图片另受[图标版权声明](ARTWORK.md)约束。分发自己的版本前请替换这些图标或取得授权。
