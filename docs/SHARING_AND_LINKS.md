# 分享接收与深链接

## 账号间共享

整本复制每批最多 100 篇。客户端保持同一任务 ID，在网络失败或 502/503/504 后自动重试；再次点击同一笔记本的复制按钮可继续本页面未完成的任务。服务端保存固定来源清单、预分配副本 ID 和逐篇断点，更新正文与更新断点同事务提交，完成时核对全部笔记和正文。复制期间来源发生变化会报错，需重新确认更新旧副本。旧版超时留下的部分副本可以通过“更新旧副本”分批补齐。

“共享给我的”按共享者用户名分组，单篇笔记直接列在用户下，共享笔记本作为子项；“我共享的”按接收者分组，包含单篇笔记与笔记本。收到的笔记只读，信息栏显示共享者，只允许复制，不允许移动或编辑原文。普通笔记本菜单可共享整本，并选择是否包含已有子笔记本；收到的笔记本可整本复制到自己的账号。

笔记和笔记本重复复制都先查询服务端的来源记录，提示复制新副本、更新旧副本或取消。更新保留副本 ID、位置以及笔记本内本地新增项；覆盖来源的标题、正文、标签、格式和附件。以前未记录来源的旧副本无法自动识别。复制需要联网并同步目标笔记本，所有请求使用 API2；撤销共享后已有独立副本仍保留。共享导航及笔记本信息按账号缓存，历史“移动共享”归属不再混入自己的笔记本。

移动端的外部入口分三类：Android 的系统分享接收、iOS 的 Share Extension，以及账号绑定的深链接。三者都只做本机接收与导入：分享内容先落本地收件箱，用户确认服务器、账号和笔记本后才写入 SQLite，上传沿用 API2 同步；扩展不会自动启动主应用，也不在扩展内登录或联网。

共同约束：收件箱最多 8 项，文本单项最多 256 KiB UTF-8，资源按平台限额校验；整批校验通过才入队，导入确认后才清理原件；切换账号不会把已绑定条目改投其他账号。深链接只打开与当前账号的服务器地址和用户 ID 同时匹配的目标。

## Android 分享接收

`LaunchActivity` 接收外部入口，完成引擎准备后将原始 Intent（含 MIME、ClipData、extras 与 URI 授权标志）转交 `MainActivity`。后者处理 `ACTION_SEND` / `ACTION_SEND_MULTIPLE` 的文本、图片和附件（通配 MIME）。支持 `EXTRA_TEXT` 单项/列表，以及 `EXTRA_STREAM` 或 ClipData 中的文件 URI。纯文本和 Markdown 文件严格按 UTF-8 解码；其余内容按二进制原件保存。

- 每批最多 8 项，持久收件箱总容量也是 8 项，文本单项最多 256 KiB UTF-8，二进制单文件最多 32 MiB。私有分享暂存目录总量最多 96 MiB（含正在读取的文件），超限拒绝，不淘汰待导入原件。
- 文件只从 `content://` URI 读取；Android 检查来源授予的 URI 读取权限。
  拒绝应用自身的 provider，不能从外部分享入口读取应用内部文件。
- 不需要存储/媒体读取权限，不保存长期 URI 授权，也不读取任意文件路径。
- `SharedTextDecoder` 严格验证 UTF-8、拒绝 NUL/空白/非法编码，支持 UTF-8 BOM，
  保留正文和换行，不执行或下载正文链接。标题限制按 Unicode 码点计算。
- 文件在最多 2 个后台 worker 中读取；每批 15 秒后提示超时并拒绝迟到结果。
  无响应 provider 的系统 I/O 不保证立即中止，其 worker 位置在实际返回前仍占用，
  避免无界线程/任务增长。普通文本接收不依赖文件 worker。
- 同一批全部读取和验证成功后，才在主线程检查最新队列剩余容量并一次 commit。
  任一文件失败、超限或容量不足，整批不新增记录。文件附带的 `EXTRA_TEXT`
  作为独立待导入文本保留，也计入容量，避免静默丢弃说明文字。
- 二进制文件以随机 ID 存在私有 `filesDir/shared_resources`，不使用来源文件名构造路径。文件 fsync 完成后才能入队；导入确认后移除原件，下次初始化或入队清理无队列引用且不在读取中的残留文件。
- Flutter 只在用户选择账号后按 ID/accountKey 读取已认领原件，并验证长度；笔记与待上传任务同一数据库事务保存，失败全部回滚，不提前 acknowledge。PNG/JPEG 可规范化为正文图片，或取消勾选保留为普通附件。未联网、不自动上传；后续上传复用 API2 和资源队列。
- 稳定 ID 在读取前生成；打开工作区后，沿用账号/笔记本确认、claim、
  本地幂等导入、acknowledge 和 API2 同步。切换账号不自动改投已绑定分享。
