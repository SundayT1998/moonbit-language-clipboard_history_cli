# 申报书差距复查（fix 分支，2026-11-30）

> 基线：分支 `fix/proposal-gap-2026-11-30`（提交 `f72866f`、`991dd43`）；
> 当前工作区 checkout 在 `main`（`c85350c`），本次核查以 fix 分支代码为准，未切换分支、未修改实现代码。
> 对照对象：[项目申报书.md](项目申报书.md)、上一轮报告 [proposal-gap-2026-11-30.md](proposal-gap-2026-11-30.md)。
> 标记说明：✅ 已兑现 / ⚠️ 部分兑现 / ❌ 仍有差距。
>
> 本轮结论：上一轮报告中的主要差距（单二进制/release、README 三节、密钥识别、`redacted`、
> `pin`/`rm` 读失败保护、`list`/`stats` 重判、解码严格校验、`--include-pinned`）均已在 fix 分支
> 实现并配有回归测试；但仍有以下残留项。以下是静态核查（读代码/CI 配置），CI 工作流未实际运行，
> 新增测试未在 fix 分支实跑（本机此前记录过 `moonbitlang/x` 依赖解析失败）。

---

## 总览

| 项目 | 状态 | 说明 |
| --- | --- | --- |
| Windows 进入主 CI 检查矩阵 | ❌ | `check.yml` 只有 Ubuntu/macOS；Windows 只在 release 里编译 + 基础冒烟 |
| Wayland 真剪贴板 CI 覆盖 | ❌ | 只装 `xclip xsel xvfb`，冒烟只走 X11，`wl-paste`/`wl-copy` 从未执行 |
| 版本号一致性 | ❌ | `moon.mod` 为 0.1.3，`mtuck version` 仍打印 0.1.2，且无测试断言输出 |
| 多行 JWT 的 `jwt` 标签 | ⚠️ | 会打码，但多行命中统一标成 `secret`，统计口径丢失 `jwt` |
| `redacted` 等收尾项 | ⚠️ | 字段改动无专门测试；容量硬编码、全部固定可超限；`clear -f` 歧义只缓解 |
| 其余申报书条目（常驻记录、历史模型、检索、JSON/退出码、纯逻辑架构、可复用库、README） | ✅ | 见文末「已兑现项」 |

---

## 一、仍有差距

### 1.1 Windows 未进入主检查工作流 ❌（中）

