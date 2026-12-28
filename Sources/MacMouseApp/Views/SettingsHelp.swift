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

    var tips: [Tip] {
        let delay = config.preferences.holdDelayMs
        let pad = Tip("触控板框选", "开启系统的双指辅助点按。双指按住至出现十字，松开后用单指拖动，再选截屏或录屏。")
        let mouse = Tip("鼠标框选", "按住右键 \(delay) 毫秒再拖动。框选时点中键切换录屏，按 Esc 取消。")
        let basket = Tip("收集到中转站", config.preferences.fileBasketEnabled
                         ? "选中项目后双击右键，或用双指连续点按两次。单击会在双击间隔后打开菜单。"
                         : "先在「中转站」中打开开关，再双击右键或用双指连续点按两次。")
        let archive = Tip("更改存档位置", "图片、视频和剪贴板会一起改用新位置。原来的文件不会移动。")
        switch section {
        case .keys:
            switch button {
            case .right: return [mouse, pad, basket]
            case .left: return [Tip("系统操作", "用左键选择、打开或拖动项目。也可以把文件直接拖进中转站。")]
            case .middle:
                let binding = config.binding(for: .middle)
                let edit = Tip("更改手势", "点按手势可选择动作或录制快捷键。按下后直接左右拖动可执行对应动作。")
                if binding.hold == "none" { return [edit] }
                return [edit, Tip("长按 \(delay) 毫秒", binding.hold == "panel"
                    ? "移到动作上松开，移回圆心松开可取消。" : "原地按住中键执行长按动作。时长可在「通用」中调整。")]
            case .front, .back:
                return [Tip("设置侧键", "点按「单击」选择动作。前后侧键颠倒时，可在「通用」中互换。")]
            }
        case .scroll:
            return [Tip("鼠标滚轮", "这里的设置只影响鼠标滚轮。触控板和连续滚动沿用系统设置。"),
                    Tip("试滚", "点上下箭头试滚三格，比较不同速度和惯性。")]
        case .panel:
            return [Tip("选择动作", "移到动作上松开，移回圆心松开可取消。"),
                    Tip("调整布局", "点按位置可替换动作，拖动可排序。按应用设置时，可右键隐藏方向。")]
        case .rules:
            return [Tip("单独设置应用", "添加应用后，可分别开关鼠标手势和滚动增强。移除规则后恢复通用设置。")]
        case .menu:
            return [Tip("编辑菜单", "点按菜单项名称进行编辑，拖动可调整顺序。"),
                    Tip("访达中没有菜单", "在「通用」检查访达扩展。未启用时可先从访达的「服务」菜单使用文件工具。")]
        case .basket:
            return [basket, Tip("支持的内容", "可收集访达选中项、照片、桌面贴图和网页选文。收集网页图片的可见部分需要截屏权限。"),
                    Tip("分享文件夹", "分享时自动压缩为 ZIP。")]
        case .clipboard:
            return [Tip("清空历史", "只清除内存记录，保留系统剪贴板和存档文件。"),
                    Tip("文字存档", "会跳过标记为敏感或临时的文字。其他文字以明文保存。"), archive]
        case .capture:
            return [mouse, pad, Tip("编辑贴图", "点按贴图可编辑，拖动移位，滚轮缩放。编辑会更新存档。")]
        case .recording:
            if #available(macOS 15, *) {
                return [pad, Tip("全屏录像", "从 Mouseaim 菜单栏选「全屏录像」。录制选区时可拖动浮条上的四向箭头移动选区。"),
                        Tip("转为 GIF", "动图保存在原视频旁。长录屏会降低帧率和分辨率。")]
            }
            return [Tip("系统要求", "录屏需要 macOS 15 或更高版本。"), archive]
        case .aiServices:
            return [Tip("默认服务", "整理文段和快捷 Skill 会将选文发送给指定服务。可在「数据与隐私」检查处理方式。"),
                    Tip("检测工具", "刷新只检查本机工具。测试连接时可能消耗服务额度。")]
        case .skills:
            return [Tip("快捷 Skill", "勾选后会出现在快捷面板。编辑时可指定输入来源、服务和结果处理方式。"),
                    Tip("导入 Skill", "仅导入提示词，保存前请检查内容。")]
        case .library:
            return [Tip("分配动作", "搜索动作或快捷键。点按内置动作可选择分配位置，自定义动作用旁边的「分配」按钮。")]
        case .general:
            return [pad, Tip("多台鼠标", "「全部外接鼠标」共用一套按键设置。只用龙鳞 Ace 时可切换到「仅 ROG 龙鳞 Ace」。"),
                    Tip("临时暂停", "工具栏的暂停按钮只暂停鼠标和触控板。关闭全部增强会清空剪贴板历史。")]
        }
    }
}