- Activity 重建不重放已接收 intent；读取完成时通知当前 Flutter engine。
  保存成功前进程若被系统杀死，未完成的读取不能保证恢复，需要来源重新分享；
  成功提示只在本机队列持久写入完成后显示。

### 验证

```sh
bash scripts/test_android_share_decoder.sh
```

脚本使用 `JAVA_HOME`，未设置时使用 Android Studio 自带 JDK；编译生产 Java 解码器和资源暂存模块。
覆盖 UTF-8/BOM、多字节跨块、恰好达限/超限、无限长度流读取界限、来源读取失败、
中断、NUL/空白和 Unicode 标题；资源测试覆盖二进制保真、重开读取、路径拒绝、空/超限文件、总容量、取消清理和读取期间的残留清理互斥。Android debug APK 构建验证 Kotlin/Java 集成和 Manifest。

#### 真实跨应用来源与导入

2026-10-20 在 Android 35 / Pixel 9 上，通过独立测试来源应用和系统分享面板，
验证了非导出 provider 的临时 URI 授权，以及一次发送 PNG、二进制文件、GIF、
带 BOM 的 UTF-8 文本和说明文字。收件箱一次新增 5 条，PNG/bin/GIF 原件逐字节
相同，中文/emoji/换行保留且去除 BOM；应用重新启动后队列不变。有效 PNG 加空文件的
失败批次在完整超时窗口内未新增任何记录，暂存目录亦无残留文件。

随后真实原生通道和生产导入对话框 **1 项设备测试通过（5 类内容循环，16 秒）**：
认领前/错误账号不能读原件、不能重新认领到其他账号；编辑标题/正文并选择笔记本后，
离线笔记和资源任务保存到独立真实 SQLite。注入首次确认清理失败，数据库重开后重试
不覆盖后续编辑、不重复导入，再通过对话框重试清理。最终宿主确认收件箱和私有原件
目录均为空。不访问真实服务器，不代表其他来源或上传同步已经通过。

复现需要 macOS、Android SDK 36/build-tools 36.0.0、JDK，以及英文系统的专用模拟器。
先安装并启动普通 debug APK，退出账号并确保分享收件箱为空，然后从 mobile-app 执行：

```sh
bash scripts/build_android_share_fixture.sh
# 使用上一步输出的 fixture.apk 路径：
python3 scripts/test_android_share_ui.py emulator-5554 /path/to/fixture.apk
# 使用 UI 验证输出的 records.json 路径：
python3 scripts/test_android_share_import.py emulator-5554 /path/to/records.json
```

如已有失效 JAVA_HOME，为构建及导入命令设置 Android Studio JDK。构建脚本只生成临时
来源 APK，不更改生产工程；UI 脚本只替换来源测试应用，拒绝非空收件箱，不清空目标
应用数据。UI 验证保留五条夹具供导入验证，导入脚本严格比对已核验记录后才执行；
失败保留现场，不删除未知记录。共用导入场景在 `native_share_import_scenario.dart`，
Android/iOS 保持各自测试入口；设备运行使用 `--no-uninstall`。
结束后重新构建并安装普通 `lib/main.dart` APK，避免保留测试入口。

尚待设备验收：更多来源应用/无授权 URI、文件选择器和云端 provider、
多项与混合说明文字、满队列、超时、后台/旋转/进程终止、与导入确认同时读取文件。
已有多项与说明文字证据只覆盖本地测试 provider，不能推广到全部来源。
JVM 测试及 APK 编译不代表上述设备用例已通过。

