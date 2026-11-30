# 当前实现差距核查（2026-11-30）

> 基线：当前 `main` 最新提交 `46d5353`。
> 对照对象：[项目申报书.md](项目申报书.md)、[README.mbt.md](../README.mbt.md) 路线图、现有代码与 CI 配置。
> 标记说明：⚠️ 真实缺口 / ℹ️ 口径或覆盖深度问题 / ✅ 已兑现。
>
> 本地实测：`moon test --target native` **154/154 通过**；`moon check --target native`、
> `moon fmt --check` 通过；`main.exe version` 输出 `mtuck 0.1.3`。
> CI / release 工作流仅做配置层核查，未在任何 runner 上实际运行，故不对工作流跑通情况作结论。
>
> 本文件取代此前的 `proposal-gap-2026-11-30.md` 与 `proposal-gap-followup-2026-11-30.md`，
> 后者已删除。上一轮报告指出的主要差距（单二进制/release、README 三节、密钥识别、
> `redacted`、`pin`/`rm` 读失败保护、分类口径统一、解码严格校验、版本号一致性、
> Windows 矩阵、Wayland 冒烟、多行 JWT 标签）在当前分支均已修复。

---

## 一、申报书口径下的残留

### 1. CI 覆盖配置已补齐，但没有实跑证据 ⚠️

- GitHub Actions 的 [.github/workflows/check.yml](../.github/workflows/check.yml) 现在按
  `ubuntu-latest` / `macos-latest` / `windows-latest` 三平台矩阵跑 `moon check`、`moon fmt --check`、
  `moon test --target native`、`moon build --release --target native`（第 12–76 行）；
  X11（第 102–126 行）、macOS（第 128–145 行）、Windows（第 147–172 行）、Wayland
  headless Weston（第 174–238 行）四种真剪贴板冒烟也都有配置。
