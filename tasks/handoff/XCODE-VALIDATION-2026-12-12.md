# Xcode 验证、运行与业务测试（2026-12-12）

## 执行环境

- Xcode 27.2；工程：`FocusCut.xcodeproj`；Scheme：`FocusCut`；运行目标：`My Mac`。
- 首次启动时按用户授权安装了 Xcode 系统组件，并将“External Agent Access Control”设为 `Never`，没有开放外部代理访问。
- Xcode Build：`FocusCut Build Succeeded`。
- Xcode Test：`FocusCut Test Completed`。Test Navigator 显示 `FocusCut` 13 Tests Passed、`FocusCutAppTests` 13 Tests Passed，共 26 条通过。
- Product > Run：状态显示 `Running FocusCut`。运行产物 bundle ID `local.focuscut.FocusCut`，版本 `0.1.0`，build `1`，路径：`~/Library/Developer/Xcode/DerivedData/FocusCut-dijwakvorkvduxgsvyhlldnpaxhi/Build/Products/Debug/FocusCut.app`。

## 业务场景覆盖（Xcode Test Navigator 实测 Passed）

- 工程发现、打开、切换、后台预览帧渲染；启动时自动恢复中断工程；篡改 `media/` 的完整性告警；拒绝 0 时长工程。
- 离线去静音、撤销；真实 FCPXML/MP4 导出；取消导出不显示错误；删除当前工程后编辑状态清空且样式修改不会重建残留目录。
- 录制源选择、空视频源拦截、权限和磁盘预检、暂停/恢复/结束状态机、磁盘不足恢复、设备热插拔同步。
- 逐字稿错词删除、精准切片、移除落入删除区间的缩放并撤销；时间线与样式交替编辑的逆序撤销/重做和双文件落盘；缩放块与滑块拖动边界限制及单次快照。
- 静音阈值防误切短停顿、纯 iOS 布局；导出防重复启动、进度范围、取消/重试/完成状态；14 个界面页面状态可构造。

## 安装状态与边界

Xcode Run 已在 `My Mac` 上运行当前 Debug 构建。随后将该测试构建安装到 `/Applications/FocusCut.app`；原有版本保留在 `/Applications/FocusCut.app.previous-20261212`。安装后核验 `codesign --verify --deep --strict` 通过，bundle ID=`local.focuscut.FocusCut`、版本=`0.1.0`、build=`1`；安装包主程序与资源目录和 Xcode 测试产物逐项一致。

Xcode 自动化连接不到无标准窗口的菜单栏应用，因此业务实测来自 Xcode AppBridge/AppState 测试目标；没有手动点击系统权限弹窗，也没有连接真实 iPhone/iPad 或采集设备。

## 录制失败跟进（2026-12-13）

- 系统设置中已观察到 FocusCut 的“录屏与系统录音”开关为开启；摄像头和麦克风开关此前也已开启。
- 用户反馈仍无法录制。`FocusCutApp` 的工程列表“开始录制”入口已改为打开可见的“录制设置”窗口，避免预检错误藏在工程列表后；窗口内的启动错误会显示具体原因。
- macOS 对屏幕录制授权变更要求完全退出并重新启动应用。检查时 FocusCut 仍在运行；CUA 无法附着到无标准窗口的菜单栏进程，因此本次没有完成应用重启、实际采集或媒体文件核验。
- 后续验证：用户完全退出并重开 `/Applications/FocusCut.app`，从“录制设置”开始录制 2–3 秒，停止后确认工程列表出现新工程且媒体时长大于 0；若启动仍失败，按窗口内的完整错误信息继续修复。
