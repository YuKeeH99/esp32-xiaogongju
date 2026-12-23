# 声笺 · ESP32-S3 语音剪贴板

点一下 Mac 上要写字的输入框，按住开发板的 **BOOT** 说话，松开后由豆包转写。开通辅助功能后，文字会自动填入原来的光标位置，并保留一份在剪贴板。声笺不会按回车或点击发送。

![声笺听写台与自动输入选项](docs/desk.png)

## 第一次使用

1. 用 USB 数据线连接已刷入声笺固件的 ESP32-S3。打开「声笺」，左下角应显示「USB 已连接 · 16 kHz」。
2. 在「语音设置」保留默认的「豆包大模型」。在 **火山方舟 · 豆包大模型** 区域填入[方舟 API Key](https://ark.volcengine.com/region:cn-beijing/apiKey)，点「保存密钥」。首次使用建议点「检测可用模型」，确认当前项目可以使用该模型。[方舟接入说明](https://docs.volcengine.com/docs/ark/quick-start?lang=zh)
3. 点「去听写」→「开启自动输入」，在「系统设置」→「隐私与安全性」→「辅助功能」中允许「声笺」。这是[苹果提供的辅助功能授权](https://support.apple.com/zh-cn/guide/mac-help/mh43185/mac)，只对信任的应用开启。仅复制或仅存列表无需授权。
4. 把光标放到聊天框、文档或其他可编辑的文本框，保持声笺在后台。等板子启动后按住 **BOOT**，稍停约 0.1 秒，试说「今天下午三点开会，明天给小李发会议记录」，说完松开。上电或复位时别按住 BOOT，以免进入下载模式。
5. 等输入框出现文字，再决定是否发送。如果只看到「已复制」，可以按 **⌘V** 或在声笺「剪贴板」里找到这条听写。

如果不方便按住板子，可按 **Control + Option + 空格** 开始，再按一次结束。也能用窗口或菜单栏的听写按钮。单次最长 120 秒。关闭窗口后菜单栏仍可用，按 ⌘Q 完全退出。

## 外接触摸按键

使用支持 G11 的新固件，可保留原来的 BOOT 和 Mac 0.3.0 应用。触摸白圈并保持，说完松开，和 BOOT 一样自动转写、按需整理和输入。旧版应用里的「松开 BOOT」也指松开触摸板，两个按键各自独立。

![ESP32-S3 上排与三脚触摸板对照](docs/touch-wiring.svg)

**先拔掉 USB 并断开其他电源**，用三根母对母杜邦线逐根接。这份针序只对应图示 21 针长排的底板。以实物丝印和底板引脚对应关系为准，换了板型或方向请重新核对。蓝色模块白圈在上，三根针朝下，ESP32 的 USB 口在左。

| 蓝色模块 | 开发板 | 上方黄色长排针 |
| --- | --- | --- |
| 左脚 GND | GND | 最右一针 |
| 中脚 VCC | 3V3 | 右起第 2 针，在 EN 和 GND 之间 |
| 右脚 SIG | G11 / GPIO11 | 左起第 3 针，在 G12 和 G10 之间 |

不要接 5V、EN、G0 或麦克风引脚。此处接收 3.3 V 数字电平，GPIO11 设为下拉输入，模块需在松开时输出低电平、触摸时输出高电平。不同 [TTP223 类模块](https://www.tontek.com.tw/product/product2?idx=243&lang=) 的输出极性和自锁模式可以不同，使用前请确认具体模块。选脚参考[乐鑫 ESP32-S3 GPIO 表](https://docs.espressif.com/projects/esp-idf/en/latest/esp32s3/api-reference/peripherals/gpio.html)和[小智面包板音频引脚](https://docs.xiaozhi.me/zh/hardware/breadboard-esp32-s3.html)。

1. 更新[板端应用](#开发板)，然后断电接线。接回同一个 USB 口，头 2 秒别碰白圈。若检测到上电时触摸脚一直为高，本次启动将禁用外接触摸，BOOT 仍可用。
2. 首次建议先完全退出声笺，在 ESP-IDF 环境中执行 `python scripts/touch_check.py --serial "$SERIAL"`。它只监听状态，不向板子发送录音许可，不访问云端。看到就绪后碰住白圈约 1 秒，再松开。通过条件为 G11 低 → 高 → 低。
3. 测试通过且脚本退出后再打开声笺，点进输入框，碰住白圈等「正在听」再开口。松开后检查文字。没有检测到释放时请先断电核对触摸模块是否为自锁型，勿继续试录。

## 选择文字去向

「语音设置」→「听写完成后」可切换三种模式。自动输入针对本次听写的最终文字，选用自定义 Prompt 时会等成稿返回。

| 模式 | 效果 |
| --- | --- |
| 自动输入（默认） | 自动复制，在同一个应用、窗口和输入框内执行一次粘贴。尚未授权时只复制 |
| 仅复制 | 更新 Mac 剪贴板，需要时自行按 ⌘V |
| 仅存列表 | 记录在声笺内，不改动 Mac 剪贴板 |

自动输入前先点入目标框。切换应用、改动可检测的光标位置、已选中文字或未能确认输入框时，声笺只复制。密码框、系统安全输入和部分终端也只复制。用声笺窗口内的「开始听写」时，焦点在声笺，不会回到上一个窗口输入。手动复制和重新整理历史记录也不会自动输入。升级前关闭了自动复制的用户会保留「仅存列表」。

![听写完成后可选择自动输入、仅复制或仅存列表](docs/check.png)

## 选择文字风格

| 模式 | 剪贴板中的文字 | 处理方式 |
| --- | --- | --- |
| 原文（默认） | 保留云端返回的措辞、数字和标点 | 一次转写，不追加润色 |
| 轻整理 | 清理独立的「嗯」「呃」、重复逗号和部分句末标点 | 转写后用简单规则处理，无额外模型请求 |
| 自定义 Prompt | 按你的风格生成可直接粘贴的成稿 | 转写后将这条原文和 Prompt 交给方舟豆包整理，额外发起一次文字请求 |

在「文字风格」选择自然口吻、待办清单、微信消息、开发需求，或写自己的 Prompt。提示词自动保存，选择「自定义 Prompt」后生效。示例可以直接填入下方这段。

> 保留我的说话习惯，去掉口头禅和重复。先写结论，涉及多件事时每件事单独一行。人名、数字、否定词和英文技术名词照原意保留。只输出成稿。

点「用于上一条听写」可以基于同一份原文重新生成，无需重说。切换「成稿 / 原文」即可核对和复制。云端转写也可能识别错字或调整数字与标点，重要内容请核对。

![文字风格与自定义 Prompt](docs/styles.png)

## 需要填哪个 Key

| 目标 | 填写位置 | 请求时机 |
| --- | --- | --- |
| 说完转文字、按 Prompt 整理 | 第一个框，火山方舟 | 默认在松开按键后发送整段语音和热词。只有自定义模式再发送本条文字与 Prompt |
| 边说边出字 | 第二个框，[豆包语音](https://console.volcengine.com/speech/new/setting/apikeys)，听写方式选「豆包实时 ASR」 | 录音时流式发送音频和热词，结束后只复制最终结果。此模式使用自定义 Prompt 仍需要方舟 Key |
| 朗读和试听 | 第二个框，豆包语音，开通语音合成 2.0 | 只有点「朗读」或「试听」时才发送该段文字，声音由 Mac 播放 |

两个服务分别鉴权。首次只保存一个 Key 时使用对应服务，之后可在顶部切换。移除密钥、配额不足或网络异常均不会自动切换到其他服务。保存密钥只写入 Mac 钥匙串，第一次实际请求才会验证权限。模型、音色、热词、Prompt 和开关保存在本机偏好设置中。云端请求可能产生费用，请以自己的火山引擎账户为准。

默认使用支持[音频理解](https://docs.volcengine.com/docs/ark/audio-understanding?lang=zh)的 `doubao-seed-2-2-turbo-261215`。通过「选择模型」可改用 Seed 2.1 Lite、2.0 Lite、2.0 Mini，也可填写支持音频输入与关闭深度思考的[模型 ID](https://docs.volcengine.com/docs/ark/model-list?lang=zh)或方舟接入点 ID。声笺只做转写、文字整理和朗读，不对口述内容进行多轮问答，不执行口述命令。

![首次打开时的语音设置](docs/setup.png)

### 检测当前项目能用的模型

在「火山方舟」卡片下点「检测可用模型」，声笺会提交约 2 秒的系统合成示例「今天下午三点开会」。只有在方舟明确返回当前内置模型未开通、模型不存在或没有访问权时，才会继续尝试其他内置音频模型，最多四个，首次正确转写即停止并记住该模型。手动填入的接入点只检测它本身。检测不会开通模型、读取历史、录制环境声音、提交自定义热词或改动剪贴板。检测可能消耗接口额度。

「豆包语音」区域的「检测实时 ASR」使用同一段合成音频，独立检查语音密钥。它不改变你选择的听写方式。

| [方舟错误码](https://console.volcengine.com/ark/region:cn-beijing/docs/error-codes) | 处理方式 |
| --- | --- |
| ModelNotOpen | 前往[开通管理](https://ark.volcengine.com/region:cn-beijing/openManagement)查看已开通的音频模型，或填写已获授权的接入点 |
| InvalidEndpointOrModel.NotFound | 检查模型 ID、区域及当前[项目密钥](https://ark.volcengine.com/region:cn-beijing/apiKey)的授权范围 |
| InvalidEndpointOrModel.ModelIDAccessDisabled | 账号要求使用自定义接入点，在「模型 ID」填入已授权且支持音频的 ep- 接入点 |
| HTTP 401 | 确认语音与方舟的密钥分别填在对应位置，检查密钥状态 |
| HTTP 429 | 检查速率、模型配额和账户状态，避免连续重复提交 |

## 录音和剪贴板

- 开发板负责采音，USB 直连 Mac。没有蓝牙和 Wi-Fi 配网步骤。Mac 需要能联网访问所选服务。程序不下载或运行本地语音、文字模型。
- 录音结束后应用不留录音文件。取消会停止本次处理，已经上传的部分无法撤回。板端失去有效主机心跳 2.5 秒后停止收音。
- 应用仅保留本次运行的最近 30 条听写，不读取其他应用复制的文字。手动清空或退出后记录消失，系统剪贴板独立保留。
- 录音或等待结果时，如果你又复制了其他内容，声笺只将结果放进列表。整理失败时可手动复制原文，已有的成稿也会保留。
- 自动输入通过 macOS 辅助功能核对焦点和光标。声笺不读取输入框正文，只向原进程发送一次 ⌘V。少数自绘编辑器无法提供光标信息或会拦截粘贴，遇到未确认提示请先看输入框，避免重复粘贴。可以在「语音设置」关闭自动输入或浮动提示。

## 从源码构建

### Mac 应用

目标为 Apple Silicon 与 macOS 14 或更高版本。需要 Xcode Command Line Tools 和支持 Rust 2024 的新版 stable 工具链。开发验证环境使用 Apple M4 和 Rust 1.100.1。

```sh
git clone https://github.com/YuKeeH99/esp32-xiaogongju.git
cd esp32-xiaogongju
scripts/build-mac.sh
scripts/install-mac.sh
```

生成文件位于 `dist/声笺.app`。安装脚本验证签名、保留旧版、安装到 `~/Applications` 并启动。更新前先退出旧版并保存要保留的文字。当前采用本地临时签名，未做 Apple 开发者公证。升级后 macOS 可能要求再次确认声笺对已有钥匙串条目的访问。构建时由 macOS 的 Tingting 系统语音生成诊断样例，需 Python 3 读取标准 WAV。

### 开发板

仅适配已验证的 ESP32-S3、16 MiB Flash、原生 USB Serial/JTAG 与[这份分区表](firmware/partitions.csv)。同为 S3 的其他板型也可能使用不同的引脚、麦克风或启动分区，请先核对硬件。

| 信号 | GPIO |
| --- | --- |
| I²S BCLK | 5 |
| I²S WS / LRCK | 4 |
| I²S DIN | 6，Philips 左声道，24 位有效数据 |
| BOOT | 0，低电平按下 |
| 外接触摸 SIG | 11，3.3 V 数字输入，高电平触摸，可不接 |

先退出声笺和串口监视器。使用已安装的 ESP-IDF 6.0.1 开发环境及其 Python、esptool 5 和 pyserial。在已运行对应 SDK 的 `export.sh` 的终端中执行。

```sh
scripts/build-firmware.sh
python scripts/board.py list
```

已有设备只更新 app0。下方变量需替换成 list 中目标板的完整 USB 序列号。**不要对保有原数据的设备执行整片擦除或直接运行 idf.py flash。**

```sh
SERIAL='替换为目标板的 USB 序列号'
python scripts/board.py install --serial "$SERIAL"
```

安装前脚本核对芯片、Flash 容量和安全配置，备份完整 Flash 到 `~/esp/backups/` 并在板端校验。确认分区与启动槽匹配后，才写入 `0x10000` 的 app0 并回读验证。其他分区不会被主动写入。备份可能包含 Wi-Fi 凭据、账户等私密数据，请不要上传。脚本不支持空白板、已启用安全启动或 Flash 加密的板子。

恢复旧应用需保留原始备份目录中的 `device.json` 与 `current.bin`。恢复时同样会先备份当前板子，且只回写相同设备的 app0。

```sh
python scripts/board.py restore-app --serial "$SERIAL" --backup-dir "$HOME/esp/backups/替换为原备份目录名"
```

## 验证和排查

```sh
cargo fmt --check
cargo clippy --all-targets --all-features --locked -- -D warnings
cargo test --locked
python -m unittest discover -s tests -p 'test_*.py'
mkdir -p .localwork
cc -std=c11 -Wall -Wextra -Werror tests/test_ptt.c -o .localwork/test_ptt && .localwork/test_ptt
scripts/smoke.sh --render
```

最后一项使用隔离的测试剪贴板、模拟焦点和按键、假凭据与回环 HTTP 服务器，不需要真实 Key。板级测试需要退出声笺并连接已刷好固件的设备。运行 `scripts/smoke.sh --hardware` 将播放一段系统合成语音，用实物麦克风收音，检查上传的 WAV 格式、有效音量、模拟云响应和剪贴板。测试不评价豆包真实识别准确率。发布构建不包含回环测试入口。

| 现象 | 处理办法 |
| --- | --- |
| 等待开发板或串口正忙 | 检查数据线、固件和串口占用。多块板同时接入时，确认 `~/Library/Application Support/ShengJian/board.txt` 的设备绑定 |
| 麦克风太轻或听不到开头 | 等板子启动，再按住 BOOT，稍停约 0.1 秒后靠近麦克风说话 |
| 提示鉴权、模型或配额错误 | 确认 Key 与服务对应，核对项目、模型或音色权限。按需更换模型 ID |
| 结果已生成但粘贴的是其他内容 | 在「剪贴板」手动复制该条，并检查听写完成后的模式 |
| 结果只复制、没有自动输入 | 核对「自动输入」及系统辅助功能授权。先点入空白输入框，再按 BOOT，保持光标不动直到出字 |
| 系统已授权但仍显示「开启自动输入」 | 确认辅助功能列表中是当前安装的声笺，保留重要听写后退出重开。临时签名升级后可能需要重新添加授权 |

核心逻辑在 [Rust 源码](src/)，[Mac 界面](macos/)使用 SwiftUI 和 AppKit，[板端固件](firmware/main/mic.c)使用 ESP-IDF C。详见 [USB 与云端协议](docs/协议.md) 和 [第三方组件](THIRD_PARTY.md)。示例图由合成测试内容渲染。
