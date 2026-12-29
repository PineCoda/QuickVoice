# 二次开发

## 最短修改路径

1. 用空目录解压源码，按[安装说明](Installation.md)核验清单。运行 `sh tests/verify.sh`，记录修改前的结果。
2. 先尝试一个只影响显示的改动。例如修改 `src/Settings.swift` 中「本机引擎」下方的说明。在 `tests/menu.py` 中搜索「本机引擎」，同步更新 `labels` 的预期值。测试从基础版「常用」页读取实际标题和说明，并检查该页没有增强包下载行。
3. 执行 `python3 -B tests/menu.py` 快速复测，再执行下面的全量检查。打开新构建的应用并核对运行位置，防止误测旧副本。保留同名旧版时不要同时运行。
4. 计划独立维护分支时，同步调整 `src/build.sh`、`Product.swift` 中的应用名、安装位置和标识，以及 `CommunityDirectory.swift`、`SenseModel.swift` 中的存储位置，更新对应测试。本项目使用 `org.quickvoice.community`。独立分支请使用自己的唯一标识。

```sh
xcrun swift-format --version
python3 --version
sh tests/verify.sh
sh src/build.sh
```

使用 Xcode 的 Swift 6.2 或更新工具链，建议使用 Python 3.9 或更新版本。构建脚本的 `-swift-version 6` 指 Swift 语言模式。测试只用 Python 标准库及系统框架，需要可用的 macOS 桌面会话。构建脚本自动编入 `src/*.swift`，跳过单独生成图标的 `make_icon.swift`。增强助手只编译 `src/Sense/*.swift`。新增主程序文件后检查 `tests/fixtures.py` 和各专项脚本的显式文件列表。

## 一句话怎样成为文字

| 阶段 | 文件（相对于 src） | 修改时保留的行为 |
| --- | --- | --- |
| 入口和交互 | main、AppDelegate、AppMenu、Settings、SettingsLayout | 设置变化后刷新当前页面，保持选中项 |
| 键盘 | Keyboard、KeyboardMode、OptionTap、LiveMicrophone | 单击与按住分开，检测时不开麦，Esc 取消 |
| 遥控器 | MiRemoteATVV、RemoteStream、ADPCMDecoder | 排空末尾音频，两个输入源互斥 |
| 轮次和取消 | TurnState、TurnProcessing、SessionPrivacy | 新轮次、锁屏和取消后禁止旧回调提交 |
| 路由 | RecognitionRoute、VoiceInput、Recognition | 仅本机或已离线时不启用联网扩展 |
| 识别 | SpeechPass、LiveSpeech、SenseWorker、Transcriber | 苹果听写可流式处理，增强助手按需运行，联网失败依规则回退 |
| 输入兼容 | DesktopInput、SessionPrivacy、Study、TurnState | 仅在前台匹配时异步检查。保持应用标识、路径、进程和前台复核，禁止从兼容模块发送粘贴。回归见 tests/DesktopInputFixture.swift、tests/focus.py 和 tests/learning_flow.py |
| 交付与学习 | PasteHelper、RecentTranscripts、Study、Correction、Vocabulary | 核对焦点后粘贴，手写规则优先，短期暂存和长期学习分开 |

## 加一个可撤销的转写扩展

以下代码只用固定文本验证接线，不发送数据。把第一段存为 `src/DemoRecognizer.swift`。

```swift
import Foundation

struct DemoRecognizer: WAVRecognizer {
    func recognize(wav: Data, hints: [String]) async throws -> String {
        try Task.checkCancellation()
        guard wav.starts(with: Data("RIFF".utf8)) else { throw CocoaError(.fileReadCorruptFile) }
        return "扩展已接入"
    }
}
```

将 `src/Recognition.swift` 中 `RecognitionExtensions.registered` 的空字典定义替换为以下内容。

```swift
static let registered: [InputSource: ExtensionService] = [
    .keyboard: ExtensionService(name: "演示", make: { DemoRecognizer() })
]
```

在 `tests/fixtures.py` 的 `REQUEST_FILES` 里把 `DemoRecognizer` 加到 `Recognition` 后面，确保相关测试也能找到新类型。测试中针对空注册表的预期也要跟随分支目标更新。正式合并前移除演示并恢复空注册表。

重新构建后，只有切到联网模式且在「高级」明确启用键盘演示服务，该来源才会使用扩展。开关只在本次启动有效。遥控器使用独立的 `.remote` 项。扩展只接收完整的 16 kHz 单声道 WAV 和可选公开词提示。实现应响应取消，限制请求时间，不记录输入或返回内容。不要在扩展里自行粘贴、读词库或触发下一轮录音。

