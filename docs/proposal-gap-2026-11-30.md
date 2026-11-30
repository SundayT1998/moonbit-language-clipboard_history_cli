# 申报书与实现差距核查（2026-11-30）

> 基线：`main` 最新提交 `f5b762a`。
> 对照对象：[项目申报书.md](项目申报书.md)。
> 验证方式：**静态**＝读代码 / 配置推断；**实测**＝本机实际运行命令。
> 标记说明：✅ 已实现 / ⚠️ 部分实现或有差距 / ❌ 未兑现。
>
> 本次核查未修改任何实现代码。`moon test` 在本机因依赖解析失败未能运行
> （`moonbitlang/x` 不在本地 registry 缓存中）；`moon update` 被本机权限分类器拦截，
> 故测试覆盖情况依据源码、测试文件和 CI 配置判断，详见文末「验证限制」。
>
> 作者确认（2026-11-30）：`copy` 不需要支持多选 / 区间（剪贴板只有一格，多选没有意义）；
> mooncakes.io 发布由作者手动处理。这两项已从差距中剔除。

---

## 总览

| 申报书条目 | 状态 | 说明 |
| --- | --- | --- |
| 常驻记录 / 可配置间隔 / 启动前探测 | ✅ | 完整实现 |
| 历史模型（最新在前、去重置顶、固定保护、淘汰） | ✅ | 完整实现 |
| 内容类型判定与保密（四类模式、默认打码） | ⚠️ | 四类模式都有，但识别规则有覆盖缺口 |
| 命令行检索 / 统一编号语法 | ✅ | 最新一条 / 多选 / 区间按命令语义实现；`copy` 只接受单个编号 |
| 脚本友好（JSON、退出码） | ✅ | 完整实现，但有口径不一致 |
| 健壮持久化（纯文本、坏行跳过） | ⚠️ | 核心成立，`pin` / `rm` 读失败路径有残留风险 |
| 可测试架构 / 可复用库 | ✅ | 完整实现 |
| 单二进制交付产物 | ❌ | 只有构建说明，CI 不构建、不发布 |
| macOS / Linux（Wayland/X11）CI 测试 | ❌ | CI 仅 Ubuntu，无图形会话，未跑真实剪贴板路径 |
| README 涵盖工作原理 / 项目结构 / 已知限制 | ⚠️ | 正文缺这三节，仅链接到 docs |
| mooncakes.io 发布 | — | 作者手动处理，不纳入本次核查 |

---

## 一、验收产物

### 1.1 多平台 CI 测试与单二进制产物 ❌

