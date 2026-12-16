<p align="center">
  <img src="Sources/Clip3/Resources/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" alt="Clip3 smiling clipboard icon" width="96" height="96">
</p>

<h1 align="center">Clip3</h1>

<p align="center">
  <a href="README.md" lang="zh-Hans">简体中文</a> · <strong>English</strong>
</p>

<p align="center">
  <strong>Press <kbd>⌥</kbd> <kbd>V</kbd> to search your clipboard history, including text in screenshots.</strong>
</p>
<p align="center">
  macOS 14+ · Apple silicon and Intel · Menu bar app
</p>
<p align="center">
  <a href="#get-started">Get started</a> ·
  <a href="#everyday-shortcuts">Everyday shortcuts</a> ·
  <a href="#search-text-in-images">Image search</a> ·
  <a href="#privacy-and-permissions">Privacy</a> ·
  <a href="#contributing">Contributing</a>
</p>

![A search for “Bay” finds a concert poster and notes in Clip3. The preview shows the poster and the text recognized on the Mac.](docs/images/clip3-en.png)

Remember the concert was at Bay Park, but forgot what time it starts? Search for **Bay** to find the poster alongside your notes. Open the preview to copy just the time, or insert the full event details into a message.

Clip3 stores text, rich text, and images on your Mac. **Search, pinning, previews, and on-device text recognition work without an account or API key.** All screenshots on this page use sample data.

## Get started

### Build from source

Install the full version of Xcode. From the project root, run the following command.

```sh
make release && open -R .build/xcode/Release/Build/Products/Release/Clip3.app
```

Finder will select `Clip3.app`. Drag it to **Applications** and open it.

Local builds use ad hoc signing by default. If you rebuild often, [set up a consistent local signing identity](CONTRIBUTING.md#固定本机签名) to help macOS retain your permissions across updates. The signing guide is in Chinese.

### Try your first insert

1. Choose **Enable Recording** on the welcome screen. Clip3 starts recording new copies from that point on. You can pause or resume recording from the menu bar.
2. Copy two different pieces of text, then place the cursor in a text field.
3. Press **Option-V (⌥V)**, type a few words from the first item, and press **Return**. By default, Clip3 inserts the selected item at the original cursor position.

Looking for the concert meetup time? Select **Text** and search for `Bay west` to find notes containing both words. Click the pin to keep the meeting details.

<p align="center">
  <a href="docs/images/clip3-en-welcome.png"><img src="docs/images/clip3-en-welcome.png" width="49%" alt="Clip3 welcome screen with the options Not Now and Enable Recording"></a>
  <a href="docs/images/clip3-en-search.png"><img src="docs/images/clip3-en-search.png" width="49%" alt="A text search for Bay west in dark mode shows a pinned note to meet at 5:45 PM"></a>
</p>

Automatic insertion requires Accessibility permission. Check **Settings → Privacy & Permissions** for the current status. If you prefer to paste manually, go to **Settings → General** and set **Click a history item** to **Copy**. You can then paste with **⌘V**.

To change the interface language, open **Settings → General → Language**. Clip3 supports English, Simplified Chinese, and Traditional Chinese.

## Everyday shortcuts

| Task | How |
| --- | --- |
| Open history | Press **⌥V**. Change the shortcut in **Settings → General**. |
| Narrow a search | Separate keywords with spaces to match all of them. Filter by **Text**, **Image**, or **Rich Text**. |
| Use a result | Move with **↑** and **↓**, then press **Return**. Clicking and pressing Return use the same action for all item types. Choose **Insert**, **Copy**, or **Preview**. |
| Strip formatting | Select a text or rich text item and press **⌘↩** (Command-Return) to insert plain text. |
| Keep an item | Click the pin. **Clear All** removes every unpinned item, including those hidden by your current filter. |
| Zoom in on an image | Hover over an item and click the eye icon. In **Preview** mode, just click the item. Pinch on the trackpad to zoom. |
| Close the panel | Press **Esc** to dismiss history or **⌘W** to close the current window. Clip3 keeps running in the menu bar. |

## Search text in images

Under **Settings → AI Services → Image Text Recognition**, the default engine is **On-device recognition (Apple Vision)**. It processes images on your Mac. Automatic recognition is off by default.

For a single image, choose **Recognize on this Mac** from its menu. To process future copies, turn on **Automatically recognize new images**. You can process older images individually or in a batch.

Once Clip3 recognizes the text, searching for it brings up the image. In **Insert** mode, clicking the result still inserts the original image. To use just the words, choose **Copy Recognized Text** or **Insert Recognized Text** from the image menu.

For translation, rewriting, summaries, or recognition with a vision model, add your own Chat Completions compatible service under **Settings → AI Services**. Remote requests send the relevant text or image to your provider, which may charge for usage. Clip3 stores API keys in macOS Keychain. See [service setup](docs/GUIDE.md#配置模型服务) (in Chinese).

Once you configure a text service, add your own instructions in **Settings → AI Instructions**. For example, create **Write a group message** and run it from a note’s AI menu to turn the meetup details into a message. Preview the result before copying or inserting it.

<p align="center">
  <a href="docs/images/clip3-en-ocr.png"><img src="docs/images/clip3-en-ocr.png" width="49%" alt="AI Services settings with Apple Vision selected and automatic recognition off by default"></a>
  <a href="docs/images/clip3-en-instructions.png"><img src="docs/images/clip3-en-instructions.png" width="49%" alt="AI Instructions settings showing the translation language and example instructions for extracting a schedule and writing a group message"></a>
</p>

## Privacy and permissions

- **History limits.** Clip3 keeps 100 unpinned items by default. You can set the limit from 10 to 10,000. Pinned items don't count toward this limit. All items share a 1 GiB storage budget for original content.
- **Sensitive data.** Clip3 stores history locally without additional encryption. Some apps mark sensitive clipboard data, but others don't. Pause recording before copying passwords or other secrets.
- **Temporary clipboard use.** To insert images, rich text, and some plain text, Clip3 temporarily uses the system clipboard. Other apps may read the temporary content. Clip3 then tries to restore the original clipboard unless you've copied something new.

Further reading in Chinese · [Data storage and sharing](PRIVACY.md) · [Troubleshooting](docs/GUIDE.md#排查快捷键和插入问题) · [Private security reports](SECURITY.md)

## Contributing

Clip3 uses SwiftUI and AppKit for the interface and SQLite for history. It has no third-party Swift package dependencies. Open `Clip3.xcodeproj` in Xcode or run these commands from the project root.

```sh
make format   # Format Swift files in place
make check    # Check formatting, run tests, and verify Debug and Release builds
```

Project documentation in Chinese · [Contributing guide](CONTRIBUTING.md) · [Code map](CONTRIBUTING.md#代码导航)

## License

The [MIT License](LICENSE) covers the code and accompanying documentation. The app and menu bar icons are separately copyrighted by likexin. Replace the icons or obtain permission before distributing your own build. See the [artwork terms](ARTWORK.md#clip3-artwork).