**增加本机引擎**应走另一条路径。在 `RecognitionRoute.swift` 中定义可用性、缺失和回退条件，在 `ModelMenu.swift` 和 `Settings.swift` 显示状态，复用现有轮次取消逻辑。为本机路由新增零联网断言。不要将联网扩展开关用作离线模型入口。

## 提交改动前

项目代码和文档使用 [MIT 许可证](../LICENSE)。构建脚本将许可全文复制到应用的 `Contents/Resources/LICENSE`。另行打包时请保留版权和许可声明。引入外部代码、模型或素材时，记录来源、版本和原始许可，保留需要随附的声明。

使用虚构的短句、临时目录和模拟密钥编写测试。提交前逐项查看文件列表和差异，避免加入真实录音、配置、日志、词库、证书或个人路径。检查提交作者和邮箱的公开范围。详见[隐私说明](../SECURITY.md)。

## 回归与排错

- `sh tests/verify.sh` 先检查必需文件和 Swift 格式，再跑 16 组测试。`PASS all 16 required suites` 表示本版基线通过。只对改过的 Swift 文件执行 `xcrun swift-format format -i --configuration .swift-format 文件路径`。
- `tests/run.py`、`tests/routes.py` 和 `tests/model.py` 使用模拟服务，覆盖请求内容、弱网、迟到响应、下载校验和取消。保留词库哨兵、错误服务名零请求及离线零请求断言。
- `tests/config_storage.py`、`tests/storage_overlap.py`、`tests/vocabulary.py` 使用临时目录，覆盖权限、并发和链接拒绝。测试替换了部分生产依赖，仍需实际编译应用。
- `tests/focus.py` 用内存属性驱动真实焦点检查，覆盖搜索框、单选区、控件繁忙、字数暂缺、换框和密码框。不锁定尚未通过编辑检查的外壳。普通路径在录音开始的 300 毫秒内按 20、40、80、100 毫秒间隔尝试，支持的浏览器与编辑器在兼容开启时可并行补查至 3 秒，录音结束后不再开始下一次尝试。在未锁定文本控件的情况下，外壳变为可编辑控件后仍须通过安全检查。
- `tests/recovery.py` 检查每个剪贴板条目的保护标志和写入代次。恢复剪贴板时一并恢复本进程的写入归属。测试使用进程内替身。菜单测试模拟安全输入、默认设备变化和拔出，实际 Core Audio 监听及系统安全输入状态须另做真机检查。
- 附加的[原生引擎测试](SenseVoice.md)使用系统生成的语音。真机麦克风、蓝牙、锁屏、实际粘贴和真实服务需分别验收。验证速度时用相同机器和语料，分开记录首次运行与热运行、松键至出字和识别耗时。

### 整理结果的验收

`PolishGuard.swift` 将口述正文和整理指令分隔。按顺序核对数字、英文和否定标记，非标点字符长度比限制为 0.55–1.45。明确改口只在比较时扣除放弃的分句。支持“不对”“算了，还是”、中文时间及有限的重复口头短语。否定比较绑定所在分句的后续内容。保留英文大小写并在移除普通标点前核对技术字符串。单凭同音不能替换汉字，仅在明确的将来时间与动作搭配中允许「在」改为「再」。不确定时保留识别结果，可能拒绝同义改写。此检查不保证语义完全一致。优先用 `tests/PolishFixture.swift` 和 `tests/cases.swift` 回归，再检查本机清理、学习保护与模型镜像测试。

## 2.5.6 按需安装

- 轻量版由 `src/build.sh --lite` 构建。助手在编译时链接构建目录的库，运行时使用相对路径。应用只携带助手、词表、语音活动检测资源及许可。构建依赖和运行时下载相互独立。
- `SensePack` 协调安装。`ModelTransfer` 约束下载源、大小和重定向。`SenseRuntime` 在独立目录校验压缩包及两个库，再验证助手副本并测试加载。只有模型与运行库都可用时才启用增强识别。安装中断可复用已校验组件，不会在录音时自动下载。
- 主程序不链接这两份库。应用启动时若已安装资源，在后台准备运行库校验缓存。实际启动助手前复核文件身份，未变时复用哈希结果。分支修改存储位置时也要调整 SenseRuntime.swift。
- 新增 `tests/pack.py`，默认不访问外网或真实设备。完整离线安装、模拟下载与合成语音用例见 [SenseVoice](SenseVoice.md)。

## 2.5.5 停录和输入

- LiveMicrophone 以接收成功的非空包数决定 stop() 返回值。关闭后在串行回调队列封口，记录停止和释放状态及完整性标记。LocalSession 积压时结束输入并消费已排队的包。设备提前中断只冻结已录部分，保留用户主动结束和取消入口。
- 网页或桌面应用没有及时提供焦点、窗口或控件类型时，仍可尝试一次 ⌘V。前提是前台应用未切换、没有检测到换窗或其他用户操作，且通过剪贴板和安全检查。明确的密码框、受保护内容、只读或禁用控件及普通按钮会阻止投递。系统终端仍单独检查目标和单行限制。已知选区冲突、应用切走再切回或可观察的窗口变化也会阻止发送。WindowWatch 只观察聚焦窗口变更，系统不支持通知时比较前后窗口。未确认路径跳过反馈和学习。下述输入框身份和选区要求针对确认路径。

