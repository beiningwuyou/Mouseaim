import MacMouseCore
import SwiftUI

/// Only show instructions for the current pane and the selected button.
struct SettingsHelp: View {
    let section: SettingsSection
    let button: MouseButtonID
    let config: MacMouseConfiguration

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(section == .keys ? button.title : section.title)
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            ForEach(tips, id: \.title) { tip in
                VStack(alignment: .leading, spacing: 4) {
                    Text(tip.title).fontWeight(.medium)
                    Text(tip.detail).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .frame(width: 290, alignment: .leading)
        .padding(18)
    }

    struct Tip {
        let title: String
        let detail: String

        init(_ title: String, _ detail: String) {
            self.title = title
            self.detail = detail
        }
    }

    static func pinInstruction(for config: MacMouseConfiguration) -> String {
        if config.usesAppPanels { return "可在分应用圆盘中添加「贴图」" }
        let middle = config.binding(for: .middle).hold == "panel"
        let layout = middle ? config.middleHoldLayout(for: .global) : config.panelLayout(for: .global)
        guard layout.slots.contains("pinClipboard") || layout.tools.contains("pinClipboard") else {
            return "可在快捷圆盘中添加「贴图」"
        }
        let position = layout.tools.contains("pinClipboard") ? "圆盘下方" : "圆盘上"
        return middle ? "按住中键，移到\(position)的「贴图」后松开" : "在\(position)选择「贴图」"
    }

    var tips: [Tip] {
        let delay = config.preferences.holdDelayMs
        let pad = Tip("触控板框选", "开启系统的双指辅助点按。双指按住约 \(config.preferences.trackpadHoldDelayMs) 毫秒至出现十字，直接拖动，或松开后用单指拖动。")
        let mouse = Tip("鼠标框选", !config.preferences.rightHoldCaptureEnabled
                        ? "长按框选已关闭。点按右键示意图可重新开启。"
                        : "按住右键 \(delay) 毫秒再拖动。框选时点中键切换录屏。")
        let basket = Tip("收集到中转站", config.preferences.fileBasketEnabled
                         ? (config.preferences.doubleRightClickToCollect
                            ? "在启用的来源双击右键或双指连按两次。单击右键仍可打开菜单。"
                            : "双击收集已关闭。仍可将文件拖入中转站。")
                         : "先在「中转站」中打开开关，再双击右键或用双指连续点按两次。")
        let archive = Tip("更改存档位置", "图片、视频和剪贴板会一起改用新位置。原来的文件不会移动。")
        switch section {
        case .keys:
            switch button {
            case .right: return [mouse, pad, basket]
            case .left: return [Tip("系统操作", "用左键选择、打开或拖动项目。也可以把文件直接拖进中转站。")]
            case .middle:
                let binding = config.binding(for: .middle)
                let edit = Tip("更改手势", "点按手势可选择动作。按下后直接左右拖动可执行对应动作。")
                var result = [edit]
                if binding.hold != "none" {
                    let hold = binding.hold == "panel" ? "移到动作上松开，移回圆心松开可取消。"
                        : binding.holdUp == "none" ? "原地按住中键执行长按动作。时长可在「通用」中调整。"
                        : "原地松开执行长按动作。向上滑动后松开只执行上滑动作。"
                    result.append(Tip("长按 \(delay) 毫秒", hold))
                }
                if binding.hold == "panel" || binding.holdUp != "none" {
                    result.append(Tip("长按后上滑", binding.hold == "panel"
                        ? "默认沿用圆盘顶部动作。单独设置后，只有鼠标中键打开的圆盘会改用此动作，触控板保持原布局。"
                        : "按住中键 \(delay) 毫秒，向上滑动后松开。滑回起点再松开可取消。"))
                }
                return result
            case .front, .back:
                return [Tip("设置侧键", "点按「单击」选择动作。前后侧键颠倒时，可在「通用」中互换。")]
            }
        case .scroll:
            return [Tip("鼠标滚轮", "这里的设置只影响鼠标滚轮。触控板和连续滚动沿用系统设置。"),
                    Tip("试滚", "点上下箭头试滚三格，比较不同速度和惯性。")]
        case .panel:
            return [Tip("选择动作", "移到动作上松开，移回圆心松开可取消。"),
                    Tip("默认圆盘", "按住中键，移到圆盘下方的「贴图」后松开，可把复制的图片贴在桌面。选「粘贴」可将剪贴板内容放到原来的输入位置。"),
                    Tip("调整布局", "点按位置可替换动作，拖动可排序。按应用设置时，可右键隐藏方向。")]
        case .rules:
            return [Tip("继承通用设置", "只需修改有差异的选项。关闭手势后，双击收集和长按框选也会停用。"),
                    Tip("添加最近使用的应用", "切换到目标应用，再回到这里。点应用旁的按钮即可添加或编辑规则。"),
                    Tip("复制规则", "在编辑窗口中点「复制规则自…」，选取来源并保存。")]
        case .menu:
            return [Tip("编辑菜单", "点按菜单项名称进行编辑，拖动可调整顺序。"),
                    Tip("访达中没有菜单", "在「通用」检查访达扩展。未启用时可先从访达的「服务」菜单使用文件工具。")]
        case .basket:
            return [Tip(basket.title, basket.detail + "点「预览与多选」或顶部的「最近截图」，勾选后一起加入。点放大镜看大图。停止截图 5 分钟后结束分组。"),
                    Tip("网页图片", "在 Pinterest 等支持的网站，双击右键打开卡片详情，再对主图双击右键。会联网检查原图，找不到时打开当前图片。打开页面不会加入中转站。普通网页收图需要截屏权限。"),
                    Tip("悬停预览", "将指针停在图片、摘录或文件上可查看预览，移开收起。只勾选文字后点「复制文本」，即可按顺序复制正文。")]
        case .phrases:
            return [Tip("点选粘贴", "在输入框里打开「常用 Prompt」，选分类后点名称即可粘贴到原应用。Mouseaim 不会自动发送。拖动浮窗顶部空白处可移动窗口。"),
                    Tip("管理常用语", "在本页搜索或编辑常用语，点图钉置顶，拖动左侧手柄排序。选中分类后，点「管理分类」可改名或合并。")]
        case .clipboard:
            return [Tip("贴出剪贴板图片", "复制图片后，\(Self.pinInstruction(for: config))。也可在「按键与手势」中把贴图分配给侧键。无需开启剪贴板历史。"),
                    Tip("历史与存档", "清空历史只清除内存记录，保留系统剪贴板和存档文件。文字存档会跳过标记为敏感或临时的文字，其他文字以明文保存。"), archive]
        case .capture:
            return [Tip("框选与吸附", "在「按键与手势」开启长按框选后，按住右键 \(delay) 毫秒或双指按住 \(config.preferences.trackpadHoldDelayMs) 毫秒再拖动。看到「停留选窗口」时稍停即可吸附。"),
                    Tip("松开后直接截图", "鼠标和触控板共用此开关。关闭后先确认选区。「先编辑再复制」始终先确认，编辑后手动复制并存档。确认栏和截图浮条都可录屏。连续截图后，在最后一张的浮条选「仅这张」或全部加入中转站。"),
                    Tip("编辑与缩放贴图", "点按贴图可编辑，拖动移位。编辑已存档的贴图会更新存档。滚动滚轮或捏合触控板，只缩放指针下最上层的贴图。右击贴图可放大、缩小或恢复原始大小。大图会适应屏幕。")]
        case .recording:
            if #available(macOS 15, *) {
                return [Tip("录制选区", "右键或双指长按框选后，点「录制选区」。按住右键框选时也可点中键切换录屏。保存后，点浮条上的「加入中转站」，或从菜单栏加入上次录屏。"),
                        Tip("录屏模式", "流畅适合拖动演示，高清保留更多文字细节，节能降低负载。菜单栏可全屏录制。移动选区时暂停写入，松手后继续。"),
                        Tip("异常中断", "在「屏幕录制」中恢复当前存档位置的可读片段。若录制期间复制过其他内容，请手动复制视频。")]
            }
            return [Tip("系统要求", "录屏需要 macOS 15 或更高版本。"), archive]
        case .aiServices:
            return [Tip("默认服务", "AI 提示词会将选文发送给指定服务。在「隐私与数据」可选择发送前确认。"),
                    Tip("检测工具", "刷新只检查本机工具。测试连接时可能消耗服务额度。")]
        case .skills:
            return [Tip("本机处理", "组合文本步骤，在编辑器里试用。选文与结果都留在本机，不需要 AI 服务。"),
                    Tip("AI 提示词", "在「精选 Skill」查看选文和结果示例，编辑后保存。也能手动导入 SKILL.md 正文。运行时由所选服务处理。"),
                    Tip("系统操作", "把常用的系统功能或自定义动作加入「快捷 Skill」菜单。")]
        case .library:
            return [Tip("分配动作", "搜索动作名称。点按内置动作可选择分配位置，自定义动作用旁边的「分配」按钮。")]
        case .privacy:
            return [Tip("临时暂停", "暂停期间的新复制内容不加入历史或文字存档。"),
                    Tip("选文与 AI", "检查允许读取选文的应用和需要发送前确认的任务。部分 AI 服务可能联网。"),
                    Tip("清理存档", "先预览文件，再确认清理。无法确认来源的文件会保留。")]
        case .general:
            return [pad, Tip("多台鼠标", "「全部外接鼠标」共用一套按键设置。只用龙鳞 Ace 时可切换到「仅 ROG 龙鳞 Ace」。"),
                    Tip("设备诊断", "点「设备诊断」查看按键编号、触点和手势。打开「使用引导」可用示例练习。")]
        }
    }
}
