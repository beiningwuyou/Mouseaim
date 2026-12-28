# 参与开发

先阅读[权限与数据](PRIVACY.md)。请使用模拟文件、临时目录、独立偏好域和测试用剪贴板复现问题。不要提交私人配置、证书、密钥、真实文件样本或未经检查的截图。

## 开发环境

在装有完整 Xcode 的 Mac 上打开 `Package.swift`，或使用终端。无需第三方 Swift 包、账号或 `.env` 文件。

```sh
xcodebuild -version
xcrun --sdk macosx --show-sdk-version
swift build
swift test
```

SwiftPM 适合开发和测试。完整应用还包含图标、权限声明、菜单栏资源和访达扩展，使用以下脚本构建。

```sh
bash scripts/build_app.sh
bash scripts/verify_signing.sh dist/Mouseaim.app
dist/Mouseaim.app/Contents/MacOS/Mouseaim --self-check
```

自检使用临时配置，不安装全局输入监听。它会检查系统权限、设备数量和扩展状态。调试副本与已安装应用使用相同标识，若需验证访达服务，请只运行一个版本。不要将临时签名的开发包直接覆盖正在使用的正式安装。

## 可选步骤

- 要复用自己的签名证书，使用 `bash scripts/build_app.sh --identity "本机代码签名身份名称"`，请将示例替换为钥匙串里已有的身份。无需将证书复制到项目中。
- 在已授权屏幕访问的 macOS 15 或更高版本上，执行 `MACMOUSE_TEST_WINDOW_CAPTURE=1 swift test` 可额外运行真实截屏和录屏测试。测试仅针对专用窗口，需有可用的图形桌面。未开启时会跳过这两项。
- 执行 `dist/Mouseaim.app/Contents/MacOS/Mouseaim --render-snapshots .build/ui-snapshots` 可生成本地界面预览。检查后再分享，画面可能包含文件路径、系统版本或授权状态。
- 使用 [uv](https://docs.astral.sh/uv/) 执行 `uv run --with dmgbuild==1.6.7 python scripts/build_dmg.py dist/Mouseaim.app` 可在本机生成磁盘映像。脚本不会公证、上传或替换已存在的同版本映像。

## 提交前

1. 为修复或新行为添加测试。界面改动请检查窄窗口、浅色及深色模式。
2. 用 `git diff --cached --check` 和 `git diff --cached --stat` 检查暂存内容。建议使用 Gitleaks 等工具在本地补充检查。
3. 在拉取请求中写清复现步骤、修改内容、测试环境与尚未验证的项目。反馈输入问题时请给出按键顺序，不需要设备序列号或完整诊断日志。