## 2.5.4 润色与复制

- 仅对另发对话请求的润色阶段按原始字符数 n 计算。上限为 max(512, 128 + 2n) 个 token，n 大于 1984 时不再请求。基础时限加 max(0, n − 128) × 5 毫秒，最多 15 秒。时限增长会增加长文最坏等待时间，不改变语音识别请求预算。输出不完整仍退回。采用、退回、超时互斥，取消、过期和未请求不计。
- 仅在未发送粘贴时另查自动复制资格。新焦点只用于检查安全属性，不能接收自动粘贴。模拟测试从实际方法提取剪贴板和保护逻辑，多次核对剪贴板代次。已发指令但未观察到响应时，不再复制或重发。

## 输入与收尾

- AppMenu 读取当前应用的麦克风与辅助功能状态，单独列出曾用过且被拒绝的蓝牙。MenuBar 的检查窗口先显示状态，只在明确选择后处理一项。授权后首次打开菜单时若正忙，监听刷新延至下次安全、空闲的菜单更新。检查不启动录音、识别或蓝牙扫描。
- Study 可再跟随一层明确的焦点引用。中间容器也须已聚焦、同窗、同进程且未受保护。已定位原框但选区等尚在补查时，如果应用和窗口暂时都不提供焦点引用，只允许原对象在再次通过校验后继续原有的有限补查。再次获得明确焦点引用后才可恢复。没有原控件身份时不接管后来的焦点。停录不新增重试等待。
- Firefox、VS Code 等可能已写入但未反馈选区变化。此时菜单引导用户看输入框，诊断仍记未确认，不读正文、不重发。Spotlight 当前台进程不一致时仍拒绝。

