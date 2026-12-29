# Mouseaim

**解放左手，只用右手鼠标。** 长按右键框选画面，长按中键呼出快捷圆盘。截图、录屏、贴图、粘贴，都可以在指针旁完成。

**官网**　[mouseaim.sheerpeacock256.chatgpt.site](https://mouseaim.sheerpeacock256.chatgpt.site/)

[下载 1.22.0 · Mac 版](https://github.com/beiningwuyou/Mouseaim/releases/download/v1.22.0/Mouseaim-1.22.0.dmg)　·　[在线体验贴图与粘贴](https://mouseaim.sheerpeacock256.chatgpt.site/#try-wheel)　·　[观看 90 秒宣传片](https://mouseaim.sheerpeacock256.chatgpt.site/media/mouseaim-122-B-Xvk9JY.mp4)　·　[下载 1080p 视频](https://github.com/beiningwuyou/Mouseaim/releases/download/v1.22.0/Mouseaim-1.22.0-Demo.mp4)　·　[从源码构建](#从源码构建)

[![Mouseaim 宣传片《就在指针旁》，点击观看 90 秒实机录屏与 1.22 界面演示](docs/media/mouseaim.jpg)](https://mouseaim.sheerpeacock256.chatgpt.site/media/mouseaim-122-B-Xvk9JY.mp4)

Mouseaim is a native macOS utility for mouse and trackpad gestures, screenshots, screen recording and floating image references. Built with SwiftUI and AppKit. The interface is in Simplified Chinese.

## 右键截图与桌面贴图

长按右键约 350 毫秒，看到十字后拖动，松开即可截图。在窗口内稍停，蓝框会吸附整个窗口。截图默认复制并存档，点浮条上的「贴图」就能边看边用。

<table>
  <tr>
    <th width="50%">框选后贴到桌面</th>
    <th width="50%">在贴图总览里多选、分享</th>
  </tr>
  <tr>
    <td><a href="docs/media/region-capture.gif"><img width="720" src="docs/media/region-capture.gif" alt="实机演示，框选访达窗口的一部分，松开后从浮条贴图"></a></td>
    <td><a href="docs/media/pin-gallery.jpg"><img width="720" src="docs/media/pin-gallery.jpg" alt="贴图总览，已选中三张贴图，右下角可分享"></a></td>
  </tr>
</table>

## 区域录屏与 GIF

框选时按住右键，点一下中键，蓝框变红。松开右键开始录制，再点浮条上的红色停止按钮结束。录制中可以暂停，也可以拖动四向箭头移动录制区域。

<table>
  <tr>
    <th width="50%">选区录屏与移动录制区域</th>
    <th width="50%">录完后转为 GIF</th>
  </tr>
  <tr>
    <td><a href="docs/media/region-recording.gif"><img width="720" src="docs/media/region-recording.gif" alt="实机演示，框选、开始录屏、移动录制区域并停止"></a></td>
    <td><a href="docs/media/recording-gif.jpg"><img width="720" src="docs/media/recording-gif.jpg" alt="录屏保存后，浮条上可以点转为 GIF 或打开"></a></td>
  </tr>
</table>

录屏需要 macOS 15 或更高版本。视频包含指针，保存为无声的 H.264 MP4。选择「转为 GIF」后，动图和原视频都会保留。

## 1.22 新增的圆盘操作

<table>
  <tr>
    <th width="50%">贴图，只缩放指针下的那张</th>
    <th width="50%">粘贴，记住打开圆盘时指向的输入框</th>
  </tr>
  <tr>
    <td><a href="docs/media/pin-zoom.gif"><img width="720" src="docs/media/pin-zoom.gif" alt="界面演示，长按中键贴图，两张图片重叠时单独缩放最上层图片"></a></td>
    <td><a href="docs/media/pointer-paste.jpg"><img width="720" src="docs/media/pointer-paste.jpg" alt="在选片备注处打开圆盘，滑到粘贴后松手"></a></td>
  </tr>
</table>

- **贴图**　右键复制图片，长按中键，滑到「贴图」松手。滚动滚轮或在触控板上捏合，只缩放指针下最上层的贴图。右击图片可恢复原始大小。
- **粘贴**　将指针放在前台应用的目标输入框，长按中键，滑到「粘贴」松手。Mouseaim 调用原应用的粘贴菜单，不模拟按键，也不自动发送。无法确认目标时，请在输入框上右击选择粘贴。
- **鼠标侧键**　在「按键与手势」中，将前侧键或后侧键的单击动作设为贴图或粘贴。两项功能都可以在剪贴板历史关闭时使用。

[在浏览器里试一试](https://mouseaim.sheerpeacock256.chatgpt.site/#try-wheel)　网页使用示例图片和文字，不读取系统剪贴板。

## 常用操作

| 动作 | 鼠标 | 触控板 |
| --- | --- | --- |
| 打开系统菜单 | 单击右键 | 双指点按 |
| 收集到中转站 | 选中项目后双击右键 | 双指连续点按两次 |
| 框选画面 | 长按右键后拖动 | 双指按住，看到十字后松开，再用单指拖动 |
| 打开快捷圆盘 | 长按中键 | 三指按住 |
| 取消圆盘操作 | 移回圆心后松手 | 移回圆心后松手 |

触控板需开启 macOS 的双指辅助点按。快捷圆盘还支持框选识字、翻译、常用语和快捷 Skill。可以按应用设置不同的圆盘布局。基础手势无需 AI 账号。

从旧版升级时，原有键盘快捷键动作会停用。请在「动作库 → 已停用的旧动作」中查看和更换。

## 下载安装

[Mouseaim 1.22.0 · 构建 56](https://github.com/beiningwuyou/Mouseaim/releases/tag/v1.22.0) 适用于 Apple 芯片 Mac，要求 macOS 14 或更高版本。安装包使用本地签名，尚未通过 Apple 公证，macOS 可能阻止打开。发布页提供 SHA-256 校验值。

升级前先保存中转站和贴图里的临时内容，退出旧版。打开 DMG，将 Mouseaim 拖入「应用程序」，再从那里打开。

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

[MIT 许可](LICENSE) · [权限与数据](PRIVACY.md) · [参与开发](CONTRIBUTING.md)
