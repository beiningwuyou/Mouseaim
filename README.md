# Mouseaim

**macOS 鼠标与触控板工具 · 1.18.4 · [MIT](LICENSE)**

用鼠标右键或触控板双指框选截屏、录屏，双击收集文件，长按打开快捷面板。

Mouseaim is a native macOS utility for mouse and trackpad gestures, screen capture, file collection and Finder actions. Built with SwiftUI and AppKit. The interface is in Simplified Chinese.

[从源码构建](#从源码构建) · [权限与数据](PRIVACY.md) · [参与开发](CONTRIBUTING.md)

## 常用操作

| 操作 | 鼠标 | 触控板 |
| --- | --- | --- |
| 系统菜单 | 单击右键 | 双指点按 |
| 收集到中转站 | 选中项目后双击右键 | 双指连续点按两次 |
| 截屏或录屏 | 长按右键后拖动，点中键可切换录屏 | 双指按住，看到十字后松开，单指拖动框选，再选截屏或录屏 |
| 快捷面板 | 长按中键 | 三指按住 |
| 取消框选 | Esc | Esc |

长按默认 350 毫秒，可在「通用」调整。触控板需要开启 macOS 的双指辅助点按。设置窗口右上角的问号会显示当前页的用法。

- **鼠标与触控板**　外接鼠标默认共用按键映射，支持侧键、平滑滚动和按应用设置。连续滚动保留系统行为。
- **文件与图像**　访达右键菜单、批量改名、中转站、剪贴板历史、桌面贴图、截图编辑和录屏转 GIF。
- **文字工具**　识字、翻译和可选的 AI 文本处理。构建及使用基本手势无需 API 密钥或 AI 账号。

部分驱动会把侧键转成键盘快捷键。鼠标与触控板混用时，缺少触控或压力信息的右键事件可能按普通鼠标处理。中转站启用时，可收集位置的单击菜单会等待系统双击间隔。

## 从源码构建

运行需要 macOS 14 或更高版本，录屏需要 macOS 15 或更高版本。请使用含完整 macOS SDK 的 Xcode。当前版本在 Apple 芯片、Xcode 27.3、Swift 6.4.4 上验证，代码用到了 macOS 26.4 SDK 的翻译接口。Intel Mac 尚未实测。

```sh
git clone https://github.com/beiningwuyou/Mouseaim.git
cd Mouseaim
bash scripts/build_app.sh
```

输出为 `dist/Mouseaim.app`，含访达扩展。Swift Package 没有外部包依赖。构建默认使用本机临时签名，不读取开发者的证书或签名配置。重建前请移走已有的 `dist/Mouseaim.app`。

**已有安装时**，先保存需要的临时项目。退出会清空内存中的中转站和剪贴板历史。不同构建共用应用标识和设置目录，更换签名可能需要重新授权。请避免同时运行两个版本。

将应用拖入「应用程序」并打开。临时签名适合本机调试，系统可能限制扩展和部分授权。需要稳定签名时可使用自己的代码签名身份，详见[构建说明](CONTRIBUTING.md)。

## 第一次使用

1. 在「通用」授予辅助功能权限，启用全局手势。仅在需要截屏或录屏等功能时允许屏幕访问。
2. 使用访达菜单时，在系统扩展设置中启用 Mouseaim 访达扩展。
3. 在「通用 → 查看运行详情」检查鼠标监听和触控板状态。菜单栏图标可用于暂停手势或打开设置。

剪贴板历史和文字存档分开控制。AI 功能通过本机命令行工具运行，服务可能联网。使用前请阅读[权限、存储和数据去向](PRIVACY.md)。

## 源码结构

| 目录 | 内容 |
| --- | --- |
| `Sources/MacMouseCore` | 手势识别、配置、剪贴板和文件处理 |
| `Sources/MacMouseApp` | 设置窗口、输入监听、截屏录屏和工具面板 |
| `Sources/FinderSyncExtension` | 访达扩展 |
| `Resources`、`Design` | 应用元数据、图标和安装窗口资源 |
| `Tests`、`scripts` | 自动化测试与本机构建脚本 |

Mouseaim 为独立项目。文中涉及的第三方产品名称和商标归各自权利人所有。
