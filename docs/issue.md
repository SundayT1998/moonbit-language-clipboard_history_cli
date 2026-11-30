# 实现差距与遗留问题（2026-11-30）

> 基线：当前 `main` 最新提交 `33e87c0`（`fix: copy 支持统一编号语法多选/区间批量写回并升级至 0.1.7`）。
> 对照对象：[项目申报书.md](项目申报书.md)、[README.mbt.md](../README.mbt.md) 路线图、现有代码、测试与 CI 配置。
>
> 标记说明：⚠️ 真实缺口 / ℹ️ 口径、覆盖深度或工程遗留 / ✅ 已兑现。
>
> 本地实测：`moon check --target native`、`moon fmt --check` 通过；
> `moon test --target native` **172/172 通过**；
> `moon build --release --target native` 产出单二进制，实测 `version` 输出 `mtuck 0.1.7`。
> 本版新增：`check.yml` 版本号仍为 `0.1.6`（阻断 CI）、文档示例 `token` 标签与实际白名单不符；
> 并读取公开 mooncakes / GitHub Releases 页面核对发布状态。
> CI / release 工作流与 macOS / Windows / Wayland / X11 真剪贴板路径仅做静态核查，
> 未在任何 runner 上实际运行；下文凡涉及平台运行时的判断均标明验证状态。
>
> 上一版（`59e6600` 基线）中的 macOS AppKit 加载、编码 DSN 打码、watch 测试平台解耦、
> 错误去重与空读、SIGINT 安装失败告警、X11 `.lock` 误判、README 明文表述、
> 批量编号说明、JSON stdout 断言、Windows 冒烟真实 Ctrl-C、Wayland job 单测
> 已在 `f4741ad` / `308d478` 修复；`copy` 多选 / 区间批量写回已在 `33e87c0` 修复并有测试覆盖，
> 详见「五、已修复项」，本版不再列为未解决问题。

---

## 一、代码层面待确认 / 待修复

### 1. CI 冒烟步骤仍校验旧版本 0.1.6 ⚠️ 高（阻断 CI）