- 但 GitHub Actions 工作流本身只在配置层核查，没有 runner 运行结果，不能断言已跑通。
- [.cnb.yml](../.cnb.yml) 的 `moon-check`（第 2–30 行）仍只有 Linux Docker：无 Windows / macOS、
  无剪贴板工具、无图形会话。而 [docs/development.md](development.md#L19-L24) 把 CNB 与 GitHub
  Actions 并列描述为「矩阵 + 冒烟」，口径不一致。
- [docs/development.md:81-82](development.md#L81-L82) 仍写「平台相关的原生一栏只有编译期的保证」，
  与同文件第 21–24 行新增的四平台真剪贴板冒烟自相矛盾，是陈旧说明。

### 2. Windows 冒烟绕过了 SIGINT 兜底路径 ℹ️

- [check.yml:147-172](../.github/workflows/check.yml#L147-L172) 用 `Stop-Process -Force` 结束 `watch`，
  而 [platform/stub.c:15-25](../platform/stub.c#L15-L25) 安装的是 SIGINT handler；
  注释称「兜底落盘仍然会写盘」与实际语义不符——实际依赖等待窗口内消费者已经写盘，
  没有验证正常退出时的落盘兜底。

### 3. Wayland 只有冒烟、没有单元测试 ℹ️

- Wayland job 只跑 `moon update` + `moon build --release` + 剪贴板冒烟，
  不跑 `moon check` / `fmt` / `test`；Wayland 后端没有可重复的单元测试，只有端到端冒烟。

### 4. mooncakes.io 发布与提交材料（非代码问题）ℹ️

- mooncakes.io 发布按作者说明为手动处理，不纳入代码差距。
- [docs/issue.md:355-364](issue.md#L355-L364) 记录的外部提交材料问题仍未解决：
  mooncakes 命名空间 `SundayT1998` 是否确为参赛者账号、Gitlink 仓库 404、
  `moon.mod` 与 README 的 `repository` 指向 GitHub 镜像而非 CNB 主仓。

---

## 二、代码中新发现的真实缺口（优先修复）

### 2.1 `list --json` 的 `kind` 未转义，可被历史文件注入非法 JSON ⚠️ 高

- [cli/json.mbt:47](../cli/json.mbt#L47) 直接拼 `"kind":"\{e.kind_label}"`，
  而 `text` / `path` / stats 的 `kinds` 键都经过了 `json_escape`。
- [history/codec.mbt:123-125](../history/codec.mbt#L123-L125) 只校验类型标签非空；
  [history/store.mbt:256-266](../history/store.mbt#L256-L266) 的 `reclassify()` 只重判
  `is_secret=0` 的条目，`is_secret=1` 的旧条目保留磁盘上的任意 `kind_label`。
- 构造一条含 `"` 的标签行，`list --json` 就会输出非法 JSON，而 `stats --json`
  因转义不受影响，两条命令口径反而破裂。
- 修复方向：输出时 escape，解码时校验标签属于已知集合（`text` / `url` / `dsn` / `jwt` /
  `secret` / `empty`）。

### 2.2 只读命令静默吞掉历史文件读失败 ⚠️ 中

- `pin` / `rm` 已走显式 `read_from` 保护（[cli/record_cmd.mbt:52-59](../cli/record_cmd.mbt#L52-L59)、
  [108-115](../cli/record_cmd.mbt#L108-L115)），读失败返回 1 不写盘。
- 但 [cli/store_io.mbt:155-159](../cli/store_io.mbt#L155-L159) 的 `load_from` 仍把读失败当空历史，
  且被 [list_cmd.mbt:89](../cli/list_cmd.mbt#L89)、[stats_cmd.mbt:38](../cli/stats_cmd.mbt#L38)、
  [watch_cmd.mbt:32](../cli/watch_cmd.mbt#L32) 的 `copy` 使用。
- 文件不可读时这些命令输出空结果并返回 0，脚本会把故障误判成「没有历史」。

### 2.3 fsync 声明与实现不符 ⚠️ 中低

- [watch_cmd.mbt:124-127](../cli/watch_cmd.mbt#L124-L127) 注释声称「写临时文件 + fsync」，
  但 [store_io.mbt:108-131](../cli/store_io.mbt#L108-L131) 的 `save_to` 只有 `write_text` +
  `chmod` + `rename`，没有 fsync。掉电 durability 承诺不成立（Ctrl-C 场景的 tmp+rename 原子性仍成立）。
- 修复方向：要么补 fsync 调用，要么修正注释。

### 2.4 多行分类漏判行首空白 ⚠️ 低

- [history/kind.mbt:462-472](../history/kind.mbt#L462-L472) 只 trim 整段，逐行扫描时不再 trim 单行；
  `note\n  eyJ…a.b.c` 的行首空格会让 [kind.mbt:438](../history/kind.mbt#L438) 的 `starts_with_ci`
  不命中，JWT 被判为 `text`。单行路径不受影响。
- 修复方向：逐行分支对 `line.trim()` 调用 `classify_line`。

### 2.5 解码仍宽松 ⚠️ 低

- [history/codec.mbt:99](../history/codec.mbt#L99) 用 `has_prefix(FORMAT_HEADER)` 而非全等，
  畸形表头 `mtuck-history\t1junk` 会被当作合法表头跳过；`ts` / `hits` 不校验负值；
  `kind` 不校验取值集合（直接关联 2.1）。

### 2.6 历史收尾项（仍未改）ℹ️

- 容量硬编码：1000 条 / 256 KiB 是常量（[store.mbt:17-21](../history/store.mbt#L17-L21)），
  全固定时可超上限且无告警（[store.mbt:189-207](../history/store.mbt#L189-L207)）。申报书未要求可配置。
- `clear -f` 歧义只缓解：[args.mbt:139-141](../cli/args.mbt#L139-L141) 中 `--include-pinned`
  与 `-f` 完全等价，`clear --full` 同样删固定条目。
- 一致性测试未直接断言命令 stdout：[stats_cmd_wbtest.mbt:43-56](../cli/stats_cmd_wbtest.mbt#L43-L56)
  断言的是 `json_entries` / `json_stats` 纯函数输出，而非 `list --json` / `stats --json` 实际打印的字节。
- 版本号「单一来源」未实现：[cli/cli.mbt:8-16](../cli/cli.mbt#L8-L16) 仍是两处硬编码 +
  [entry_wbtest.mbt:11-14](../cli/entry_wbtest.mbt#L11-L14) 把 `0.1.3` 写死在测试里；
  只升 `moon.mod` 而漏改常量不会被发现。
- JSON `kind` 之外的口径差异：[cli/json.mbt:50-54](../cli/json.mbt#L50-L54) 对非密钥条目输出
  完整 `e.text`，而人类可读列表在 [list_cmd.mbt:41-43](../cli/list_cmd.mbt#L41-L43) 会截断到 60 字符。

---

## 三、README 路线图明确未实现（非申报书要求）

[README.mbt.md:157-160](../README.mbt.md#L157-L160) 列为未完成：

- **图片**：记录剪贴板图片（PNG 原图落盘 + 终端内预览），`copy` 时写回图片；
- **模糊搜索 / 按类型筛选**（`mtuck list --kind url`）；
- **交互式选择界面**（配合 fzf 或内置 TUI）；
- **历史加密存储**：与已知限制呼应——密钥条目在 [history.tsv](internals.md#L69-L71) 中是
  **明文落盘**的，只靠 0700 / 0600 权限保护。

---

## 四、建议修复顺序

1. **数据/脚本正确性**：2.1 `kind` JSON 注入、2.2 只读命令吞读失败；
2. **声明与边角**：2.3 fsync 声明、2.4 多行行首空白、2.5 解码宽松；
3. **工程口径**：CNB 单平台与 docs 陈旧说明、Windows 冒烟 SIGINT 绕过、Wayland 单测；
4. **收尾**：2.6 各项，路线图功能按赛事需求取舍。

---

## 验证限制

- 本地 `moon test --target native` 154/154 通过、`moon check` 与 `moon fmt --check` 通过，
  但 CI / release 工作流仅在配置层核查，未实际运行。
- 平台 FFI / 命令行后端未在任何真实 Windows / macOS / Wayland / X11 环境实跑，
  「已配置冒烟」不代表冒烟通过。
