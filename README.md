# 我的录音笔

鸿蒙原生录音与 AI 纪要 MVP，使用 ArkTS / ArkUI。

## 已有功能

- 手机麦克风录音，保存为 16 kHz 单声道 WAV。
- 通过系统音频选择器导入手机录音，支持 WAV、MP3、AAC、M4A、FLAC、OGG、Opus、AIFF（与 MiniMax asr-1.0 官方清单一致）；导入时校验格式与大小，不支持的格式会说明原因和处理办法。
- 长录音分片转写：WAV 按 PCM、MP3/AAC 按帧边界切成每片不超过 480 秒 / 45MB，逐片转写后按序合并。
- 转写任务队列：任务落盘，状态为排队 / 转写中 / 失败可重试 / 完成，显示分片进度；失败自动退避重试（封顶 3 次），也可手动重试，已完成分片断点续跑不重跑。
- MiniMax `asr-1.0` 语音识别，再调用文本模型提炼笔记。
- 笔记卡片展示标题、一句话结论、观点、待办；转写默认收起。
- 模型地址、模型名称和 API Key 可在应用内配置。

系统录音接入采用用户主动选择导入，不是后台自动同步录音应用的私有数据。

## 构建与运行

1. 使用 DevEco Studio 打开仓库目录。
2. 配置本机 HarmonyOS SDK。当前工程使用 HarmonyOS 6.1.1 / API 24 构建，兼容版本为 API 12；HarmonyOS 7 真机兼容性仍需实际验证。
3. 运行 `ohpm install --all`。
4. 在 Project Structure → Signing Configs 中使用自己的开发者账号生成调试签名。
5. 选择已授权 USB 调试的手机，运行 entry。

命令行构建：

```sh
hvigorw assembleHap --mode module -p product=default -p buildMode=debug --no-daemon
```

仓库不包含开发者证书、签名密码、本机 SDK 路径、录音数据或安装包。首次签名应在自己的电脑上完成。

## 模型配置

默认文本接口：`https://api.minimaxi.com/v1/chat/completions`。
语音识别接口：`https://api.minimaxi.com/v1/speech_to_text`，模型为 `asr-1.0`。
在应用内的“模型配置”填写 API Key 后保存。不要把真实 API Key 写入仓库。

## 当前限制

- 服务端单次语音识别限制以 MiniMax 当前文档为准（时长 500 秒、大小 50MB）。WAV/MP3/AAC 长录音已实现客户端分片；M4A/FLAC/OGG/Opus/AIFF 容器格式暂不能在 ArkTS 层安全分片（鸿蒙音频解码为 C API），超限时导入会拦截并提示转成 MP3/AAC/WAV，原生解码分片为后续工作。
- API Key 当前保存在设备 Preferences；不适合作为生产级密钥托管方案。
- 新 UI 与总结结构已通过编译和本地协议测试；总结质量仍需以真实录音验收。
- 暂无播放、删除、导出、后台录音和多设备同步。
- 原 APK 不包含在仓库里。本项目是独立实现的 MVP，不是官方 ideaShell 客户端。

## 验证

包含 `entry/src/ohosTest` 下的 Hypium 测试。语音上传使用标准 multipart 请求体，文本字段和音频二进制分开编码。

最新本地版本完成 ArkTS 编译、HAP 打包及开发者调试签名。其他设备需重新配置自己的签名。
