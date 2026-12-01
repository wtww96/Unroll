# Unroll · iPhone 滚动长截屏

Unroll 从系统录屏中提取同一页面向下滚动的内容，生成可保存、可分享的 PNG。匹配时只使用发生移动的正文，接缝位于两帧中相同的正文行。这样，第一帧的固定顶栏与最后一帧的固定底栏各保留一次。

## 在 iPhone 上使用

**留在目标页面开始截屏**

1. 打开要截取的页面，从右上角下拉控制中心。
2. 长按系统「屏幕录制」按钮，选择「Unroll」，点「开始共享」。首次使用可在「添加控制」里添加「屏幕录制」。
3. 收起控制中心，等倒计时结束，在同一页面缓慢向下滚动。
4. 轻点屏幕顶部红色的系统录制指示，在弹窗中选「停止」。在使用指南的「保存与提醒」中开启自动存到照片，此后生成的原始 PNG 会自动出现在系统「照片」中。允许通知后，可以在原页面收到保存结果。相册权限关闭时，仍可在「最近截屏」中查看和分享长图。

每次采集都在设备上处理。识别到多个互不连续的滚动区间时，Unroll 取滚动距离最长的一段，并在通知、最近截屏及预览里提示。如果整段都缺少可识别的重叠内容，Unroll 会显示原因。合成成功后清理采样帧，「最近截屏」保留过去 7 天的记录。打开 Unroll 刷新时会清理已过期的本机采集文件；已保存到系统相册的照片由相册管理。空间不足等可恢复错误会保留采样帧，可以在结果页重试。

## 用 Xcode 安装

1. 用安装了 iOS 平台组件的 Xcode 打开 `ScrollStitch.xcodeproj`。工程部署目标为 iOS 18.0。
2. 在 `Config/Identity.xcconfig` 中填写自己开发团队可用的 `CAPTURE_BUNDLE_ID`。主程序、录屏扩展及 App Group 的标识会由它派生。
3. 给 `ScrollStitch` 和 `Capture` 两个 target 选择同一签名 Team。团队需支持 App Groups，并为两个标识启用同一 App Group。具体步骤见 [Apple 的 App Groups 配置文档](https://developer.apple.com/documentation/xcode/configuring-app-groups)。
4. 连接 iPhone，选择 `ScrollStitch` scheme 并运行。控制中心录制、停止、回到 App 和相册保存的完整流程需要真机验收。

## 检查头尾是否重复

在工程目录执行以下命令，可在 Mac 上运行与主程序相同的匹配和导出代码。

```sh
swiftc -O Core/*.swift Tests/main.swift -o /tmp/jieye-scroll-tests
/tmp/jieye-scroll-tests
```

回归样本包含固定工具栏、停顿、短距离回滑、页面切换、重复图案和压缩后的中文正文。固定工具栏用例会逐像素比较整张导出 PNG 和原始连续正文。
