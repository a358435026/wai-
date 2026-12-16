# VoiceLab 模块测试工程

这是世界自由对话（World Freetalk）音色/外放验收任务用的**独立语音测试模块**。它不是 World Freetalk 宿主源码，不会生成或修改 World Freetalk 的 IPA。所有结果都应按“模块测试”解读，不能替代宿主实机、外部麦克风或真实云端权限验证。

## 当前状态（2026-12-16）

- Swift 模块、离线 CLI、离线回归脚本、TTS 2.0/3.0 测试客户端和三个 GitHub Actions 工作流已经推送在分支 `codex/voice-acceptance`。
- **离线 GitHub Actions 已成功运行**：[run 49770118014](https://github.com/a358435026/wai-/actions/runs/49770118014)，代码提交 `809649c3fcaef8b5fc368a3dd02e982303649b51`。12 个 Swift 测试、3 个 Python loopback mock 测试通过，iOS framework 编译通过；19 个离线回归场景完成，最大 DSP P95 **0.348342 ms**。详见 [RESULTS.md](RESULTS.md)。
- **系统语音参考部分运行**：[run 49793781738](https://github.com/a358435026/wai-/actions/runs/49793781738)，提交 `7f6ba8d`。macOS runner 只有 `Tingting`（zh_CN）和 `Samantha`（en_US）并成功渲染；`ur_PK`/`ar_SA` 没有 locale voice，明确记为 `not_run_missing_locale_voice`。这是 macOS 系统语音参考，不是 iPhone App local 路径捕获。
- **Swift 模块由 macOS Actions 编译验证**；本机是 Windows，没有 Swift/Xcode。
- **独立豆包 TTS 尚未在线验证**：GitHub Actions Secrets 中没有 TTS Key；`not_run_missing_credentials` 是当前预期状态。云端分支已用无凭据方式验证过，见 [RESULTS.md](RESULTS.md)。
- **World Freetalk 实际播放路径尚未取得**：宿主没有源码；设备侧应用数据访问受 System/TrollStore 安装形态限制；还需要运行时日志或诊断包。宿主侧本地测试包不在此模块仓库中。
- **真机本机音色、完整盲听样本和外部扬声器录音尚未取得**；目前只有 macOS 版 zh/en 系统参考和本地 server TTS 样本，约 1 米的外部麦克风也没有。
- 因此本工程目前没有任何“已达到豆包效果”或真实扬声器测量结论；推荐音色需要实际试听确认。

## 模块内容

```
VoiceLab/
  Package.swift
  project.yml                       iOS simulator compile target
  Sources/VoiceLabCore/
    AudioOutputRoute.swift          输出路由策略
    Biquad.swift                    二阶滤波器和 6 段语音均衡
    SpeechEnhancer.swift            单次压缩/限幅 + 路由门控
    AVAudioSessionRouteMonitor.swift iOS 只读路由观察器
  Sources/VoiceLabCLI/
    main.swift                      WAV 处理/时序报告 CLI
    WAV.swift                       PCM16 WAV 读写
  Tests/VoiceLabCoreTests/          Swift 单元测试
  Tools/
    voicelab_tts/protocol.py        TTS 2.0 二进制帧
    voicelab_tts/tts2.py            TTS 2.0 测试客户端
    voicelab_tts/tts3.py            TTS 3.0 JSON 测试客户端
    voicelab_tts/audio.py           WAV 写出
    run_cloud_probe.py              受预算限制的真实云端探针
    measure_audio.py                响度/真峰值测量
    offline_regression.py           多种场景的离线回归
    test_tts_clients.py             本地 loopback mock 测试
  Fixtures/test_sentences.json      公开合成测试句
  Docs/host_trace_schema.md         宿主运行时逐句追踪字段（待宿主/诊断包生成）
  RESULTS.md                        已运行的模块/CI 证据与未验证项
```

## 清晰度/外放模块

`SpeechEnhancer` 处理交错 Int16 PCM：

- 六段 biquad：80 Hz 高通、250 Hz -2 dB 低架、650 Hz -1 dB、1500 Hz +2 dB、3000 Hz +3 dB、5000 Hz +1 dB。
- 峰值包络压缩：-20 dBFS 阈值、3:1、6 dB 软拐点。
- 固定补偿后进入软限幅器，输出上限 0.55 FS。
- 以上链只运行一次；没有二次压缩/限幅。
- 只有 `builtInSpeaker` 且当前输出集合中没有其他端口时才输出湿声。耳机、蓝牙、内置听筒、AirPlay、USB、未知或空路由均输出未处理 PCM。
- 路由切换：切到非扬声器时用约 5 ms 干燥交叉渐变撤掉湿声；回到扬声器时用约 30 ms 渐变。`setRoute` 和 `processInPlace` 需要在同一串行渲染路径上调用。
- 不修改 AVAudioSession 的 category/mode/options，不修改系统音量，不接管麦克风；`AVAudioSessionRouteMonitor` 只读取路由并监听官方路由变化通知。
- 两种已有试验预设保留名称：`clarity`（11 dB 补偿）和 `strong`（14 dB 补偿）。

这些是**模块参数和单元测试对象**，不是宿主集成结论。真实 AEC、录音/播放互压、系统音量、扬声器爆音/齿音/啸叫仍需真机测量。

## 离线回归

`Tools/offline_regression.py` 用固定种子的**合成语音样信号**（不是真人录音）覆盖：

- 16 / 24 / 44.1 / 48 kHz，单声道/双声道；
- 分包帧长 64 / 160 / 512 / 1024 / 2048；
- 连续十句；
- 快速交替说话人（不同基频/电平）；
- 以静音段模拟断网/恢复；
- 静音输入；
- 重复 PCM/事件片段；
- 扬声器/耳机/蓝牙路由切换；
- `clarity` / `strong` 两个模块预设。

每次运行保存输入和送播放器前的输出 WAV（PCM16）、CLI 时序 JSON，并用 ffmpeg 的 `ebur128=peak=true` 记录积分响度与真峰值。`measurements.csv` 包含响度、真峰值、采样峰值、RMS、SHA256。P95 DSP 时间来自 CLI 的每个分包处理计时。

限制：这些输入是合成信号，不是语音识别/自然度测试；不能证明实际扬声器外放、AEC、延迟或宿主路径。

## TTS 2.0 / 3.0 测试客户端

### TTS 2.0

- 端点：`wss://openspeech.bytedance.com/api/v3/tts/bidirection`
- 请求头：`X-Api-Key`、`X-Api-Resource-Id: seed-tts-2.0`、`X-Api-Connect-Id`。
- 二进制帧：按官方 TTS 2.0 双向流式协议；事件包括 StartConnection/StartSession/TaskRequest/FinishSession。
- 默认候选音色：`zh_female_vv_uranus_bigtts`、`zh_female_gaolengyujie_uranus_bigtts`。
- 公开文档的 TTS 2.0 `explicit_language` 列表**不包含乌尔都语**；探针会把 Urdu 标记为“文档未支持、未调用”，TTS 3.0 才实测 Urdu。阿拉伯语使用 `ar`。

### TTS 3.0

- 端点：`wss://voice.cn-beijing.volces.com/api/v3/text-to-speech/{voice_id}/streaming-input`
- 默认模型：`doubao-seed-tts-3.0`。
- JSON 事件：`init` → `ready` → `text`/`flush`/`close` → `audio`/`final`。
- 默认跨语种候选音色：`multi_female_tuanzi_v3_uranus_bigtts`、`multi_male_taocheng_v3_uranus_bigtts`。
- 官方 TTS 3.0 语种列表包含 `ur` 与 `ar`，但**账号权限、模型和音色授权必须用真实 Key 验证**。本模块尚未验证。
- 本轮固定测试句只覆盖中、乌尔都、阿拉伯、英语；任务书要求的葡萄牙语/西班牙语/俄语阶段还没有固定测试文本，因此当前未测，不能宣称支持。
- 同传（AST）Key 从未被当作独立 TTS 凭据使用。

### 云端测试凭据与预算

手动工作流只读取 GitHub Actions Secrets：

- `VOLC_TTS3_API_KEY`（TTS 3.0 专用测试 Key）
- `VOLC_TTS2_API_KEY`（TTS 2.0 专用测试 Key）
- `VOLC_TTS_API_KEY`（兼容回退，仅在对应产品 Key 未设置时使用）

不要在对话、提交或日志中粘贴 Key。脚本不会打印 Key，也不会把 Key 写入报告。

预算硬上限：单次工作流最多 20 次合成、最多 2,000 字符；工作流默认 8 次、600 字符。每次调用只发送 `Fixtures/test_sentences.json` 中的公开测试句。云端结果只包含候选音色，不含宿主原音色；无原声、无真机录音。

## 运行方式

在本机 macOS 或 GitHub Actions 中：

```bash
cd VoiceLab
swift test
swift build -c release
python3 -m venv "$TMPDIR/voicelab-venv"
"$TMPDIR/voicelab-venv/bin/python" -m pip install "websockets>=13,<16" "imageio-ffmpeg>=0.4"
"$TMPDIR/voicelab-venv/bin/python" -m unittest discover -s Tools -p 'test_*.py' -v
"$TMPDIR/voicelab-venv/bin/python" Tools/offline_regression.py \
  --cli .build/release/VoiceLabCLI --out artifacts/offline
```

`Tools/offline_regression.py` 需要带 `ebur128` 的 ffmpeg。可以使用系统 ffmpeg，或安装随 wheel 携带静态 ffmpeg 的 `imageio-ffmpeg`（工作流采用后者，避免每次 Homebrew 编译 ffmpeg）。

## GitHub Actions

- `.github/workflows/voice-lab.yml`：每次 push/PR 运行 Swift 模块测试、iOS 模拟器 framework 编译（验证 `AVAudioSessionRouteMonitor` 的 iOS 分支）、loopback TTS 协议 mock、离线音频回归并上传 WAV/JSON。无任何 Secrets。
- `.github/workflows/voice-cloud.yml`：优先使用手动 `workflow_dispatch`，使用 GitHub Secrets，受调用/字符预算限制，上传候选 WAV、报告和测量表。缺少凭据时脚本写明 `not_run_missing_credentials` 且不发起网络请求。GitHub 只在默认分支枚举 `workflow_dispatch` 工作流；在隔离分支合并前，仓库写入者可以显式创建并推送 `voice-cloud-test-*` 标签来触发同一条受信任、受预算限制的流程，合并到 main 后仍优先使用 `workflow_dispatch`。
- `.github/workflows/system-voice-reference.yml`：在 macOS runner 上用系统 `say` 渲染固定测试文本的中/英/乌/阿参考；实际 runner 只有 zh/en 声音，乌/阿明确标记未运行。它只提供同引擎参考，不替代 iPhone 本机捕获。
- 现有 `.github/workflows/ios.yml` 不变，继续在同一分支上做 iOS 归档构建、模拟器 UI 测试。它覆盖“macOS runner 编译 iOS 工程、跑模拟器”的要求。`VoiceLab` 的 framework 构建是模块编译检查，并不会冒充宿主或独立 App 的模拟器 UI 测试。
- 仓库是公开的；本模块不提交 IPA、World Freetalk 原始录音、私人对话、Key 或签名材料。

## 尚未完成 / 需要的外部条件

1. GitHub 登录/分支写入权限；本机 `gh` 未登录，Actions 无法运行。
2. 独立 TTS 的测试凭据、账号权限、预算上限；TTS 3.0 尤其需要实测 Urdu/Arabic。
3. World Freetalk 运行时路径：每句编号、实际引擎/音色、流/文件、播放器、采样率/声道、音频会话类别/模式、输出设备、系统音量、完成状态。宿主无源码，仍需诊断日志/运行时数据。
4. 原音色无损样本、盲听样本、1 米外接麦克风、真机 AEC/系统音量/路由测试。
5. 将模块改动接入宿主并验证回退；当前没有任何新 IPA。

## 线索

- 任务书与预检报告保存在执行机桌面的本地文件中，不随仓库提交。
- 官方 TTS 2.0 文档： <https://docs.volcengine.com/docs/doubao-voice/bidirectional-streaming-text-to-speech-websocket?lang=zh>
- 官方 TTS 3.0 文档： <https://docs.volcengine.com/docs/doubao-voice/seed-tts-3-0-websocket?lang=zh>
- 官方 TTS 3.0 语种列表： <https://docs.volcengine.com/docs/doubao-voice/seed-tts-3-0-language-support?lang=zh>
