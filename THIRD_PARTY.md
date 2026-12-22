# 第三方组件与服务

本仓库提供声笺的应用、设备固件和构建脚本。硬件备份、账户密钥和供应商 SDK 均不随源码提交。

| 用途 | 项目或服务 | 来源与说明 |
| --- | --- | --- |
| 设备 SDK | ESP-IDF 6.0.1 | [Espressif](https://github.com/espressif/esp-idf/tree/v6.0.1) |
| Mac 界面 | SwiftUI、AppKit、AVFoundation、Security、Carbon | 使用系统框架，无需虚拟麦克风驱动 |
| Rust 库 | serialport、Tokio、tokio-tungstenite、reqwest、Serde 等 | 锁定版本见 Cargo.lock，依赖树可运行 `cargo tree --locked` 查看 |
| 音频转写和文字整理 | 火山方舟豆包 Seed | [音频理解](https://docs.volcengine.com/docs/ark/audio-understanding?lang=zh) · [文本生成](https://docs.volcengine.com/docs/ark/text-generation?lang=zh) · [模型列表](https://docs.volcengine.com/docs/ark/model-list?lang=zh) |
| 流式识别与朗读 | 豆包语音 | [实时语音识别](https://docs.volcengine.com/docs/doubao-voice/real-time-speech-recognition?lang=zh) · [单向流式语音合成](https://docs.volcengine.com/docs/doubao-voice/unidirectional-streaming-text-to-speech-http?lang=zh) |

云服务使用自己的账户、密钥与配额。上游有各自的使用条件，分发应用或商用前请核对相关条款。

交互参考了 [SayAll 的公开功能介绍](https://github.com/HD838A/remote-mic-app)。本项目独立实现串口协议、声音处理、云端请求、剪贴板和界面，不包含 SayAll 的代码、图标、安装包或虚拟麦克风驱动。[rust-anything](https://github.com/erkamyaman/rust-anything) 用于参考测试方法。[REA](https://github.com/morluto/rea) 用于本地构建产物检查。二者都无需随应用安装。