**申报书**：[项目申报书.md:33](项目申报书.md#L33)「原生编译产出的单二进制可执行程序，优先保证 Windows 可用，在 macOS、Linux（Wayland / X11）通过 CI 测试确保质量」。

**位置**：[.github/workflows/check.yml:13-36](../.github/workflows/check.yml#L13-L36)、[.cnb.yml:3-20](../.cnb.yml#L3-L20)。

**事实**：

- 两个 CI 都只有一个 Ubuntu / Linux Docker 作业，步骤只有 `moon version --all`、`moon update`、`moon check --target native`、`moon fmt --check`、`moon test --target native`；
- 没有 macOS / Windows runner，没有平台矩阵；
- 没有安装 `wl-clipboard` / `xclip` / `xsel`，没有 Xvfb / Wayland 会话，`DISPLAY` 未设置，Wayland/X11 后端从未在 CI 中真正执行；
- 没有 `moon build --release --target native`，不产出 / 上传二进制，仓库内也没有 release workflow、打包或交叉编译脚本。

**修复意见（方向）**：

1. 拆出 `check` 与 `release` 两条 workflow：`check` 保持当前四步静态检查；`release` 用 GitHub Actions 矩阵 `ubuntu-latest` / `macos-latest` / `windows-latest` 分别跑 `moon build --release --target native`。
2. Linux 作业用 `apt-get install -y wl-clipboard xclip xsel xvfb` 并 `xvfb-run` 运行少量真实读写冒烟测试；Wayland 可用 `weston --backend=headless-backend.so` 或 `XDG_SESSION_TYPE=wayland` + `wlheadless` 之类的无头合成器，成本高时可先只覆盖 X11。
3. Windows 作业验证 `main.exe` 能启动并跑 `version` / `list` / `stats`；macOS 作业同样跑基础命令。
4. 用 `actions/upload-artifact` 上传三平台二进制，打 git tag 时再用 `softprops/action-gh-release` 之类发布 release。
5. 若受限于赛事平台无法引入外部 action，至少先把矩阵 + `moon build --release` 加入现有 `.github/workflows/check.yml`，Windows/macOS 作业即便只跑编译也能兑现「通过 CI 测试确保质量」的主要部分。

### 1.2 README 内容不完整 ⚠️

**申报书**：[项目申报书.md:36](项目申报书.md#L36)「README 文档，涵盖安装、用法、工作原理、项目结构与已知限制，并逐平台列出剪贴板依赖与可用命令范围」。

**位置**：[README.mbt.md:19-125](../README.mbt.md#L19-L125)。逐平台依赖与命令范围已完整（第 45–68、94–110 行），安装 / 用法也有；但「工作原理」和「项目结构」只在 [第 112 行](../README.mbt.md#L112) 链接到 `docs/internals.md`、`docs/development.md`，正文没有；没有名为「已知限制」的章节，相关信息散落在第 58–68、114–123 行。

**修复意见（方向）**：

1. 在 README 增加三个简短章节，分别摘录 / 链接到 `docs/internals.md`、`docs/development.md`，并把 `docs/internals.md:66-68,82-111` 的明文落盘、平台后端限制收拢成一节「已知限制」。
2. 为避免 README 与 docs 双份维护，正文只放摘要 + 链接，详细内容仍以 docs 为准；在 CI 中加一个链接检查脚本，防止文档路径再次失效。

### 1.3 实际测试执行受限（本次核查）⚠️

**位置**：本机执行 `moon test` 报错 `Failed to resolve registry dependency moonbitlang/x`；`moon update` 连续被环境权限分类器超时拦截，未能完成。

**事实与修复方向**：这是本机缓存 / 环境问题，而非仓库缺陷——[docs/issue-review-2026-11-27.md:7-25](issue-review-2026-11-27.md#L7-L25) 记录了 `moon update` 后 149/149 测试通过。贡献者首次 clone 应先跑 `moon update`，这一点已在复查记录中提示，可考虑补进 [docs/development.md](../development.md) 的自查命令列表。

---

## 二、功能已实现但与申报书描述有差距

### 2.1 密钥识别规则有覆盖缺口 ⚠️

**申报书**：[项目申报书.md:26](项目申报书.md#L26)「识别私钥块、常见密钥/令牌关键词、JWT 与带账号密码的连接串等；密钥类内容默认打码」。

**位置**：[history/kind.mbt:355-416](../history/kind.mbt#L355-L416)。四类模式都有实现与测试，但存在以下可指出的识别缺口：

| 缺口 | 事实 | 证据 |
| --- | --- | --- |
| 多行只查最后一行 | 多行文本仅在最后一行含 `=` 且命中关键词时才判密钥；`api_key=abcd\nkubectl get pods` 被固定为「非密钥」 | [kind.mbt:407-415](../history/kind.mbt#L407-L415)、[kind_wbtest.mbt:130-135](../history/kind_wbtest.mbt#L130-L135) |
| 冒号形式覆盖窄 | 只有 `token=` / `token:` / `password=` / `passwd=` 四个子串直接判密钥；`secret: xxx`、`api_key: xxx`、`access_key: xxx`、`credential: xxx` 不会判为密钥，尽管这些词在敏感词表中 | [kind.mbt:61-66](../history/kind.mbt#L61-L66)、[kind.mbt:367-368](../history/kind.mbt#L367-L368) |
| JWT 判定严格 | 必须 `eyj` 前缀 + 恰好三段，且只在单行分支执行；嵌在多行文本中的 JWT 会漏判 | [kind.mbt:377,394-395](../history/kind.mbt#L377-L395) |
| `redacted` 推断边界 | JSON 的 `redacted` 由 `text != e.text` 推断；若打码结果与原文恰好相同会报 false | [cli/json.mbt:54](../cli/json.mbt#L54) |

**修复意见（方向）**：

1. 多行文本改为**逐行扫描**：对每一行复用单行分类逻辑，任一行命中 `secret_kind` 则整条判密钥；把测试 `kind_wbtest.mbt:130-135` 的预期从「非密钥」改为「密钥」。注意先给 `classify` 加一个内部 `classify_line` 辅助函数，避免递归造成栈风险或重复处理空行。
2. 把冒号分隔的赋值判定从四个硬编码子串改成通用规则：对每行按 `[:=]` 切分，左边 token 经 `contains_keyword` 判断；对 `Authorization: Bearer` 已有专门分支，保留优先。风险是自然语言句子里的冒号误伤，建议要求右侧非空且左侧为单个词（无空格、长度合理），并用测试锁定 `note: hello` 之类不误判。
3. JWT 判定抽成 `is_jwt(s)`，对每一行都调用，去掉「仅单行」限制；是否放宽 `eyj` 前缀可按误报容忍度决定，保守起见保留。
4. `redacted` 改为独立布尔：在 `json.mbt` 里用 `is_secret && !full` 直接计算，而不是用输出文本与 `e.text` 是否相等来推断。

### 2.2 `pin` / `rm` 读失败路径仍可能覆盖原文件 ⚠️

**申报书**：[项目申报书.md:29](项目申报书.md#L29)「健壮持久化：坏行跳过不影响其余数据」。

**位置**：[cli/store_io.mbt:149-155](../cli/store_io.mbt#L149-L155) 的注释明确要求「会写盘的路径必须走 `read_from`，避免读失败 → 空历史 → 覆盖原文件」。

**事实**：`pin` 与 `rm` 用的是 `load_from`（[cli/record_cmd.mbt:52](../cli/record_cmd.mbt#L52)、[99](../cli/record_cmd.mbt#L99)）；`load_from` 在 `read_from` 出错时静默返回空历史，随后 `save_at` 会写盘（第 78、123 行）。`clear` 走 `with_history` → `load()` → `read_from`，路径正确。注意复查记录 [issue-review-2026-11-27.md:50-65](issue-review-2026-11-27.md#L50-L65) 第 1 条已修过同类问题，但 `pin` / `rm` 这两处是残留。

**修复意见（方向）**：

1. 把 `pin` / `rm` 改为走 `with_history`（或显式 `read_from`），读失败时直接返回退出码 1，不进入写盘分支。
2. 用与复查记录第 1 条相同的测试手法补回归：构造「历史文件存在但不可读」的场景（可用只读目录 / 权限或注入 mock），断言 `pin 1` 和 `rm 1` 退出码为 1 且原文件字节不变。
3. 更彻底的做法：在 `store_io.mbt` 里把「写盘必须基于一次成功的读」做成类型约束或单一入口，杜绝上层误选 `load_from`。

### 2.3 `stats` 与 `list` 分类口径不一致 ⚠️

**位置**：`list` 每次加载调用 `reclassify()`（[cli/list_cmd.mbt:90](../cli/list_cmd.mbt#L90)），`stats` 不调用（[cli/stats_cmd.mbt:37-39](../cli/stats_cmd.mbt#L37-L39)）；[docs/commands.md:88-90](commands.md#L88-L90) 已把它记为已知不一致。旧条目在 `list --json` 与 `stats --json` 里可能呈现不同 `kind` / `secret`。

**修复意见（方向）**：统一为「读历史后一律 `reclassify`，再由各命令使用」，把 `reclassify()` 下沉到 `load()` / `with_history` 内部一次完成；或在 `stats` 中也显式调用一次。两种做法都补一条测试：写入一条用旧规则分类的条目，断言 `list --json` 与 `stats --json` 的 `kind` / `secret` 一致。

### 2.4 持久化与解码的边界细节 ⚠️

**位置与事实**：

- 解码对 `pinned` / `is_secret` / `kind_label` 列不校验，非法值静默当作 `false` 并保留该行（[history/codec.mbt:127-129](../history/codec.mbt#L127-L129)）——核心「坏行跳过不影响其余数据」成立，但不够严格。
- 全部条目都固定时数组长度可超过 `max_entries`，不再淘汰（[history/store.mbt:205-207](../history/store.mbt#L205-L207)）。这与「固定条目永不淘汰」一致，但意味着容量不是硬上限。
- `max_entries`（1000）与单条 256 KiB 上限是硬编码常量（[store.mbt:17,21](../history/store.mbt#L17-L21)），CLI 无调整选项；申报书未要求容量可配置，仅作记录。

**修复意见（方向）**：

1. 在 `decode` 中对 `pinned` / `is_secret` 只接受 `"0"` / `"1"`，其他值按坏行跳过；`kind_label` 可只校验非空。补测试断言非法布尔值的行被跳过、合法行仍保留。
2. 若希望容量是硬上限，可在全部固定的场景下增加告警（打印到 stderr）而不是强行淘汰固定条目；若要可配置，可加 `--max-entries` 参数并把它作为 `push` 的参数传入，注意与 `resolve.mbt:28-32` 的区间上限保持一致。
3. `show` 的 `-f` 和 `clear` 的 `-f` 语义不同（原文 vs 连固定一起删，见 [cli/args.mbt:176-177](../cli/args.mbt#L176-L177)），建议把 `clear` 的开关改名为 `--include-pinned`（保留 `-f` 别名兼容），避免帮助文本歧义。

---

## 三、已完整实现的部分（确认无差距）

以下申报书条目经核查有真实实现与测试支撑，无需修复：

- **常驻记录**：`-i/--interval` 可配置 1–60000 ms（默认 400 ms），轮询变化落盘，启动前 `availability()` 探测，不可用直接报错（[cli/args.mbt:108-125](../cli/args.mbt#L108-L125)、[cli/watch_cmd.mbt:68-75](../cli/watch_cmd.mbt#L68-L75)、[watch/watch.mbt:111-142](../watch/watch.mbt#L111-L142)）。
- **历史模型**：最新在前、编号即位置、重复合并置顶、固定条目不淘汰、淘汰最旧未固定（[history/store.mbt:104-214](../history/store.mbt#L104-L214)）。
- **脚本友好**：`list --json` / `stats --json`、退出码 0/1/2 三档（[cli/json.mbt:29-83](../cli/json.mbt#L29-L83)、[cli/cli.mbt:11-16,32-38,67-70](../cli/cli.mbt#L11-L70)）。
- **打码开关**：列表 / 详情 / JSON 默认打码，`-f/--full` 显式显示原文（[cli/list_cmd.mbt:36-45](../cli/list_cmd.mbt#L36-L45)、[cli/record_cmd.mbt:18-26](../cli/record_cmd.mbt#L18-L26)、[cli/json.mbt:45-55](../cli/json.mbt#L45-L55)）。
- **平台后端**：Windows 真实 Win32 FFI（[clipboard_backend.c:86-179](../platform/clipboard_backend.c#L86-L179)）、macOS 真实 AppKit / objc runtime 调用（第 181–290 行）、Linux 调用 `wl-paste` / `xclip` / `xsel`（第 498–572 行），均非桩；启动前可用性探测完整（[platform/backend.mbt:108-166](../platform/backend.mbt#L108-L166)）。
- **纯逻辑架构与可复用库**：`history` 包无 I/O，`watch` 包可注入 reader；四类能力均有公开 API（[history/pkg.generated.mbti](../history/pkg.generated.mbti)、[watch/pkg.generated.mbti](../watch/pkg.generated.mbti)）。
- **核心测试**：去重合并、固定与淘汰、类型判定与打码、存储编解码、轮询变更检测五类均有 wbtest 覆盖，CI 中执行 `moon test --target native`。

---

## 四、建议修复顺序

1. **数据完整性**：2.2 `pin` / `rm` 的读失败路径；2.4 解码非法布尔值。
2. **安全相关**：2.1 多行密钥识别、冒号形式关键词、JWT 多行扫描、`redacted` 独立标志。
3. **工程化兑现**：1.1 多平台 CI + release 构建（可先用矩阵编译，再逐步加真实剪贴板冒烟测试）。
4. **文档收尾**：1.2 README 三节；2.3 分类口径统一；2.4 的 `-f` 命名。
5. **作者手动处理**：mooncakes.io 发布（不纳入本次修复清单）。

---

## 验证限制

- 本次 `moon test` 因本地 registry 缓存缺少 `moonbitlang/x` 而失败；`moon update` 被本机权限分类器超时拦截，未能重试。
- [docs/issue-review-2026-11-27.md:7-25](issue-review-2026-11-27.md#L7-L25) 记录了此前 `moon update` 后 `moon test --target native` 149/149 通过的实测结果；本文对测试覆盖的判断基于源码与配置，不是本次实跑结果。
- 平台 FFI / 命令行后端为静态代码核查，未在任何 Windows / macOS / Wayland / X11 环境实跑。
