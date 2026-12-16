# VoiceLab evidence snapshot — 2026-12-16

This is module/CI evidence only. It is not World Freetalk host evidence, not a real iPhone speaker recording, and not the final acceptance.

## GitHub Actions evidence

### Offline module workflow — success

- Workflow: [VoiceLab offline module regression](https://github.com/a358435026/wai-/actions/runs/49770118014)
- Code commit: [809649c3fcaef8b5fc368a3dd02e982303649b51](https://github.com/a358435026/wai-/commit/809649c3fcaef8b5fc368a3dd02e982303649b51)
- Artifact: `voicelab-offline` (WAV inputs/outputs, CLI timing reports, `measurements.csv`, `offline_report.json`)
- Passing steps:
  - Swift package tests: **12 tests, 0 failures** (3 route-policy tests, 9 enhancer tests).
  - iOS simulator compile of the VoiceLab framework, including `AVAudioSessionRouteMonitor`: **passed**.
  - Python loopback TTS 2.0/3.0 protocol tests: **3 tests passed**.
  - `imageio-ffmpeg` binary verified to include `ebur128`; no Homebrew ffmpeg compilation.
  - Offline regression: **19 runs**, max per-block DSP P95 **0.348342 ms**.
- The run used only deterministic synthetic speech-like signals and public test text. It did not call any real TTS API.

### Cloud workflow — not run (no credentials)

- Deliberate credential-gating validation via explicit tag `voice-cloud-test-20261216-01`:
  [run 49768433680](https://github.com/a358435026/wai-/actions/runs/49768433680)
- Result: probe step reports `not_run_missing_credentials`; **no network request was made**.
- Artifact `voicelab-cloud-tts3` contains `cloud_probe.json` with `calls: []`.
- This was a branch-only manual-style tag trigger because GitHub enumerates `workflow_dispatch` workflows from the default branch. After merge to `main`, the workflow also supports normal manual `workflow_dispatch`.
- TTS credentials are not configured; no online TTS result exists yet.

### System voice reference workflow — partial

- Workflow: [System voice reference](https://github.com/a358435026/wai-/actions/runs/49793781738)
- Commit: `7f6ba8d`
- Artifact: `system-voice-reference` (ID 16997346768; upload digest `59e7fbc76529041ed26e0aedddf37d2057c6b6c2e8a2dd2ca92f8295249c3ae4`)
- Rendered on macOS runner:
  - zh_CN `Tingting`: task Chinese sentence, 16 kHz mono, 7.9051 s, -18.3 LUFS / -3.3 dBFS sample peak.
  - en_US `Samantha`: task English sentence, 16 kHz mono, 1.2884 s, -14.7 LUFS / -3.6 dBFS sample peak.
  - ur_PK and ar_SA: **not run**, `not_run_missing_locale_voice`; no audio generated.
- This is a macOS `say` reference for same Apple TTS engine family. It is **not** the iPhone's actual local path and cannot identify the host's actual voice. The 2:52 host recording segments are not these test texts.
- Not used as a substitute for a real host capture or external microphone measurement.

## Offline module measurements

Selected measurements from the successful run (all inputs are synthetic speech-like PCM, 16 kHz or 48 kHz):

| Signal | Integrated loudness | True peak |
|---|---:|---:|
| 16 kHz mono input, ten sentences | -26.0 LUFS | -13.5 dBFS |
| 16 kHz mono, clarity output | -17.2 LUFS | -4.6 dBFS |
| 16 kHz mono, strong output | -15.2 LUFS | -4.4 dBFS |
| 48 kHz stereo, clarity output | -14.3 LUFS | -4.7 dBFS |
| 48 kHz stereo, route-switch output | -16.0 LUFS | -5.6 dBFS |
| 16 kHz silence input/output | -70.0 LUFS | empty / -inf |

No sampled output exceeded PCM16 range; the limiter ceiling is 0.55 FS. The 16 kHz clarity output was 8.8 LUFS above the synthetic input in this test; this is a module-level synthetic-signal result, not an iPhone measurement and not a claim about perceived loudness versus Doubao.

### Route-gating check on the generated 48 kHz stereo output

Compared sample-for-sample against the input in the route-switch run:

| Window | Conditions | Different samples |
|---|---|---:|
| 1.0–1.5 s | headphones after 5 ms bypass ramp | 0 / 48,000 |
| 2.6–3.1 s | Bluetooth after 5 ms bypass ramp | 0 / 48,000 |
| 0.1–0.7 s | speaker | 50,957 / 57,600 |
| 1.9–2.2 s | speaker | 23,425 / 28,800 |
| 3.5–4.7 s | speaker | 97,409 / 115,200 |

This supports the route gate's dry behavior on non-speaker routes and wet behavior on the speaker route for this module. It does not validate the World Freetalk host's actual route selection, audio session, AEC, echo, or external microphone.

## Required coverage in the 19-run regression

- 16 / 24 / 44.1 / 48 kHz, mono and stereo.
- Chunk sizes 64 / 160 / 512 / 1024 / 2048.
- Ten-sentence stream, rapid speaker changes, silence, network-loss-like silence gaps, duplicated PCM/event simulation.
- Speaker → headphones → speaker → Bluetooth → speaker route schedule.
- Both `clarity` and `strong` module presets.
- WAV waveform output, CLI processing timing, ffmpeg LUFS/true-peak measurement.

## Still not verified

- World Freetalk per-sentence actual engine/voice, stream/file player, audio-session category/mode, output route, system volume and completion.
- Real independent Volcengine TTS account/model/voice permission; TTS 2.0 Urdu is documented unsupported in the public explicit-language list; TTS 3.0 Urdu/Arabic still need live tests.
- Same-translation original-voice vs candidate blind samples and a recommended default voice.
- Real iPhone external-microphone (about 1 m), AEC, echo, system-volume and first-audio-to-render measurements.
- A new switchable test IPA or app version.

No claim is made that these results "reach Doubao" or reproduce the host's external speaker behavior.