- 申报书 [项目申报书.md:30,35](项目申报书.md#L30-L35) 要求「检查、格式与测试流程接入持续集成」并在 CI 中运行。
- 当前版本已经是 `0.1.7`：[moon.mod:14](../moon.mod#L14) 与 [cli/cli.mbt:10](../cli/cli.mbt#L10)；
  [entry_wbtest.mbt:13-30](../cli/entry_wbtest.mbt#L13-L30) 也会断言 `CLi` 显示版本与 `moon.mod` 一致。
- 但 [check.yml:84](../.github/workflows/check.yml#L84) 与 [check.yml:95](../.github/workflows/check.yml#L95)
  仍硬编码校验 `^mtuck 0\.1\.6$`。HEAD 上 Unix / Windows 两个 CLI 冒烟步骤都会因实际输出
  `mtuck 0.1.7` 而失败，CI 在合并前就被挡住。
- 取舍：最低成本是把两处改成 `0.1.7`；更稳妥的做法是让 CI 从 `moon.mod` 读取版本或只校验
  `^mtuck [0-9]+\.[0-9]+\.[0-9]+$`，避免下次升版再次静默失配。
- 性质：**真实缺口，优先级最高**——不是功能缺失，但直接破坏申报书承诺的 CI 验收链路。

### 2. 固定条目超限淘汰与申报书字面承诺冲突 ⚠️ 中（有意折衷，需统一口径）

- 申报书 [项目申报书.md:25](项目申报书.md#L25) 要求「固定条目永不淘汰」。
- 实现 [history/store.mbt:191-225](../history/store.mbt#L191-L225) 在容量超限时优先淘汰未固定条目；
  但当固定条目本身超过 1000 条（未固定条目不足以填补超额）时，
  [store.mbt:208-215](../history/store.mbt#L208-L215) 的第二遍会按 FIFO 淘汰最旧的固定条目。
- 测试 [store_wbtest.mbt:263-286](../history/store_wbtest.mbt#L263-L286) 锁定该行为：
  有未固定条目时固定条目保留，全固定时按 FIFO 淘汰、总长度不超上限。
- 文档已记录该折衷：[README.mbt.md:145](../README.mbt.md#L145)、
  [docs/internals.md:31-34](internals.md#L31-L34)、[docs/commands.md:11](commands.md#L11)，
  但 [README.mbt.md:117](../README.mbt.md#L117) 仍写「固定条目不参与去重与上限淘汰」，同一文件内口径矛盾。
- 取舍：不淘汰固定条目会让历史无限增长；当前选择以容量上限为硬约束。
  建议在申报书或设计中明确「固定条目优先保留、仅在超限且无可淘汰未固定条目时按 FIFO 淘汰」的口径。

### 3. mooncakes.io 发布版本落后，且「可复用库」产物口径偏弱 ℹ️ 中

- 申报书 [项目申报书.md:9,37](项目申报书.md#L9-L37) 要求发布到 mooncakes.io。
  实测公开页面 `https://mooncakes.io/docs/SundayT1998/mtuck` 的 manifest 显示
  `version` / `latest_version` 均为 **0.1.2**，`versions` 只有 `0.1.0` / `0.1.1` / `0.1.2`，
  而 [moon.mod:14](../moon.mod#L14) 与 [cli/cli.mbt:10](../cli/cli.mbt#L10) 已是 **0.1.7**。
- `cli` / `history` / `platform` / `watch` 子包均已在线上发布，但外部用户当前拿到的不是最新版修复。
  GitHub Releases API `https://api.github.com/repos/SundayT1998/moonbit-language-clipboard_history_cli/releases?per_page=5`
  返回空列表，本地 `git tag --list` 也为空。
  release 工作流只发布 GitHub Release 压缩包
  （[.github/workflows/release.yml:262-296](../.github/workflows/release.yml#L262-L296)），
  没有 mooncakes 发布步骤；按作者说明为手动处理。
- 申报书 [33-35](项目申报书.md#L33-L35) 称「可复用的 MoonBit 库」，四个子包有公开导出
  （[history/pkg.generated.mbti](../history/pkg.generated.mbti)、
  [watch/pkg.generated.mbti](../watch/pkg.generated.mbti)、
  [platform/pkg.generated.mbti](../platform/pkg.generated.mbti)），
  但根包 [pkg.generated.mbti](../pkg.generated.mbti) 没有导出任何公开值 / 类型，
  mooncakes 页面以 CLI 工具呈现。建议发布 0.1.7 并澄清库的分发口径。
- 性质：发布与交付口径未兑现 / 缺仓库内证据，不是代码功能缺失。

### 4. CI / 真剪贴板路径缺实跑证据 ℹ️ 中

- 配置层面齐全：[check.yml:12-100](../.github/workflows/check.yml#L12-L100) 三平台矩阵
  （check / fmt / test / release build + CLI 冒烟），Linux X11 Xvfb 真剪贴板冒烟 `:102-126`，
  macOS AppKit 冒烟 `:128-145`，Windows Win32 冒烟 `:147-208`（发真实 Ctrl-C 验证优雅退出），
  Wayland headless Weston 独立 job `:210-287`（已补 check / fmt / test）。
- 但仓库内没有 CI 运行记录，也无法确认正式 Release 产物已上传（GitHub Releases API 返回空、
  本地 `git tag --list` 为空）。工作流本身仅做静态核查，未在任何 runner 上实际运行；
  真实桌面会话仍建议人工验证（[README.mbt.md:141-143](../README.mbt.md#L141-L143)）。
- CNB [.cnb.yml:2-30](../.cnb.yml#L2-L30) 仍只有 Linux Docker 作业，跨平台矩阵由 GitHub Actions 承担；
  [docs/development.md:25-26](development.md#L25-L26) 已如实说明。
- 叠加第 1 条版本错配后，当前 HEAD 上 CI 连静态冒烟都无法通过，实跑证据更无从谈起。

---

## 二、文档与工程口径遗留

### 5. 文档示例类型标签 `token` 与实际白名单不一致 ℹ️ 低

- [README.mbt.md:15](../README.mbt.md#L15) 示例写 `[token]`，
  [docs/commands.md:85](commands.md#L85) 示例写 `"kinds":{"text":30,"url":9,"token":3}`。
- 但分类器只产生 `text` / `url` / `dsn` / `jwt` / `secret` / `empty`
  （[history/kind.mbt:10](../history/kind.mbt#L10)、[history/kind.mbt:13](../history/kind.mbt#L13)、
  [history/codec.mbt:96-98](../history/codec.mbt#L96-L98)），
  [docs/commands.md:90-93](commands.md#L90-L93) 自身列出的取值也没有 `token`。`ghp_` 开头的裸密钥应显示为 `[secret]`。
- 建议把示例统一改成 `[secret]` 与 `"secret":3`，避免用户误以为存在 `token` 类型标签。

### 6. `clear --full` 语义 surprising ℹ️ 低

- [cli/args.mbt:139-141](../cli/args.mbt#L139-L141) 让 `--include-pinned` 和 `-f` / `--full`
  都置 `full=true`，因此 `clear --full` 也会删除固定条目；
  [docs/commands.md:51](commands.md#L51) 只把 `-f` 写作 `--include-pinned` 的兼容别名。
- 建议：让 `--full` 只保留「显示完整内容」语义，或明确记入文档，避免用户误用。

### 7. `help` / 未知命令不校验选项 ℹ️ 低

- [cli/args.mbt:169-184](../cli/args.mbt#L169-L184) 对 `help` / `version` / 未知命令返回 `None`（跳过校验），
  `mtuck help --bogus` 仍打印帮助并返回 0，与真实命令的严格用法校验口径不一致。
- 非申报书要求，作为工程遗留记录。

### 8. 容量硬编码 ℹ️ 低

- 1000 条 / 256 KiB 是常量（[history/store.mbt:17-21](../history/store.mbt#L17-L21)），
  CLI 不提供调整选项。申报书未要求可配置，作为已知限制记录于
  [README.mbt.md:145-146](../README.mbt.md#L145-L146)。

---

## 三、路线图（非申报书要求）

[README.mbt.md:157-160](../README.mbt.md#L157-L160) 列为未完成：

- **图片**：记录剪贴板图片（PNG 原图落盘 + 终端内预览），`copy` 时写回图片；
- **模糊搜索 / 按类型筛选**（`mtuck list --kind url`）；
- **交互式选择界面**（配合 fzf 或内置 TUI）；
- **历史加密存储**：与已知限制呼应——密钥条目在 `history.tsv` 中明文落盘，只靠 0700/0600 权限保护。

注意：申报书承诺的是子串过滤（`-q`）与统一编号语法，这部分已经实现；
**按类型筛选**和**模糊搜索**属于路线图，不是申报书范围内的缺口。

---

## 四、总体结论

- **申报书范围内无 outright 功能性缺失**：常驻记录（含后端预探测与报错）、去重合并 / 固定 /
  淘汰、四类密钥识别与默认打码、截断 / pinned / 子串过滤 / 统一编号语法、JSON 输出与三档退出码、
  纯文本持久化（坏行跳过、fsync、读失败不覆盖）、可测试架构与 172 项测试、
  README 五大章节与逐平台依赖说明、Windows / macOS / Linux 三端 FFI 后端实现，均已兑现；
  `copy` 多选 / 区间批量写回已在 HEAD 修复。
- **真实缺口**：CI 版本错配（第 1 条，阻断 CI）、固定条目超限 FIFO 淘汰与「永不淘汰」字面冲突（第 2 条）。
- **部分实现 / 口径差距**：mooncakes 版本滞后与库分发口径（第 3 条）、CI 缺实跑证据（第 4 条）、
  文档示例 `token` 标签不一致（第 5 条）。
- **非申报书要求**：路线图四项（图片、模糊搜索 / 类型筛选、TUI、加密）明确未完成。

### 建议修复顺序

1. 修 [check.yml:84,95](../.github/workflows/check.yml#L84) 的 `0.1.6` → `0.1.7`
   （或改为从 `moon.mod` 读取版本），恢复 CI；
2. 统一固定条目淘汰语义与申报书 / 文档表述（第 2 条）；
3. 发布 0.1.7 到 mooncakes.io，在仓库内留证或补自动化发布步骤，
   并澄清「可复用库」的分发口径（第 3 条）；
4. 修正 README / commands 示例中的 `token` 标签（第 5 条）；
5. 在真实 runner 与真机桌面会话上留存 Windows / macOS / X11 / Wayland 路径的运行证据（第 4 条）；
6. 工程收尾：`clear --full` 语义、`help` 选项校验、容量可配置、路线图功能按赛事取舍（第 6-8 条）。

---

## 五、已修复项（上一版基线 `59e6600` → 当前 HEAD `33e87c0`）

| 上一版问题 | 修复提交 | 证据 |
| --- | --- | --- |
| macOS AppKit 后端可能加载不到类 | `f4741ad` | [clipboard_backend.c:191-207](../platform/clipboard_backend.c#L191-L207) `dlopen` + `NSApplicationLoad`；`:716-724` 加载成功才报告 `AppKit`；[stub.c:38-70](../platform/stub.c#L38-L70) |
| 编码 DSN 账号密码明文输出 | `f4741ad` | [kind.mbt:314-335,352-369](../history/kind.mbt#L314-L335) percent-decode；[kind_wbtest.mbt:47-51](../history/kind_wbtest.mbt#L47-L51) |
| watch 测试依赖宿主平台 | `f4741ad` | [watch.mbt:64](../watch/watch.mbt#L64) token 可注入；[watch_wbtest.mbt:20,117,132,234](../watch/watch_wbtest.mbt#L20) 覆盖有 / 无 token 两条分支 |
| 错误去重被 `Ok(None)` 空读重置 | `f4741ad` | [watch.mbt:47-49,89-129,148-150](../watch/watch.mbt#L47-L49)；[watch_wbtest.mbt:210-225](../watch/watch_wbtest.mbt#L210-L225) |
| SIGINT handler 安装失败静默忽略 | `f4741ad` | [watch_cmd.mbt:108-112](../cli/watch_cmd.mbt#L108-L112) 打印告警 |
| X11 `.lock` 残留误判 display 存活 | `f4741ad` | [backend.mbt:172-189](../platform/backend.mbt#L172-L189)、[sys.mbt:34-53](../platform/sys.mbt#L34-L53) 只认真实 socket |
| README「避免明文进历史文件」误导 | `f4741ad` | [README.mbt.md:9,136-139](../README.mbt.md#L9) 改为「输出打码、文件明文、0700/0600 保护」 |
| `commands.md` 批量编号说明矛盾 | `f4741ad` | [commands.md:101](commands.md#L101) 统一为「全量校验，任一越界整体失败且不写盘」 |
| 无 CLI 实际 stdout 的 JSON 断言 | `f4741ad` / `f72866f` | [json_stdout_wbtest.mbt:74-180](../cli/json_stdout_wbtest.mbt#L74-L180) 通过 `run_inner` 注入 `print` 捕获输出并 `@json.parse` |
| Windows 冒烟 `Stop-Process -Force` 绕过 SIGINT | `308d478` | [check.yml:163-202](../.github/workflows/check.yml#L163-L202) 发真实 Ctrl-C，验证优雅退出与兜底落盘 |
| Wayland job 不跑单测 | `308d478` | [check.yml:228-238](../.github/workflows/check.yml#L228-L238) 已补 check / fmt / test |
| 旧条目 `list` / `stats` 分类口径不一致 | `f72866f` | [store_io.mbt:149](../cli/store_io.mbt#L149) 读历史统一 `reclassify()` |
| `pin` / `rm` 读失败可能覆盖原文件 | `f72866f` | [record_cmd.mbt:63,123](../cli/record_cmd.mbt#L63) 改走 `read_from`，读失败返回 1 且不写盘 |
| 解码宽松（布尔列 / 类型标签 / 负值） | `59e6600` / `f72866f` | [codec.mbt:102-155](../history/codec.mbt#L102-L155) 严格校验列数、数值、布尔与 kind 白名单 |
| `copy` 不支持多选 / 区间批量写回 | `33e87c0` | [watch_cmd.mbt:40-59](../cli/watch_cmd.mbt#L40-L59) 走统一 `resolve_indexes`，按顺序依次写剪贴板，最后一次胜出；越界整体失败；[watch_cmd_wbtest.mbt](../cli/watch_cmd_wbtest.mbt) 覆盖顺序、区间与越界 |
| 本文档基线停留在 `308d478` / 0.1.6 / 169 项测试 | 本版更新 | 同步至 `33e87c0` / 0.1.7 / 172 项测试，并新增 CI 版本错配、文档 `token` 示例等发现 |

---

## 验证限制

- `moon test --target native` 172/172 通过，变更计数快路径已有可注入 token 的跨平台单测
  （[watch_wbtest.mbt:124-137,228-241](../watch/watch_wbtest.mbt#L124-L137)）；
  真实平台 FFI（Win32 / AppKit / wl-paste / xclip / xsel）没有单元测试，只靠 CI 冒烟配置。
- CI / release 工作流与全部真剪贴板路径（Windows Win32、macOS AppKit、X11、Wayland）
  仅做静态核查，未在任何 runner 上实际运行；需真机确认。
- mooncakes.io 线上版本通过公开页面读取，GitHub Release 状态通过公开 API 读取，
  可能滞后于作者手动发布操作。
- `check.yml` 中 `0.1.6` 的版本错配已确认但本版未修改实现代码与 CI 配置，仅更新本文档。