接口依据：[Android 接收其他应用分享](https://developer.android.com/develop/ui/compose/sharing/receive)。

## iOS 分享接收

当前实现纯文本、HTTP(S) 网页链接、图片、文件和多项接收。
这是原生 Share Extension，不依赖 Flutter 引擎在后台运行，也不在扩展内登录或联网。

### 使用流程

1. 在其他应用的系统分享面板选择 Gemsnote，确认只读预览后保存。
2. 打开 Gemsnote；工作区初始化或回到前台时读取收件箱。
3. 点击待处理分享，确认服务器、账号、笔记本后导入，也可明确丢弃。
4. 本地导入成功后才移除收件记录。后续上传沿用现有 API2 同步。

扩展不会自动启动主应用。队列最多 8 项，每项文本最多 256 KiB UTF-8，
每批资源总计最多 32 MiB。每个输入保留为独立条目，由主应用逐项导入；
满队列、无效输入、读取失败或存储失败会提示，不能以分享完成掩盖写入失败。
整批校验通过后才发布队列，不截断多个输入。网页链接按文本保存，不自动访问目标。

扩展优先接收 PNG/JPEG 表示。实际为 PNG/JPEG、8 MiB 内且宽高均不超过
4096 像素的图片进入正文图片流程；HEIC/GIF、超限图片及其他文件保留原件作为附件。
提供者临时文件在回调结束前读取，资源保存于 App Group 私有目录。
读取从已打开的普通文件描述符分块进行，并遵守整批剩余的资源容量；
超限、空文件或读取中尺寸发生变化时拒绝本批，不依赖事先的文件大小检查。
主应用认领账号后才允许通过通道读取原件；确认导入或明确丢弃后清理。
分享预览、操作和错误提示沿用主应用的 `system/zh/en` 选择。
纯文本提供者的 String、Data 或临时文件 URL，以及 `.txt`/`.md`/`.markdown`
文件 URL，按严格 UTF-8、最多 256 KiB 读取为正文并去除开头 BOM。
无效编码、空白文本、NUL、超限和非普通文件会拒绝整批，不读取远程 URL。

### 工程和签名

- Runner 依赖并嵌入 `ShareExtension.appex`，扩展仅使用原生框架。
- Runner bundle ID 为 `com.github.gemsnote`，扩展为 `com.github.gemsnote.ShareExtension`。
- 两个 target 的 Debug/Release/Profile 共用 `Shared/AppGroup.entitlements`，
  App Group 来自项目级 `GEMSNOTE_APP_GROUP`，默认 `group.com.github.gemsnote`。
- 在 Apple Developer 账号中注册相应 App Group，把两个 App ID 都加入该组，
  并为两个 target 配置同一开发团队和支持该权限的 provisioning profile。
  使用自有 bundle ID 时也需配置匹配的扩展 ID 和有权使用的 App Group。
- 两个 Info.plist 的 `GemsnoteAppGroup` 与 entitlement 使用相同 build setting；
  扩展版本从 Flutter Generated.xcconfig 读取，与主应用一致。
- 扩展不共享 token、密码或 Keychain。导入账号由主应用确认后绑定；
  已绑定条目不能因切换账号而被改投，稳定记录 ID 复用现有幂等导入。

`Shared/SharedTextStore.swift` 使用 App Group 内独立锁文件和 `flock`，
在锁内读取、校验、修改并原子替换 JSON。损坏的收件箱保留原文件并报错。
队列文件使用首次解锁后的数据保护。主应用方法通道在隐式 Flutter engine 初始化时注册。

### 验证

macOS Command Line Tools 即可运行存储测试：

```sh
bash scripts/test_ios_share_store.sh
```

它编译生产存储源码，验证持久化、容量和字节限制、账号绑定、幂等、损坏数据保护、
整批资源保存与失败、资源读取隔离、清理和图片类型回退，
还覆盖提供者文件分块读取、容量边界、剩余批次不足和非普通文件拒绝，
并启动 8 个独立进程验证并发写入不丢记录。Flutter 的
`test/shared_text_inbox_test.dart` 覆盖 Android/iOS 默认启用和初始化/前台刷新路径。

Safari 分享及图片/文件批量接收可使用独立 Xcode UI 测试工程验证；测试需要未登录的测试模拟器、
已有 CocoaPods 的 xcodeproj Ruby gem、Python 3，以及空闲的本机 8765 端口。
先构建普通 Debug 模拟器应用（**不要加 `--no-codesign`**），再运行：

```sh
DEVELOPER_DIR=/path/to/Xcode.app/Contents/Developer \
  bash scripts/with_xcode.sh flutter build ios --simulator --debug
DEVELOPER_DIR=/path/to/Xcode.app/Contents/Developer \
  bash scripts/with_xcode.sh bash scripts/test_ios_share_ui.sh <simulator-id>
```

脚本安装当前构建，启动仅监听 127.0.0.1 的网页夹具，实际操作 Safari 分享面板。
另外生成仅用于测试的 SharingFixture 应用，通过真实 UIActivityViewController
同时分享 PNG、二进制文件、GIF 与纯文本文件，检查正文图片/附件分类、
资源与来源文件逐字节一致，以及文本文件完整解码为正文。
另一用例发送有效 PNG 加空文件，确认错误提示、保存禁用、取消可用和没有部分记录。
语言用例通过主应用真实语言菜单依次选择英文、中文、英文，每轮终止并重新启动主应用，
再从独立来源应用打开分享扩展，精确核对保存/取消和导入提示语言。
结束通过同一菜单恢复原偏好，宿主核对 App Group 偏好已恢复；
三轮全部取消，宿主确认没有新增语言夹具记录。系统分享目标兼容“Gemsnote”和
“珠玑笔记”两种正式名称，不把系统选择的应用名称当成应用内语言偏好。
取消首次分享后再次保存同一测试 URL，重启主应用，检查真实 App Group 中仅有一条
完整且未认领的记录。全部测试均成功后，用生产存储代码确认移除本轮五个测试记录
及其资源，并清理来源应用本轮临时原件；不会清空其他收件记录。
失败时保留现场供排查；测试日志、截图附件和 xcresult 位于输出的临时目录，
可用 `IOS_UI_WORK_DIR` 指定专用目录复用编译缓存。脚本结束关闭其启动的网页服务。
测试当前针对 iOS 26 的中文/英文 Safari 紧凑工具栏，其他布局需适配测试定位。

#### 原生收件箱到 Flutter 离线导入

使用已安装普通 Debug 应用、收件箱为空的测试模拟器执行：

```sh
FLUTTER_BIN=/path/to/flutter/bin/flutter \
DEVELOPER_DIR=/path/to/Xcode.app/Contents/Developer \
  bash scripts/with_xcode.sh bash scripts/test_ios_share_import.sh <simulator-id>
```

脚本通过生产 Swift 存储写入带唯一标识的文本、PNG 和二进制文件夹具，
再运行 Flutter 设备测试。测试使用真实 App Group 通道和独立 SQLite 文件，
验证认领前资源不可读、其他账号不能读取或再次认领、离线导入后产生待同步任务、
数据库重开后重试不覆盖后续编辑，以及确认后原生记录/资源不可再读取。
测试还挂载生产导入对话框，编辑标题/正文、选择笔记本并保存。首次确认清理
通过测试回调注入失败，检查编辑已禁用、记录仍待确认；点击“重试清理”后
调用真实原生确认，且导入回调不重复执行。此处是可控故障注入，不代表
已制造真实的系统磁盘或进程故障。
网络客户端明确拒绝任何请求，不使用真实账号。此测试验证对话框、存储桥接和
仓库导入；不能替代工作区完整导航、系统来源分享测试或真实 API2 上传验收。

已有收件记录时脚本拒绝运行，不清空收件箱。成功时仅确认本轮三个记录并清理
独立数据库；失败时脚本不主动清理剩余夹具，日志保留在输出的临时目录。
脚本已指定 `--no-uninstall`，避免 Flutter 运行器结束时卸载应用和 App Group 数据。
共用导入场景位于 `native_share_import_scenario.dart`，iOS 保留原有入口和三条夹具；
测试中断时仍应检查剩余记录，不清空其他来源的内容。
测试会安装集成测试入口，完成后使用 DEVELOPMENT.md 中的模拟器构建命令
显式指定 `--target lib/main.dart`，重新安装普通应用。

2026-10-20 已通过 UIKit 类型检查和完整 iOS Debug 模拟器构建，
并在 iPhone 12 mini / iOS 26.3 启动主应用，确认中文登录页显示。
设备集成测试已通过主应用真实通道的 App Group 收件箱访问检查；
该检查不认领或删除现有条目。后续独立 Safari UI 测试已通过取消后重开、保存、
主应用重启后唯一 URL 记录持久化；自有 UIKit 界面实际显示中文“保存/取消”。
后续 SharingFixture 来源应用的 PNG/二进制文件/GIF/纯文本文件混合分享及空文件失败批次也通过，
分类、原件字节、文本文件完整正文和失败批次无部分记录均已核对；
新增跨进程语言验证后共 **4 项 UI 测试通过（122 秒）**，
其中英文→中文→英文、主应用重启及扩展更新专项为 63 秒。
原语言偏好恢复、取消不写收件箱和本轮五条成功分享夹具清理均经宿主核对。
测试不包含登录后的笔记导入、其他提供者、HEIC 或超限输入。
这些检查不能替代系统分享与真机验收。仍需检查：

- Release/Profile 扩展嵌入、签名、版本一致性（发布暂缓）。
- Safari 之外的纯文本和文件/图片/多项来源；已登录、后台到前台等生命周期。
- 其他来源取消、读取失败、超时、超限、满队列、系统终止扩展后重试。导入对话框编辑与一次清理失败重试已有设备测试。
- 工作区不同账号切换、真实系统确认失败、连续点击及完整导航生命周期；原生跨账号拒绝和受控重试幂等已有设备测试。
- 扩展与主应用同时保存/确认、设备锁定与解锁后的数据保护行为。
- HEIC 附件回退、其他提供者临时文件生命周期和扩展内存限制；GIF 原件回退已由系统 UI 测试验证。

实现依据：[Apple 扩展共享数据](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/ExtensionScenarios.html)、
[Apple 激活规则](https://developer.apple.com/library/archive/documentation/General/Reference/InfoPlistKeyReference/Articles/AppExtensionKeys.html)、
[Flutter UIScene 与隐式引擎通道注册](https://docs.flutter.dev/release/breaking-changes/uiscenedelegate)。

## 深链接

移动端支持以下两类账号绑定链接，其中 `note-id` 必须是 24 位十六进制 ID，`user` 必须是目标账号的服务端用户 ID：

```text
gemsnote://note/<note-id>?server=https%3A%2F%2Fnotes.example%2F&user=<user-id>
gemsnote://shared/<note-id>?server=https%3A%2F%2Fnotes.example%2F&user=<user-id>
https://notes.example/app/note/<note-id>?user=<user-id>
https://notes.example/app/shared/<note-id>?user=<user-id>
```

应用只打开与当前账号的规范化服务器地址和用户 ID 同时匹配的链接。未登录时链接保留在内存中，登录后再处理；普通笔记不在本地时先同步一次，共享链接始终进入只读页面。非法 ID、包含服务器凭据的地址、跨服务器、跨账号、已删除和已撤权目标均拒绝。

`gemsnote://` 在 Android 和 iOS 中直接可用。经过验证的 HTTPS App Links / Universal Links 需要每个自托管域名参与部署：

- Android 构建传入 `-PGEMSNOTE_LINK_HOST=notes.example`，并由该域名发布 `/.well-known/assetlinks.json`，内容绑定正式 application ID 与签名证书摘要。
- iOS 构建把 `GEMSNOTE_LINK_HOST` 设为同一域名，并由该域名发布 `/.well-known/apple-app-site-association`，内容绑定正式 Team ID 和 Bundle ID。

仓库默认使用保留域名 `links.gemsnote.invalid`，避免开发包声明任意真实站点。服务端关联文件依赖实际域名与发布证书，不属于客户端仓库，也不能由支持任意自托管服务器的单个安装包在运行时动态增加。

共享笔记本分批复制时可点击“取消复制”，服务端完成当前条目后停止，保留已完成的副本。
确认停止后可继续同一任务，不会重复创建已完成的内容。取消失败会提示，不能视为已停止。
在“我共享的”下，笔记本右侧菜单可直接“取消共享”，确认后仅撤销对该收件人的笔记本及子笔记本共享；
单篇笔记的独立共享不受影响。若仍通过用户分组获得授权，需要修改对应分组共享。

删除笔记本会将笔记本本身放入回收站，保留原 ID、名称与层级。勾选同时删除内容时，子笔记本及
其中笔记一同进入回收站；回收站按笔记本展示，不会拆成散落的笔记。可整本恢复或确认后永久删除。
恢复包含这些笔记本中所有尚未永久删除的笔记；单独恢复子笔记本时，若父级仍在回收站，则恢复到根目录。
整本恢复和永久删除需要联网，并会通过正常同步更新本地缓存。
回收站顶部提供“清空回收站”，再次确认后永久删除当前账号整个回收站中的笔记本和笔记；即使正在查看子笔记本，清空范围仍是整个回收站。清空前先同步待处理修改，失败时保留原列表并提示。
回收站正文只保存在服务端。客户端仅同步笔记本结构、笔记标题及必要的定位信息，不下载回收站正文、图片或附件；确认上传后清理相应本地缓存。查看内容需先恢复，恢复操作在服务端执行，再下载原正文，避免空缓存覆盖原文。未上传的本地修改会保留至上传成功。每级回收站子笔记本均可单独恢复或永久删除。
