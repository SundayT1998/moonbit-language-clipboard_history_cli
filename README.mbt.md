# mtuck — 跨平台剪贴板历史工具

名字取自 **M**oonBit + **tuck**（把东西塞进兜里、收起来）——剪下来的片段随手收好，需要时再拿出来。
`mtuck` 是一个用 [MoonBit](https://www.moonbitlang.com/) 写的**终端剪贴板管理器**：
常驻后台记录你复制过的每一段内容，需要时按编号找回来、搜出来、再写回剪贴板。

- **跨平台**：macOS、Windows、Linux（Wayland / X11）一套代码，原生编译（`native` 后端），单二进制，不需要 Node / JVM 之类的语言运行时。
- **不离开终端**：`list` / `show` / `copy`，配合 shell 别名和管道即可接入任何工作流。
- **默认打码**：识别出的密钥、Token、带口令的连接串会在终端输出与 `--json` 中默认打码；历史文件仍是明文（后续实现加密存储）。

```console
$ mtuck list
  #0  刚刚  ×3  [url]  https://github.com/moonbitlang/moon
  #1  1 分钟前  ×1  [text]  cargo test --workspace
★ #2  15 分钟前  ×1  [secret]  ghp_••••••••
  #3  1 小时前  ×1  [text]  会议纪要：下周一对齐
```

## 安装

需要 [MoonBit CLI](https://www.moonbitlang.com/download/)（国内可用 [镜像](https://www.moonbitlang.cn/download/)）。
macOS / Windows 的剪贴板走系统原生接口，无需额外依赖；Linux 通过外部命令读写剪贴板，需要 `wl-clipboard`（Wayland）或 `xclip` / `xsel`（X11）之一：

```bash
# Debian / Ubuntu
sudo apt install xclip            # Wayland 用 wl-clipboard
# Fedora
sudo dnf install xclip
# Arch
sudo pacman -S xclip
```

从源码构建并安装：

```bash
git clone https://github.com/SundayT1998/moonbit-language-clipboard_history_cli.git
cd moonbit-language-clipboard_history_cli
moon update
moon build --release --target native
install -m 755 _build/native/release/build/cmd/main/main.exe ~/.local/bin/mtuck
```

确认 `~/.local/bin` 在 `PATH` 里，然后 `mtuck version` 验证安装。

### 运行环境与剪贴板后端

剪贴板读写由 `mtuck` 自己实现（`platform/clipboard_backend.c`），不依赖第三方剪贴板包：
Windows 与 macOS 直接调系统 API，Linux 走 `PATH` 里的 `wl-paste` / `xclip` / `xsel`。
各平台的输入来源不同，这决定了哪些命令在哪种环境里能用：

| 平台 | 读取 / 写入 | 变更检测 | 额外依赖 |
| --- | --- | --- | --- |
| macOS | AppKit `NSPasteboard` | `NSPasteboard.changeCount` | 无 |
| Windows | Win32 剪贴板 API | `GetClipboardSequenceNumber` | 无 |
| Linux（Wayland） | `wl-paste` / `wl-copy` | 读文本比对 | `wl-clipboard` |
| Linux（X11） | `xclip` 或 `xsel` | 读文本比对 | `xclip` 或 `xsel` |

剪贴板本身属于图形服务器，所以还需要一个**能连上的** X11（`DISPLAY`）或 Wayland（`WAYLAND_DISPLAY`）会话：

- **有图形服务器**（本地桌面、`Xvfb`、`ssh -X` 转发）：`watch` 与 `copy` 可用。
- **没有图形服务器**（纯 SSH 会话、无 X11 的容器、CI）：`watch` 与 `copy` 会报错退出并提示缺少后端；
  `list` / `show` / `pin` / `unpin` / `rm` / `clear` / `stats` 照常工作——它们只读写纯文本的 `history.tsv`，
  所以在远程机器上照样能查历史、也能被脚本直接消费。

`watch` 与 `copy` 启动前会先探一次后端：没图形会话、装了工具但 `DISPLAY` 连不上、
有会话但一个工具都没装，都会直接给出对应的处理建议并退出，
而不是每隔几百毫秒刷一行「读剪贴板失败」。后端不可用时只影响这两条命令，
`list` / `show` / `pin` / `rm` / `stats` 照常读写 `history.tsv`。

## 快速上手

```bash
mtuck watch          # 终端 1：开始记录（保持运行，Ctrl-C 退出）
# …… 正常复制粘贴 ……

mtuck list           # 终端 2：看看记了什么
mtuck show 0         # 看最新一条的完整内容
mtuck copy 3         # 把第 3 条写回系统剪贴板，然后直接 Ctrl-V
mtuck list -q moon   # 按子串搜索
```

`watch` 期间每记录一条都会立刻落盘并打印一行预览：

```console
监听剪贴板中（每 400ms 检查一次，Ctrl-C 退出）
已有 12 条历史
+ [text] git log --oneline -20
+ [url] https://mooncakes.io/docs/moonbitlang/x
+ [secret] ghp_••••••••  (40 字符)
```

可以把 `watch` 交给系统托管，开机自动运行：见 [docs/autostart.md](docs/autostart.md)。

## 命令

| 命令 | 别名 | 作用 |
| --- | --- | --- |
| `mtuck watch` | | 持续监听剪贴板并写入历史，Ctrl-C 退出 |
| `mtuck list` | `ls` | 列出历史条目（`-n` 限制条数、`-q` 搜索、`-p` 只看固定） |
| `mtuck show <n>` | | 打印第 n 条的完整内容 |
| `mtuck copy <n>` | `cp` | 把第 n 条写回系统剪贴板（支持多选 / 区间，按顺序写入，最后一条胜出） |
| `mtuck pin <n>` / `unpin <n>` | | 固定到固定段末尾 / 取消固定并移到未固定段顶部 |
| `mtuck rm <n>` | `remove` | 删除条目 |
| `mtuck clear` | | 清空历史（默认保留固定条目，`--include-pinned` / `-f` / `--full` 连固定也删） |
| `mtuck stats` | | 条目数、固定数、疑似密钥数、总字符 / 总字节、类型分布 |
| `mtuck help` / `version` | `-h` / `--help`、`--version` | 帮助 / 版本号 |

`<n>` 是 `list` 中显示的编号，`#0` 是列表首项（固定条目排在未固定条目之前）；也支持 `last`、`1,3,5`、`2-5` 等写法。
`copy` 支持多选 / 区间：按给定顺序依次写剪贴板，最后一次写入胜出（如 `mtuck copy 3,1` 最终是第 1 条）。
需要剪贴板后端的只有 `watch` 和 `copy`，其余命令在没有图形服务器的环境里也能用。
完整选项、环境变量、`--json` 输出格式与退出码见 [docs/commands.md](docs/commands.md)。

## 工作原理

`watch` 常驻轮询系统剪贴板（macOS / Windows 用变更计数快路径，Linux 读文本比对），
每次变化立刻按当前规则判定类型、去重合并，并「写临时文件 + rename」落盘到 `history.tsv`。
固定段在最前，其后是未固定条目（最新在前），编号即位置；固定条目不参与去重，但超过上限时仍按先进先出淘汰。
`list` / `show` / `stats` 等命令直接读这份纯文本历史，并在读取后统一按当前规则重判旧条目，
所以同一条内容在各命令里看到的 `kind` / `secret` 一致。
密钥类内容默认打码，`-f` 才显示原文；`--json` 输出带 `redacted` 标记，便于脚本消费。
详见 [docs/internals.md](docs/internals.md)。

## 项目结构

```
cmd/main/   可执行入口，只把参数交给 cli
cli/        参数解析、子命令、终端展示、文件读写与 JSON 输出
history/    纯逻辑：历史模型、类型判定、TSV 编解码（无 I/O）
watch/      剪贴板轮询器，读取器可注入
platform/   平台能力：原生变更计数与系统剪贴板后端
docs/       命令参考、内部原理、开发指南、开机自启
```

依赖方向单向：`cmd/main` → `cli` → `watch` / `history`，`watch` → `platform`；
`history` 不依赖任何 I/O，可独立测试。详见 [docs/development.md](docs/development.md)。

## 已知限制

- 历史文件是**明文**的：识别为密钥的条目也以原文落盘，只是显示时打码；
  目录权限 0700、文件 0600，分享目录或备份前请留意。
- 剪贴板属于图形服务器能力：没有可连接的 X11 / Wayland 会话时，`watch` / `copy`
  会报错退出；只有这两个命令需要图形会话，其余命令在纯 SSH / 容器中照常可用。
  CI 在 Windows / macOS / Linux X11（Xvfb）及 Linux Wayland（headless Weston）上做过
  自动冒烟测试；Wayland 合成器为无头环境，真实桌面会话仍建议人工验证。
- Linux 后端依赖外部命令（`wl-clipboard` 或 `xclip` / `xsel`），并限定 1 MiB 以内的文本内容。
- 历史上限 1000 条：超限先从最旧的未固定条目开始丢；固定条目过多时，最旧的固定条目也按先进先出淘汰，保证不越界。
- 容量常量（1000 条、单条 256 KiB）目前硬编码，CLI 不提供调整选项。
- 图片、模糊搜索、交互式选择、历史加密尚未实现，见下方路线图。

更多文档见 [docs/](docs/)，贡献流程见 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 路线图

- [x] 文本记录、去重合并、固定、上限淘汰
- [x] 密钥识别与默认打码
- [x] JSON 输出、下标区间批量操作
- [x] macOS / Windows 变更计数快路径
- [ ] **图片**：记录剪贴板图片（PNG 原图落盘 + 终端内预览），`copy` 时写回图片
- [ ] 模糊搜索 / 按类型筛选（`mtuck list --kind url`）
- [ ] 交互式选择界面（配合 fzf 或内置 TUI）
- [ ] 历史加密存储

## 许可

[Apache-2.0](LICENSE)。剪贴板读写是本仓库自己的实现，不依赖第三方剪贴板包。
