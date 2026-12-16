<p align="center">
  <img src="Sources/Clip3/Resources/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" alt="Clip3 笑脸剪贴板图标" width="96" height="96">
</p>

<h1 align="center">Clip3</h1>

<p align="center">
  <strong>简体中文</strong> · <a href="README.en.md" lang="en">English</a>
</p>

<p align="center">
  <strong>按 <kbd>⌥</kbd> <kbd>V</kbd> 找回复制过的内容，连截图里的文字也能搜到。</strong>
</p>
<p align="center">
  macOS 14+ · Apple 芯片与 Intel · 菜单栏剪贴板工具
</p>
<p align="center">
  <a href="#快速开始">快速开始</a> ·
  <a href="#常用操作">常用操作</a> ·
  <a href="docs/GUIDE.md">使用指南</a> ·
  <a href="PRIVACY.md">隐私说明</a> ·
  <a href="CONTRIBUTING.md">参与开发</a>
</p>

![Clip3 浅色历史面板中搜索“海湾”，右侧深色预览窗口展示命中的音乐节海报和识别出的时间、地点](docs/images/clip3.png)

还记得演出在「海湾公园」，却忘了是哪张海报？在 Clip3 里搜「海湾」，就能一起找出海报、集合地点和备忘。打开图片预览，可以只复制演出时间，也可以把识别出的文字插入聊天框。

Clip3 在本机保存文字、富文本和图片历史。**搜索、固定、预览和本地文字识别都不需要账号或 API Key。** 本页配图用示例数据绘制。

## 快速开始

### 从源码安装

准备好完整的 Xcode，在项目根目录运行以下命令。

```sh
make release && open -R .build/xcode/Release/Build/Products/Release/Clip3.app
```

构建成功后，访达会选中 `Clip3.app`。把它拖到「应用程序」并打开。

默认构建使用临时签名，适合本机试用。经常更新时，建议先[设置固定的本机签名](CONTRIBUTING.md#固定本机签名)，减少因签名变化而重复授权的情况。

### 第一次使用

1. 在欢迎页选择「开启记录」。Clip3 从此刻开始保存新复制的内容，之后可从菜单栏暂停或恢复记录。
2. 复制两段不同的文字，回到输入框，把光标放到想插入的位置。
3. 按 **⌥V**，输入第一段里的几个字，按 **回车**。默认会把选中内容插回原处。

想找音乐节的集合时间？选「文本」，输入 `海湾 西门`，就能找到同时含有这两个词的文字记录。点图钉固定集合安排。

<p align="center">
  <a href="docs/images/clip3-welcome.png"><img src="docs/images/clip3-welcome.png" width="49%" alt="Clip3 欢迎页，可在这里开启记录或暂不开启"></a>
  <a href="docs/images/clip3-search.png"><img src="docs/images/clip3-search.png" width="49%" alt="深色历史面板按文本筛选并搜索“海湾 西门”，固定的记录显示 17:45 集合"></a>
</p>

自动插入需要辅助功能权限。在「设置 → 隐私与权限」可查看授权状态。只想手动粘贴，可以在「设置 → 通用 → 单击历史项」选择「复制」，再用 **⌘V** 粘贴。

可在「设置 → 通用 → 语言」切换简体中文、繁體中文或 English。

## 常用操作

| 要做什么 | 操作 |
| --- | --- |
| 打开历史 | **⌥V**，可在「设置 → 通用」修改 |
| 缩小搜索范围 | 用空格分隔多个关键词，也可以按文本、图片、富文本筛选 |
| 选择并使用记录 | **↑ ↓** 移动，**回车**等同单击。插入、复制或预览三种模式对所有类型生效 |
| 去掉富文本格式 | 选中文字或富文本后按 **⌘↩**，仅插入纯文本 |
| 保留常用内容 | 点图钉固定。「全部清除」会移除所有未固定记录，包括筛选之外的记录 |
| 放大看图 | 悬停后点眼睛图标预览，用触控板捏合缩放。预览模式下直接单击记录 |
| 收起面板 | **Esc** 收起历史，**⌘W** 关闭当前窗口，Clip3 继续在菜单栏运行 |

## 搜索图片里的字

「设置 → AI 服务 → 图片文字识别」默认使用 **Apple Vision**，在本机识别。自动识别默认关闭，可从图片菜单手动识别，或打开「自动识别新复制的图片」。已有图片需要手动选择或批量处理。

识别完成后，搜索文字就能找到对应图片。在「插入」模式下，单击图片仍然插入原图。只需要文字时，在图片菜单里选「复制识别文字」或「插入识别文字」。

想翻译、润色、总结，或改用视觉大模型识图，可以[接入自己的模型服务](docs/GUIDE.md#配置模型服务)。远端请求会发送相应的文字或图片，服务商可能收费。API Key 保存在 macOS 钥匙串中。

配置文字服务后，可以在「设置 → AI 指令」中添加「写一条群通知」这样的自定义指令。从历史项的 AI 菜单运行它，就能把集合安排整理成一条消息，预览后再复制或插入。

<p align="center">
  <a href="docs/images/clip3-ocr.png"><img src="docs/images/clip3-ocr.png" width="49%" alt="AI 服务设置中选用本地识别（Apple Vision），自动识别默认关闭"></a>
  <a href="docs/images/clip3-instructions.png"><img src="docs/images/clip3-instructions.png" width="49%" alt="AI 指令设置中的翻译目标语言和提取日程、写群通知等自定义指令示例"></a>
</p>

## 数据与权限

- **历史保留**　默认保留 100 条普通记录，可调整为 10～10,000 条。固定项不占条数，与普通记录共用 1 GiB 原始内容预算。
- **敏感内容**　历史未额外加密。复制密码等敏感内容前，请从菜单栏暂停记录。应用只能识别部分敏感标记。
- **临时粘贴**　插入图片、富文本和部分纯文本时，Clip3 会暂时使用系统剪贴板，随后尝试恢复。期间其他应用可能读到临时内容。若又复制了新内容，优先保留新内容。

[查看数据存放位置与发送范围](PRIVACY.md) · [排查快捷键和插入问题](docs/GUIDE.md#排查快捷键和插入问题) · [私下报告安全问题](SECURITY.md)

## 参与开发

应用使用 SwiftUI 和 AppKit，历史存储使用 SQLite，无第三方 Swift 包依赖。可用 Xcode 打开 `Clip3.xcodeproj`，或在项目根目录运行以下命令。

```sh
make format   # 按项目规范格式化 Swift 文件
make check    # 检查格式、运行测试、验证 Debug 和 Release 应用包
```

[贡献指南](CONTRIBUTING.md) · [代码导航](CONTRIBUTING.md#代码导航)

## 许可

代码与随附文档采用 [MIT 许可证](LICENSE)。应用图标和菜单栏图标由 likexin 单独保留版权。分发自己的版本前，请替换图标或取得授权，详见[图标版权声明](ARTWORK.md)。