- Safari 只在前台做只读准备，不调用浏览器组的属性写入。对照 [WebKit 的属性处理](https://github.com/WebKit/WebKit/blob/main/Source/WebCore/accessibility/mac/WebAccessibilityObjectWrapperMac.mm#L2678-L2696)，可设置选中文字和可设置值是两个判断。Safari 还须确认 AXValue 可设置。可在有图形会话的 Mac 上另跑 `python3 -B tests/webkit.py`，只检查临时进程自己的离屏空表单。它复用编辑能力、选区与字数判断，跳过前台窗口和投递流程，不能代替 Safari 冷启动验收。
- 应用只返回容器时也检查原窗口及其容器的明确焦点引用。已有同进程的明确输入框引用，但聚焦或所属窗口属性暂缺时，记录该引用与可取得的选区、字数。只在当前录音期限内核对同一引用。未获得原控件、明确失焦、窗口不符或仅命中未确认焦点的控件时拒绝接管。送出前再次核对。
- 系统终端的单独规则在 `InputPolicy` 内匹配。只对聚焦的原生文本区允许缓冲区不可直接写入，仍须有可设置的选区、单一空选区及总字数。多行及控制字符禁止自动投递和自动复制。即使已启用学习，终端也跳过纠错采样。诊断只区分焦点、编辑能力、选区或字数等阶段，不保存应用或内容。未观察到光标变化时只更新菜单，不再次弹窗或重贴。

- 浏览器在切到前台时提前请求控件信息。[Chromium 的实现](https://github.com/chromium/chromium/blob/main/chrome/browser/chrome_browser_application_mac.mm#L306-L355)对 AXEnhancedUserInterface 使用延迟处理，重复设置会重新计时。[Firefox 的实现](https://github.com/mozilla-firefox/firefox/blob/main/accessible/mac/Platform.mm#L403-L412)也识别该属性。编辑器组使用 [Electron 的进程级接口](https://www.electronjs.org/docs/latest/tutorial/accessibility/)。新组用应用标识、PID 和启动时间抑制重复写入。只有写入失败且未回读到成功时，才允许在至少 3 秒后下次准备时重试一次。各发行版本实际暴露的控件需分开验收。
- 在写入标志前读取应用 AXRole，利用 [Chromium](https://github.com/chromium/chromium/blob/main/chrome/browser/chrome_browser_application_mac.mm#L360-L375) 和 [Electron](https://github.com/electron/electron/blob/main/shell/browser/mac/electron_application.mm#L217-L268) 对角色查询的处理，提前请求基础控件信息。立即回读未开启不等于最终失败。不要对所有应用批量写属性。
- Study 首选应用直接焦点与明确的聚焦子控件。应用焦点不可用时可查询窗口焦点。不使用鼠标命中作为焦点依据。不能仅靠 PID、无按键或坐标猜测目标。每次请求限制 80 毫秒，轮询期限并非整轮同步查询的硬超时。普通控件明确禁用、不可编辑或只读时拒绝粘贴。AXValue 不可设置时，严格检查还会看 AXSelectedText 的替换能力。单独的可设置性不足不会阻止通用检查，Safari 保留独立判断。可查询选中文字的替换能力，不读取选中文字。仍须有可靠的选区和总字数。单数与复数选区同时存在时必须一致，拒绝多个光标。切走再切回、最后复核期间出现键鼠事件时拒绝投递。粘贴后约 100 毫秒异步检查一次，未确认再等 260 毫秒复核。用 UTF-16 计算替换选区后的字数和光标，旧轮次不可更新当前反馈。
- RemoteStream 的本机路径维持 60 毫秒。联网路径在原窗口内收到包后，截止时间取原截止时间与最近一次收包后 48 毫秒中的较晚者，最多到松键后 180 毫秒，不含截止时刻。松键时用首个数据包至松键的时长减去全部已解码帧时长（16 kHz）。差值至少 32 毫秒时把初始窗口从 60 扩至 120 毫秒，可接住 60 至不足 120 毫秒的首个尾包。无积压信号时第 60 毫秒起仍会漏掉孤立的首个尾包。此判断是启发式，发生传输间断也可能多等 60 毫秒。连续尾包总计最多比基础窗口增加 120 毫秒。定时器调度和系统负载可能使实际耗时波动。
- 遥控器 WAV 保留所有非零采样，末尾静音不足 240 毫秒时在内存补零。相比原 120 毫秒最多增加 3840 字节，无需等待静音。兼容 OpenAI 的联网路径在另行整理遥控器文本时，若规范化结果仅保留原句的严格前缀则回退原文。已经缺失的音频或识别结果无法由此恢复。键盘采集、识别模型和请求次数不变。

## 2.5.18 通用投递

`Study.swift` 的严格路径仍要求确认原编辑框。普通应用在辅助功能信息缺失时允许交由最终检查判断，终端保留原目标要求。所有可见分支都要检查。已知窗口仍用于排除归属冲突，禁止鼠标命中推断。搜索按钮仅在明确指向同进程、聚焦且可编辑的子框时例外，已有基线时须与原子框一致。

`TurnProcessing.swift` 统一核对轮次、前台进程、交互、受保护状态与剪贴板代次。未确认路径只发一次，不学习。运行 `python3 -B tests/focus.py` 检查浏览器及普通桌面路径。旧版六个缺失信息用例仍不得锁定目标，但在没有反证时允许一次未确认发送。分别测试可读与不可读窗口，并叠加换窗、用户操作和密码框等反例。实际上屏请在隔离空白框核对。

## 2.5.19 定向粘贴

粘贴前仍核对原进程、焦点、交互、安全输入及剪贴板代次。用独立事件源构造一对 ⌘V 按下与松开事件，通过 postToPid 投递到同一个已核验的进程。进程标识无效时不发；不向全局事件流重发，不在无回执时补发。不会等待网页或读取编辑器正文。进程标识不能区分同一窗口内的网页控件，保留原有焦点检查。

tests/recovery.py 在内存中捕获事件，检查目标、按键、修饰符、次数和安全拦截。该测试无法证明网页收到事件。

## 2.5.20 首次设置

在构造 AppDelegate 前检查向导标记、旧版偏好和社区目录内配置或词库的存在性，避免默认值迁移误判。版本查询与安装盘提示先返回。向导复用权限入口和既有的异步听写资源检查，不轮询，不触发下载或录音。所有使用痕迹同时被移除时按首次运行处理。tests/menu.py 使用内存偏好及模拟设备验证，附加 --setup-preview 可在空目录生成向导预览。

在源码根目录把构建输出的应用路径作为参数传给 `sh tools/make-dmg.sh "$APP"`。脚本保留已有签名，在该应用旁生成只读安装镜像和专用暂存目录，不更改已安装应用。

## 2.5.22 口述整理

识别器先交付原始结果。联网请求的触发条件、超时和模型结果验收沿用旧版。成功的润色结果和本机回退结果都在定稿时经 `LocalCleanup.apply` 处理，然后再做一次词库替换。对照模型输出仍使用独立的窄规则，以免新整理能力放宽验收。

在 `SpeechEdits.swift` 维护口吃、重复和停顿规则，`SpokenCorrection.swift` 负责成对的改口。改动时同时补正例和应保留的反例。`tests/spoken.txt` 的保护项写两列（分类、原句），其余写三列（分类、原句、预期结果），以竖线分隔。运行 `sh tests/verify.sh` 会覆盖所有模式、原句回调、词库、超时回退和请求次数。离线样本只包含公开的示例句。
