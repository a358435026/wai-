# Vela 个人语音网关

这是独立的单用户测试服务。手机保存的是 Vela 访问码，不能填模型 Key、ChatGPT 登录密码或浏览器凭据。语音助手使用 Realtime API，不读取 ChatGPT 的历史、订阅或公司数据库。翻译、助手、外贸顾问、自定义四种角色各开独立会话。

## 零费用自测

Node.js 22+ 和 pnpm。进入 server 后执行：

```powershell
pnpm install --frozen-lockfile --ignore-scripts
node --test
$env:VELA_MODE = 'demo'
$env:VELA_ACCESS_TOKEN = node -p "require('node:crypto').randomBytes(32).toString('hex')"
node gateway.mjs
```

默认仅监听 127.0.0.1:8787。浏览器打开 http://127.0.0.1:8787/health 应显示 ok 和 demo。Ctrl+C 可结束。访问码在启动终端的当前进程环境中，关闭该终端后丢弃。联调时通过受信渠道把临时码转给客户端，切勿把访问码写到源文件、URL 或截图。

- 本机演示：iPhone 不录音，用具体例句及 iOS 声音。首页按钮无需启动服务。
- 网关 demo：手机关闭离线演示，连到受信 HTTPS 入口。调试收音及协议，按音量及停顿返回固定样句和短提示音。测试文字可用“这辆车多少钱？”。无识别、翻译或模型费用。电脑地址 127.0.0.1 仅电脑可用，真机需要自己的 HTTPS 服务域名。
- 网关 openai：仅在具备服务资格、项目权限和预算的测试环境启用。服务端密钥管理器分别注入独立随机 VELA_ACCESS_TOKEN 与项目的 OPENAI_API_KEY，设置 VELA_MODE=openai，重启。客户端填 HTTPS 根地址和 Vela 访问码。请在服务商控制台核对用量及可用额度；本程序的时间与轮次上限不是精确的美元封顶。上游模型和接口见 [Realtime](https://developers.openai.com/api/docs/models/gpt-realtime-2.1) 和 [事件说明](https://developers.openai.com/api/docs/guides/realtime-conversations)。

## 自有测试服务器

服务进程以普通用户启动，绑定回环地址。使用已有 HTTPS 反向代理，同一个域名转发 /health、/session、/live 到本地 8787；允许 WebSocket Upgrade，保留 Authorization，请勿打印凭据或请求体。示例 Caddy 配置（域名换成自己的）：

```
voice.example.com {
    reverse_proxy 127.0.0.1:8787
}
```

初始只运行 demo。先验证 /health、错误码与断开清理，再启用模型。不要把 http://、临时端口或其他应用的地址当作可填写的真机地址。停用服务时关闭进程，撤销访问码及测试项目 Key。重启会清除内存票据和限流计数。多人部署前需要换成逐用户认证与持久额度。

## 协议与边界

POST /session 携带 Authorization: Bearer <访问码>，JSON 包含 role（translator/assistant/trade/custom）、partner（如 ar）、locked（布尔）；只有 custom 接受 instructions，长度 ≤2000 UTF-16 单元。成功返回 30 秒一次性 ticket。再用该票据作为 Bearer 连接 WSS /live。服务端不提供浏览器跨域接口。

收到 ready 后发 16 kHz 单声道 PCM16LE 二进制，80 ms 一包。可发送 JSON text（text 字段 ≤1500 UTF-16 单元）。source/translation 是按 id 累积的文本，audio 携带 id、从 0 起的 seq、base64 的 24 kHz PCM16LE；done 标记该轮完成。客户端 finish 后等待 finished 再排空扬声器队列。遇 error 终止并显示诊断。音频及对话内容不写入本服务日志；在线模式会发送给模型提供商。

单进程默认上限：VELA_CONCURRENCY=1，VELA_SESSION_SECONDS=300（最大 3600），VELA_TURNS=50（最大 1800），VELA_SESSIONS_PER_HOUR=10；空闲 30 秒或连续近静音 60 秒断开。长时间试验需要单独配置时长和轮次上限。网关允许将单次时长设到一小时；[上游会话也有 60 分钟上限](https://developers.openai.com/api/docs/guides/realtime-conversations)，到期不会自动续接。计时包含建连过程，无法保证用户可以足时讲话。1200 轮连续回环用例只测事件顺序和轮次限制，不是 60 分钟实测。语音触发的上游回复各自排队，未确认原文前缓存提前到达的译音。金额与运费句由手机等待完整译文再校验，可能增加延迟。

真实端到端评测需使用外部录音并按 [验收说明](../VELA.md) 比较。

### 断句试验

Vela 随行翻译暂设 VELA_TRANSLATION_PAUSE_MS=220（180–650 毫秒；可回退 380），只影响 openai 模式。其他三种角色继续使用 380 毫秒。该值是传给上游的 server_vad 参数，不是首译延迟。用 python tools/pause_probe.py 指向样本文件夹可在本地比较不同静音长度。该脚本仅按波形能量切分，不是提供商的 VAD，也不测语义、语言或准确率。真人讲话中如短停顿被拆开，可用同一人同一句话比较 220、280 和 380，再选择。参见 [VAD 参数](https://developers.openai.com/api/docs/guides/realtime-vad)。

### 固定输入回放

准备 16 kHz 单声道 PCM16 WAV（不超过 30 秒），例如从随附的中文输入音源使用 ffmpeg -i input.wav -ar 16000 -ac 1 -c:a pcm_s16le sample.wav 转换。在 server 目录运行 `node probe.mjs sample.wav check-01`，使用 80 毫秒分块按原速上传到临时回环地址，退出即关闭服务。返回的是预设文本与测试提示音，不依赖密钥。每次使用新输出目录。

有权使用且已有预算的服务可以配置环境变量 VELA_URL（自有 HTTPS 根地址）、VELA_ACCESS_TOKEN，再**显式**追加 --live 选项，才会把该音源送到真实语音服务，并产生用量。固定锁定中文回复到阿语，外语输入仍应返回中文。timing.json 包含转写、译文、相对上传起点的首包时间及失败标记，turn-N.wav 是按帧拼接的**返回文件**，不经过 iPhone 的方向检查、播放或扬声器。只用非敏感固定音源，测试结果按本地资料处理，不提交仓库。

真实模式每句 done 的 timing 只携带时差，probe 会把它存入本地 timing.json 中的 gatewayOffsets。以服务器收到音频提交事件为 0 毫秒：queueMs 排队到请求模型，sourceMs 原文稳定（提前到达时可为负数），captionMs 首段译文，modelAudioMs 首帧模型音频，forwardedAudioMs 网关转发首帧，completeMs 本句结束。转发减模型首帧可看等待原文校验的时间，模型首帧减排队可看模型响应及上游传输时间。上述值不含提交前的端点检测、回传手机或实际外放；不同设备的时钟不能直接相减。
