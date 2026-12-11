# 踩坑清单

> AI 每次会话都要读。发现新坑立刻追加，写清：现象 → 原因 → 正确做法 → 来源。

| 日期 | 现象 | 原因 | 正确做法 | 来源 |
|---|---|---|---|---|
| 2026-12-11 | 设计文档说用 WhisperKit 的"毫秒级词级时间戳"直接定切点 | Whisper 的词级时间戳实测存在系统性偏移（有素材整体偏晚 0.3–0.5 秒），直接落刀会切掉半个字 | 词级时间戳只决定"删不删"，刀位由音频 RMS 能量包络决定并吸附到静音段中点；偏移量由 T-08 实测确认 | 设计评审 P0-6；外部实测经验 |
| 2026-12-11 | 设计文档的 `timeline.json` 里 segments 用源时间、brolls 用时间线时间 | 两套时间参考系混用，剪掉一段后其余标记会静默错位 | 全部统一为源时间（媒体时间），时间线时间由 segments 推导、不落盘 | 设计评审 P0-1 |
| 2026-12-11 | 设计文档用浮点秒表示时间（`1.250`、`0.042`） | 浮点累积误差，无法精确对齐帧 | 一律 `Int64` 微秒，字段名以 `Us` 结尾 | 设计评审 P0-2 |
| 2026-12-11 | 设计文档 4.2 说对 `mic.wav` 做降噪和响度标准化，AGENTS.md 又说严禁修改 `media/` | 两条自相矛盾，原始素材会被破坏 | 派生数据一律写 `derived/`，`media/` 只读并在打开时校验 SHA-256 | 设计评审 P0-5 |
| 2026-12-11 | macOS 签名变化（重装、换证书、Xcode 重新签名）后，屏幕录制 / 辅助功能授权失效 | TCC 授权与代码签名绑定，签名一变就被当成新应用 | 开发期固定一个签名身份；失效时用 `tccutil reset ScreenCapture <bundle id>` 等命令重置后重新授权 | https://www.renrendaima.com/article/38681.html |
| 2026-12-11 | 屏幕录制授权后仍然录到黑屏或只有壁纸 | 授权需要完全退出 App（Cmd+Q）再启动才生效；系统大版本升级后 TCC 记录可能失效但开关仍显示打开 | 排查顺序：确认开关 → 关掉再打开 → Cmd+Q 完全退出后重启 → `tccutil reset` 重置 → 检查 MDM 策略 | https://recorded.app/zh/blog/mac-screen-recording-permission-not-working |
| 2026-12-11 | SwiftPM 清单编译在受限沙盒里报 `sandbox-exec: sandbox_apply: Operation not permitted` | 沙盒环境限制，不是工程配置问题 | 正式工程用 XcodeGen + `xcodebuild`，或在非沙盒环境下跑 `swift build` | 本机实测 |
| 2026-12-11 | `xcodebuild build` 报 `Could not resolve package dependencies: sandbox-exec: sandbox_apply: Operation not permitted`，`-disableAutomaticPackageResolution` 也绕不过 | xcodebuild 解析本地 SwiftPM 包时必须调 sandbox-exec；agent / CI 这类沙盒运行时禁止嵌套沙盒 | App target 直接编译 `FocusCutCore/` 源码，不声明 `packages:` 依赖；`swift build/test/run` 则加 `--disable-sandbox` | T-01 实测 |
| 2026-12-11 | 用 `INFOPLIST_KEY_NSScreenCaptureUsageDescription` 声明屏幕录制权限描述，构建成功但产物 Info.plist 里查不到这个键 | Xcode 的 `INFOPLIST_KEY_` 白名单不含 `NSScreenCaptureUsageDescription`，未知键被静默丢弃，不报错 | 权限描述统一写在 `project.yml` 的 `info.properties` 里；改完用 `PlistBuddy -c Print` 核对产物里四个键都在 | T-01 实测 |
| 2026-12-11 | 开启 `kCMIOHardwarePropertyAllowScreenCaptureDevices` 后仍枚举不到 iOS 设备 | 设备未"信任此电脑"，或设置时机晚于设备枚举 | 启动时先设置属性再枚举设备；确认设备上已点"信任" | 待 T-05 实测确认 |
| 2026-12-11 | 写校验器时 `guard ... else { errors.append(...) }` 编译报 `'guard' body must not fall through` | `guard` 的 else 分支必须退出当前作用域，只 append 不 return 不算退出 | 收集错误而非提前返回的场景，else 分支显式写 `return`；或改用 `if let ... else` | T-02 实测 |
| 2026-12-11 | 用 `as? Int` 判断 JSON 整数，结果 `true` / `1.0` 都被放行 | `NSNumber` 不区分 `1`、`1.0` 和 `true`，`as? Int` 对布尔和整值浮点都成功 | 判整数用 `CFNumberIsFloatType(number) == false`；先排除 `CFGetTypeID(number) == CFBooleanGetTypeID()` | T-02 实测 |
| 2026-12-11 | 原子写入第二次覆盖同一个文件时报 `couldn't be moved ... because an item with the same name already exists` | `FileManager.moveItem` 在目标已存在时失败，而原子替换需要「无条件覆盖」语义 | 用 POSIX `rename(2)`：同一文件系统内原子且覆盖目标；不要用 `moveItem` | T-04 实测 |
| 2026-12-11 | `verify.sh` 报 `tampered_code：unbound variable`，变量明明刚赋值 | bash 里 `$var（中文）` 会把全角括号当成变量名的一部分 | 变量后紧跟非 ASCII 字符时写 `${var}` | T-04 实测 |
| 2026-12-11 | Swift 6 严格并发下，测试里的 `static let` 共享样本编译报 `not concurrency-safe` | 静态属性要求类型 Sendable，`ProjectPackage` 当时不是 | 只持有 `URL` 的值类型补上 `Sendable` | T-04 实测 |