**申报书**：[项目申报书.md:33](项目申报书.md#L33)「优先保证 Windows 可用……通过 CI 测试确保质量」。

**位置（fix 分支）**：`.github/workflows/check.yml:13-17`（矩阵 `os: [ubuntu-latest, macos-latest]`）；
`.github/workflows/release.yml:203-212`（Windows 冒烟只跑 `version` / `list --json`）；
`platform/stub.c:16-25`（本次分支新增 MSVC `signal` 分支，属 Windows 专属改动）。

**事实**：`moon check` / `moon fmt --check` / `moon test` 从不在 Windows 上运行；release 工作流虽然有
`windows-latest` 构建，但没有跑单测，也没有 Win32 剪贴板读写验证。考虑到本分支刚改过 Windows 专属
的信号处理代码，这一路径完全没有质量门禁。

**修复建议**：

1. 在 `.github/workflows/check.yml` 的矩阵中增加 `windows-latest`；把 MoonBit 安装、check、fmt、test、
   release build 按平台拆分 shell（Unix 用 `bash`，Windows 用 `pwsh`，Windows 下先 `ilammy/msvc-dev-cmd@v1`
   准备 `cl.exe`，与 release 工作流保持一致）。
2. 在 Windows 作业里加一条真剪贴板冒烟：用 PowerShell `Set-Clipboard` 写入种子值，后台启动 `watch`，
   改写剪贴板，等待轮询，`list --json | Select-String` 校验新值，最后 `copy 0` + `Get-Clipboard` 校验写回；
   与现有 Linux/macOS 冒烟步骤对齐。
3. 若 Windows 跑 `moon test` 因 FFI/路径差异失败，先修测试使其平台无关，而不是把 Windows 从矩阵移除。

### 1.2 Wayland 完全没有 CI 覆盖 ❌（中）

**申报书**：[项目申报书.md:33](项目申报书.md#L33)「在 macOS、Linux（Wayland / X11）通过 CI 测试确保质量」；
技术路线亦提及 Wayland 后端（第 21 行）。

**位置（fix 分支）**：`.github/workflows/check.yml:52-74`（只安装 `xclip xsel xvfb`，冒烟为
`xvfb-run -a` + `xclip`）；`platform/clipboard_backend.c:498-521`（`wl-paste`/`wl-copy` 分支）；
`docs/development.md:21-22`（文档明确只写 Xvfb + xclip）。

**事实**：CI 中没有任何 `wl-clipboard`、无头 Wayland 合成器或 `WAYLAND_DISPLAY` 设置，Linux 的 Wayland
分支实现存在但从未在 CI 中执行。严格来说「Linux（Wayland / X11）经 CI 验证」只兑现了一半。

**修复建议**：

1. 在 `check.yml` 增加一个 Linux job：`apt-get install -y wl-clipboard weston`，
   用 `weston --backend=headless-backend.so` 起无头会话，设置 `WAYLAND_DISPLAY`，
   用 `wl-copy` / `wl-paste` 跑与 X11 步骤同样的 `watch` / `copy` 冒烟；
2. 若 CI runner 上无头合成器不稳定，退而求其次：把「CI 仅覆盖 X11，Wayland 为人工验证」明确写入
   README 已知限制和申报书描述，避免验收时口径不一致。

### 1.3 版本号回归 ❌（中）

**申报书**：第 18/33 行的单二进制交付物身份；此前复查记录
[issue-review-2026-11-27.md:166-172](issue-review-2026-11-27.md#L166-L172) 已指出过同类问题。

**位置（fix 分支）**：`moon.mod:14`（`version = "0.1.3"`，本次分支升版）；
`cli/cli.mbt:55`（仍打印 `println("mtuck 0.1.2")`）；`cli/entry_wbtest.mbt:2-8`（只断言退出码 0）。

**事实**：fix 分支把包版本升到 0.1.3，但 `version` 子命令和 `--version` 仍输出 0.1.2；
测试未校验输出内容，所以 CI 不会发现。release 工作流示例注释里也写着 `v0.1.2`。

**修复建议**：

1. 把 `cli.mbt` 的 `0.1.2` 改为与 `moon.mod` 一致的 `0.1.3`；
2. 更彻底：把版本号收敛为单一来源（例如在 MoonBit 代码中只保留一处常量，构建/文档引用同一处），
   避免再次出现「改了 moon.mod 忘了改 CLI」；
3. 在 `cli/entry_wbtest.mbt` 断言 `mtuck version` / `--version` 的输出包含期望版本号。
   现有 `run_inner` 若不易捕获 stdout，可在 CLI 入口拆出一个返回版本字符串的小函数供测试调用。

### 1.4 多行文本中的 JWT 丢失 `jwt` 标签 ⚠️（低）

**申报书**：第 26 行「识别私钥块、常见密钥/令牌关键词、JWT……」；第 34 行类型判定库；
`docs/internals.md:44` 把 `jwt` 作为独立 `kind`。

**位置（fix 分支）**：`history/kind.mbt:458-477`（`classify` 的多行分支：
`let kind = classify_line(line); if kind.is_secret { return secret_kind }`）；
`history/kind_wbtest.mbt:137-147`（只断言 `is_secret`，未断言 `label`）。

**事实**：fix 分支新增了逐行扫描，多行中的 JWT 能被识别并打码，但命中后统一返回通用 `secret_kind`，
因此 `list --json` 的 `kind` 和 `stats --json` 的 `kinds` 会把这条判为 `secret` 而非 `jwt`，
与单行 JWT 的统计口径不一致。

**修复建议**：

1. 多行分支中命中密钥行时返回该行原本的 `Kind`（即 `return kind`），保留 `label`；
2. 私钥块整段命中保持 `secret_kind` 不变；
3. 把 `kind_wbtest.mbt:143-145` 的断言扩展为
   `let k = classify("note\nEyjJ...sig"); assert_true(k.is_secret); assert_eq(k.label, "jwt")`。

### 1.5 收尾项 ⚠️（低，可选）

- **`redacted` 无专门测试**：`cli/json.mbt:54` 把打码标志从「文本是否变化」改为 `e.is_secret && !full`，
  fix 分支全仓没有测试断言 JSON 中 `redacted` 字段。建议在 `list --json` 相关 wbtest 中捕获输出，
  断言：密钥条目默认 `redacted:true`、加 `-f` 后 `false`、普通条目恒 `false`。
- **容量硬编码与全固定超限**：`history/store.mbt:17,21,189-207` 的 1000 条 / 256 KiB 仍为常量，
  全部固定时列表可超过上限。申报书未要求容量可配置，且 README 已作为已知限制记录，可接受；
  如需更严谨，可加「超过上限且全固定」的 stderr 告警，或增加 `--max-entries` 参数。
- **`clear -f` 语义歧义**：`cli/args.mbt:176-180` 中 `show -f` 表示显示原文，`clear -f` 表示连固定一起删；
  fix 分支新增 `--include-pinned` 作为推荐写法并保留 `-f` 别名。建议后续版本考虑弃用 `clear -f`
  并在帮助文本中更醒目地标注差异。
- **一致性测试未直接校验 JSON 输出**：`cli/stats_cmd_wbtest.mbt:32-52` 调用了 `list --json` 与
  `stats --json`，但断言落在 `load_from(path)` 与 `compute_stats` 上，而非两条命令实际输出的字段。
  可改为捕获 stdout 后比较两者的 `kind` / `secret` / `redacted`。

---

## 二、已兑现项（无需修复）

上一轮报告中的下列条目，经核查在 fix 分支已有实现与测试支撑：

- **单二进制产物与 release**：`.github/workflows/release.yml` 五平台矩阵构建、打包、校验和、上传 Release；
  `.cnb.yml` 与 `check.yml` 均加入 `moon build --release`；`platform/stub.c` 修复 MSVC 信号处理。
- **README 三节**：`README.mbt.md:112-147` 增加工作原理、项目结构、已知限制；逐平台依赖与命令范围完整。
- **密钥识别与打码**：`history/kind.mbt:355-477` 逐行扫描、冒号赋值、`is_jwt` 抽取；
  `cli/json.mbt:54` 的 `redacted` 改为显式计算；配套 wbtest。
- **持久化安全**：`cli/record_cmd.mbt:52-59,108-115` 的 `pin`/`rm` 显式 `read_from`，
  读失败返回 1 不写盘，并有回归测试（`cli/record_cmd_wbtest.mbt:118-131`）。
- **分类口径统一**：`cli/store_io.mbt:141-150` 在 `read_from` 中统一 `reclassify()`，
  `list` 显式调用已移除，`stats` 与 `list` 口径一致，docs 已更新。
- **解码严格性**：`history/codec.mbt:115-125` 拒绝非 0/1 布尔值与空 kind，坏行跳过且配测试。
- **其余核心功能**：常驻记录/间隔/启动探测、历史模型（去重置顶、固定保护、淘汰）、
  统一编号语法、`--json` 与退出码 0/1/2、`history`/`watch` 无 I/O 纯逻辑与可复用库，
  均有测试覆盖。mooncakes.io 发布按作者说明为手动处理，不纳入差距。

---

## 三、建议修复顺序

1. **版本一致性**（1.3）：改动最小、影响最直观，先统一版本并补输出断言。
2. **CI 覆盖**（1.1、1.2）：先给 `check.yml` 加 Windows 矩阵并跑通已有测试；再评估 Wayland 无头合成器
   的稳定性，能跑则加 job，不能跑则明确文档口径。
3. **JWT 标签**（1.4）：小改动 + 补测试，顺手把多行密钥统一 `secret` 的语义收窄。
4. **可选收尾**（1.5）：`redacted` 测试、容量告警/`--max-entries`、`clear -f` 弃用提示、
   一致性测试直接断言 JSON 输出。

---

## 验证限制

- 本轮为静态核查，未切换分支、未修改实现代码，也未运行 `moon test`；
  fix 分支上新增测试的存在与断言内容已核对，但未实测通过。
- CI/release 工作流（含 Windows/MSVC、macOS `osascript`、Linux Xvfb 冒烟）仅在配置层面检查，
  未在任何真实 runner 上执行；本报告的「✅」仅表示代码/配置存在且有测试覆盖，不代表 CI 已跑通。
