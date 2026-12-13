# macOS 原生界面截图索引

单一原生设计令牌 × 14 张页面/状态截图。截图由 App target 的离线渲染模式生成：

```bash
xcodegen generate
xcodebuild build -scheme FocusCut -destination 'platform=macOS' \
  -derivedDataPath /tmp/fc-dd OTHER_SWIFT_FLAGS='$(inherited) -disable-sandbox'
/tmp/fc-dd/Build/Products/Debug/FocusCut.app/Contents/MacOS/FocusCut --render-shots docs/ui-refs
```

渲染使用 `ImageRenderer`，不依赖屏幕录制权限或窗口服务器。界面颜色使用 macOS 语义色；真机界面跟随系统浅色/深色外观和强调色。文件名前缀 `native-` 表示该设计令牌。

## 页面与状态

| 序号 | 页面 | 状态 | 逻辑尺寸 |
|---|---|---|---|
| 01 | 菜单栏录制器 | 待命 | 332×560 |
| 02 | 菜单栏录制器 | 空：未勾选采集源 | 332×560 |
| 03 | 菜单栏录制器 | 未授权：麦克风权限被拒 | 332×560 |
| 04 | 菜单栏录制器 | 出错：磁盘空间不足 | 332×560 |
| 05 | 录制中指示 | 录制中 | 332×300 |
| 06 | 剪辑台 | 就绪 | 1120×740 |
| 07 | 剪辑台 | 空：尚未转写 | 1120×740 |
| 08 | 剪辑台 | 加载中：转写中 | 1120×740 |
| 09 | 剪辑台 | 出错：EDL 校验失败 | 1120×740 |
| 10 | 导出面板 | 待导出 | 460×420 |
| 11 | 导出面板 | 导出中 | 460×420 |
| 12 | 导出面板 | 导出失败 | 460×420 |
| 13 | 工程列表 | 有工程 | 540×460 |
| 14 | 工程列表 | 空：没有工程 | 540×460 |
