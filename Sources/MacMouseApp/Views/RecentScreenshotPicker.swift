import AppKit
import SwiftUI

/// Runs in the existing nonactivating basket panel, with a separate selection
/// from the files already in the basket.
struct RecentScreenshotPicker: View {
    @ObservedObject var basket: FileBasketController
    let batch: ScreenshotBatchAction
    let picker: FileBasketController.ScreenshotPicker
    @State private var returnTo: UUID?

    private var index: Int? { batch.items.firstIndex { $0.id == picker.previewID } }
    private var allSelected: Bool { picker.selection.count == batch.count }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if let index {
                    Button("返回", systemImage: "chevron.left") { basket.previewScreenshot(nil) }
                        .buttonStyle(.plain)
                    Text("第 \(index + 1) / \(batch.count) 张").monospacedDigit().foregroundStyle(.secondary)
                    Spacer().frame(height: 28).overlay { BasketTitleHandle() }
                    Button("上一张", systemImage: "chevron.left") { basket.stepScreenshotPreview(-1) }
                        .labelStyle(.iconOnly).buttonStyle(PaletteButtonStyle()).disabled(index == 0)
                    Button("下一张", systemImage: "chevron.right") { basket.stepScreenshotPreview(1) }
                        .labelStyle(.iconOnly).buttonStyle(PaletteButtonStyle()).disabled(index == batch.count - 1)
                } else {
                    HStack {
                        Text("最近截图").font(.headline)
                        Text("\(batch.count) 张").foregroundStyle(.secondary)
                        Spacer()
                    }
                    .frame(height: 28)
                    .overlay { BasketTitleHandle() }
                    Button(allSelected ? "取消全选" : "全选") {
                        if allSelected { basket.clearScreenshotSelection() } else { basket.selectAllScreenshots() }
                    }
                    .buttonStyle(.plain).foregroundStyle(.tint)
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 10)
            Divider()
            if let index {
                let item = batch.items[index]
                Button { basket.toggleScreenshot(item.id) } label: {
                    screenshot(item, large: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("第 \(index + 1) 张截图")
                .accessibilityValue(picker.selection.contains(item.id) ? "已选" : "未选")
                .help("点按图片切换勾选")
                .padding(14)
            } else {
                grid
            }
            Divider()
            HStack(spacing: 10) {
                Text("已选 \(picker.selection.count) / \(batch.count) 张")
                    .foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button("取消", action: basket.cancelScreenshotPicker)
                Button(picker.selection.isEmpty ? "加入中转站" : "加入 \(picker.selection.count) 张",
                       action: basket.addSelectedScreenshots)
                    .buttonStyle(.borderedProminent)
                    .disabled(picker.selection.isEmpty || basket.collecting)
            }
            .padding(.horizontal, 16).frame(height: 54)
        }
        .onChange(of: picker.previewID) { old, new in returnTo = new ?? old }
        .environment(\.controlActiveState, .active)
        .panelSurface()
    }

    private var grid: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: min(3, batch.count)),
                          spacing: 10) {
                    ForEach(Array(batch.items.enumerated()), id: \.element.id) { offset, item in
                        Button { basket.toggleScreenshot(item.id) } label: {
                            screenshot(item, large: false)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("第 \(offset + 1) 张截图")
                        .accessibilityValue(picker.selection.contains(item.id) ? "已选" : "未选")
                        .frame(height: 112)
                        .overlay(alignment: .bottomTrailing) {
                            Button { basket.previewScreenshot(item.id) } label: {
                                Image(systemName: "plus.magnifyingglass")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.white).frame(width: 24, height: 24)
                                    .background(.black.opacity(0.62), in: Circle())
                                    .frame(width: 32, height: 32).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).padding(2)
                            .accessibilityLabel("放大查看第 \(offset + 1) 张截图")
                            .help("放大预览")
                        }
                        .id(item.id)
                    }
                }
                .padding(14)
            }
            .onAppear { if let returnTo { proxy.scrollTo(returnTo, anchor: .center) } }
        }
    }

    private func screenshot(_ item: ScreenshotBatchAction.Item, large: Bool) -> some View {
        let selected = picker.selection.contains(item.id)
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return ScreenshotThumbnail(batch: batch, item: item, size: large ? 1440 : 400)
            .id(item.revision)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.primary.opacity(0.05))
            .clipShape(shape)
            .overlay { shape.strokeBorder(selected ? Color.accentColor : .primary.opacity(0.15), lineWidth: selected ? 2.5 : 1) }
            .overlay(alignment: .topLeading) {
                ZStack {
                    Circle().fill(selected ? Color.accentColor : .black.opacity(0.35))
                    Circle().strokeBorder(.white, lineWidth: 1.5)
                    if selected {
                        Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                    }
                }
                .frame(width: 21, height: 21).shadow(color: .black.opacity(0.22), radius: 1)
                .padding(8)
            }
            .contentShape(shape)
            .privacySensitive()
    }
}

/// The revision is the identity of this view. Editing a pin replaces the
/// previous bitmap immediately, even when decoding the new one is slow.
private struct ScreenshotThumbnail: View {
    let batch: ScreenshotBatchAction
    let item: ScreenshotBatchAction.Item
    let size: Int
    @State private var image: CGImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFit()
            } else if failed {
                Text("无法预览").font(.callout).foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task {
            guard image == nil else { return }
            let result = await batch.thumbnail(item, size)
            guard !Task.isCancelled else { return }
            image = result
            failed = result == nil
        }
    }
}
