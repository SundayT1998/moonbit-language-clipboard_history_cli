# 实现差距与遗留问题（2026-11-30）

> 基线：当前 `main` 最新提交 `59e6600`（`fix: 修复历史数据注入、读失败静默与解码宽松问题`）。
> 对照对象：[项目申报书.md](项目申报书.md)、[README.mbt.md](../README.mbt.md) 路线图、现有代码、测试与 CI 配置。
>
> 标记说明：⚠️ 真实缺口 / ℹ️ 口径、覆盖深度或工程遗留 / ✅ 已兑现。
>
> 本地实测：`moon check --target native`、`moon fmt --check` 通过；
> `moon test --target native` 与 `moon test --update --target native` 均为 **162/162 通过**，
> 更新快照不产生文件改动；release 二进制 `version` 输出 `mtuck 0.1.5`。
> CI / release 工作流与 macOS / Windows / Wayland / X11 真剪贴板路径仅做静态核查，
> 未在任何 runner 上实际运行；下文凡涉及平台运行时的判断均标明验证状态。
>
> 上一版（`46d5353` 基线）中的 2.1 `kind` JSON 注入、2.2 只读命令吞读失败、2.3 fsync 声明、
> 2.4 多行行首空白、2.5 解码宽松、版本号单一来源、`development.md` 陈旧说明，
> 已在 `59e6600` 修复并有测试覆盖，本版不再列为未解决问题。

---

## 一、代码层面待确认 / 待修复

### 1. macOS AppKit 后端可能根本加载不到类 ⚠️ 高（需真机确认）

- [platform/clipboard_backend.c:184-198](../platform/clipboard_backend.c#L184-L198) 与
  [251-263](../platform/clipboard_backend.c#L251-L263) 直接 `objc_getClass("NSPasteboard")` /
  `objc_getClass("NSString")`，注释说「AppKit 在运行期按名字查找」。
- 但 [platform/moon.pkg:9-11](../platform/moon.pkg#L9-L11) 只声明了两个 C stub，
  [platform/stub.c:34-46](../platform/stub.c#L34-L46) 也用 `objc_getClass` 取 `NSPasteboard`；
  全仓库没有任何 `-framework AppKit`、`NSApplicationLoad()` 或 `dlopen("AppKit")` 调用
  （`grep` 无匹配）。未加载 AppKit image 时 `objc_getClass` 返回 `NULL`，
  于是读写返回 `MTUCK_RC_NO_BACKEND`（`:196`、`:254`、`:262`），变更计数返回 0
  （`stub.c:37`），Mac 上 `change_token()` 永远是 `None`。
- 与此同时 [clipboard_backend.c:687-695](../platform/clipboard_backend.c#L687-L695) 仍无条件报告
  `native_kind() == "AppKit"`，[backend.mbt:109-111](../platform/backend.mbt#L109-L111) 直接
  `Ready(Native("AppKit"))`，[watch_cmd.mbt:75-81](../cli/watch_cmd.mbt#L75-L81) 探测通过，
  随后每次读写都失败。这会使「macOS 无额外依赖、FFI 直接调 AppKit」的申报书承诺落空。
- [check.yml:128-145](../.github/workflows/check.yml#L128-L145) 配了 macOS 真剪贴板冒烟，
  但未有运行记录，所以本条是代码层面的确定性推断，需在 macOS runner 上确认。
- 修复方向：链接 AppKit framework，或在首次 `objc_getClass` 前
  `dlopen("/System/Library/Frameworks/AppKit.framework/AppKit", RTLD_LAZY)` 并调用
  `NSApplicationLoad()`；加载失败时 `native_kind()` 不应再谎报 `AppKit`。

### 2. 带百分号编码账号密码的连接串被当成普通 DSN，明文输出 ⚠️ 中高

- [history/kind.mbt:312-329](../history/kind.mbt#L312-L329) 的 `has_userinfo()` 只认 `@` 前字面量 `:`，
  不处理 `%3A` 等 URL 编码；[kind.mbt:426-437](../history/kind.mbt#L426-L437) 因此把
  `postgres://admin%3Apass@db.example.com/prod` 判为 `dsn`、`is_secret=false`，
  列表 / `show` / `--json` 均输出原文。
- 本地构造历史文件实测：release 二进制的 `list --json` 对这条输出
  `"kind":"dsn","secret":false,"redacted":false`，明文含 `admin%3Apass`。
  这违反申报书 [项目申报书.md:26](项目申报书.md#L26)「带账号密码的连接串」默认打码的承诺。
- 测试缺口：[history/kind_wbtest.mbt:44-47](../history/kind_wbtest.mbt#L44-L47)、
  [89-95](../history/kind_wbtest.mbt#L89-L95)、[177-183](../history/kind_wbtest.mbt#L177-L183)
  只覆盖了字面量 `user:pass@`。
- 修复方向：在判断 userinfo 前对 userinfo 段做 percent-decode（至少把 `%3a` / `%3A`
  还原为 `:`），再跑现有 `has_userinfo()` 规则；补一条编码 DSN 的判定测试。

### 3. `watch` 单元测试依赖宿主平台，跨平台结果不确定 ⚠️ 中高

- [watch/watch.mbt:64-68](../watch/watch.mbt#L64-L68)：当 `change_token()` 为 `Some` 且传了
  `initial`，`last_text` 会被预置；[watch/watch.mbt:82-85](../watch/watch.mbt#L82-L85) 中 token
  未变化时直接 `Idle`，不再读剪贴板。
- 但 [watch/watch_wbtest.mbt:17-24](../watch/watch_wbtest.mbt#L17-L24)（传
  `initial=Some("a")` 后首轮期望 `Changed("a")`）和
  [113-119](../watch/watch_wbtest.mbt#L113-L119)（传 `initial=Some("刚复制的")` 后期望
  `Changed`）只在 Linux 成立：`stub.c:57` 返回 0 → `change_token()` 为 `None`。
  在 macOS / Windows 的 runner 上，若 `changeCount` / `GetClipboardSequenceNumber()` 非零，
  首轮 `poll()` 返回 `Idle`，这两条测试会失败。
- 反过来，唯一验证变更计数快路径的测试
  [watch_wbtest.mbt:122-135](../watch/watch_wbtest.mbt#L122-L135) 用
  `if @platform.change_token() is Some(_)` 守卫，在 Linux（含 CNB 与 ubuntu matrix）被静默跳过。
  申报书强调的 macOS / Windows 变更计数快路径因此没有可移植的单测覆盖。
- 修复方向：把 token 源也做成可注入依赖（如 `Watcher::new(..., token~)`），
  测试里用假计数器覆盖「有 token / 无 token」两条分支，去掉对宿主平台的依赖。

### 4. 错误去重会被 `Idle` 意外重置 ℹ️ 中低

- [watch/watch.mbt:110-138](../watch/watch.mbt#L110-L138) 注释承诺「只在错误状态切换时触发」，
  但 `Idle => reported = None`（`:128`）会把错误状态清掉。
- 现有测试 [watch_wbtest.mbt:178-205](../watch/watch_wbtest.mbt#L178-L205) 明确要求
  「成功恢复后再次出错要重新上报」，所以「成功清除去重状态」是有意设计；
  问题在于 `Ok(None)`（空剪贴板）也算 `Idle`，会被当成「已恢复」。
- 复现：后端连续 `Err("no clipboard")` → 中间读到空剪贴板 `Ok(None)` → 再次相同错误；
  用户会看到两条相同的 `读剪贴板失败`（[watch_cmd.mbt:172](../cli/watch_cmd.mbt#L172)）。
- 修复方向：区分「真正成功读到内容」与「空读 / 无变化」：`Changed` 和成功读到的
  `Ok(Some(...))` 才清 `reported`，`Ok(None)` 保持原错误状态。

### 5. SIGINT handler 安装失败被静默忽略 ℹ️ 中低

- [cli/watch_cmd.mbt:104](../cli/watch_cmd.mbt#L104) 用
  `@platform.install_stop_handler() |> ignore` 丢弃返回值；
  [platform/stub.c:15-26](../platform/stub.c#L15-L26) 在 `SIG_ERR` / `sigaction` 失败时返回 0。
- 此时 `stop_requested()` 永远为 false，Ctrl-C 走默认处理直接结束进程，
  [watch_cmd.mbt:202-205](../cli/watch_cmd.mbt#L202-L205) 的兜底落盘不会执行，
  且没有任何警告。
- 修复方向：安装失败时打印告警并继续（或返回非 0 让用户知道退出兜底不可用）。

### 6. X11 可用性探测可能接受已失效的 display ℹ️ 中低

- [platform/backend.mbt:184-187](../platform/backend.mbt#L184-L187) 把
  `/tmp/.X11-unix/X<n>` **或** `/tmp/.X11-unix/X<n>.lock` 任一存在视为服务器存活。
  X server 崩溃后 `.lock` 文件会残留，于是 [backend.mbt:144-150](../platform/backend.mbt#L144-L150)
  返回 `Ready(Xclip/Xsel)`，[watch_cmd.mbt:75-81](../cli/watch_cmd.mbt#L75-L81) 探测通过；
  真正读取时由 [clipboard_backend.c:331-462](../platform/clipboard_backend.c#L331-L462) 的超时机制
  兜住，用户看到的是轮询错误日志，而不是申报书要求的「启动前报错」。
- 相关：[backend.mbt:133-143](../platform/backend.mbt#L133-L143) 在 Wayland 会话里缺少
  `wl-clipboard` 时假定 XWayland 存在并回退到 `xclip`/`xsel`，同样没有验证。
- 修复方向：只在 socket 文件存在时认为可达；`.lock` 降级为提示而非判定依据；
  对 Wayland→X11 的回退做一次实际连通性探测。

---

## 二、文档与交付口径

### 7. README 的「默认安全」表述与存储模型矛盾 ✅ 已修正

- 原 [README.mbt.md:9](../README.mbt.md#L9) 写「识别出的密钥、Token、带口令的连接串会自动打码，
  **避免明文进历史文件**」，现改为「默认打码：终端输出与 `--json` 中打码；历史文件仍是明文，
  靠 0700 / 0600 权限保护」。
- 实际上密钥条目以原文落盘：[history/codec.mbt:58-76](../history/codec.mbt#L58-L76) 的
  `encode` 不按 `is_secret` 改写文本；[docs/internals.md:71-73](internals.md#L71-L73) 和
  [README.mbt.md:138-139](../README.mbt.md#L138-L139) 也明确说历史文件是明文、靠 0700/0600 保护；
  打码只发生在输出侧（[cli/json.mbt:51-58](../cli/json.mbt#L51-L58)、
  [cli/list_cmd.mbt:37-45](../cli/list_cmd.mbt#L37-L45)、
  [cli/record_cmd.mbt:25-32](../cli/record_cmd.mbt#L25-L32)）。
- 影响：原表述会使用户误以为磁盘安全，可能直接分享备份。现在与
  [docs/internals.md](internals.md#L69-L73) 的“明文落盘”说明一致。
  加密存储仍是路线图未完成项，不作为申报书要求。

### 8. `docs/commands.md` 对批量编号的说明自相矛盾 ℹ️ 中

- [docs/commands.md:101-102](commands.md#L101-L102) 先说
  `show` / `pin` / `unpin` / `rm`「只要求其中一个编号存在即可执行」，紧接着又说
  「只要有编号越界就以 `2` 结束」。
- 实现是**全量校验、任一越界整体失败且不写盘**：
  [cli/record_cmd.mbt:17-40](../cli/record_cmd.mbt#L17-L40)（show）、
  [66-76](../cli/record_cmd.mbt#L66-L76)（pin）、[122-132](../cli/record_cmd.mbt#L122-L132)（rm）；
  测试 [record_cmd_wbtest.mbt:68-76](../cli/record_cmd_wbtest.mbt#L68-L76) 与
  [82-91](../cli/record_cmd_wbtest.mbt#L82-L91) 也锁定了这一行为。
- 修复方向：删除第一句，统一为「所有编号都必须存在，否则退出 2 且不写盘」。

### 9. mooncakes.io 发布版本落后，且「可复用库」产物口径偏弱 ℹ️ 中

- 申报书 [项目申报书.md:9,37](项目申报书.md#L9-L37) 要求发布到 mooncakes.io。
  线上页面 `https://mooncakes.io/docs/SundayT1998/mtuck` 当前显示 latest **0.1.2**，
  而 [moon.mod:14](../moon.mod#L14) 与 [cli/cli.mbt:10](../cli/cli.mbt#L10) 已是 **0.1.5**。
  release 工作流只发布 GitHub Release 压缩包（
  [.github/workflows/release.yml:262-296](../.github/workflows/release.yml#L262-L296)），
  没有 mooncakes 发布步骤；按作者说明为手动处理。
- 申报书 [33-35](项目申报书.md#L33-L35) 称「可复用的 MoonBit 库」，但根包
  [pkg.generated.mbti](../pkg.generated.mbti#L1-L12) 没有导出任何公开值/类型，
  mooncakes 页面也以 CLI 工具呈现。可复用逻辑实际在 `history` / `watch` / `platform`
  子包中，申报书应据此澄清，或考虑把子包独立发布。

### 10. 一致性测试没有断言命令实际打印的 JSON 字节 ℹ️ 低

- [cli/stats_cmd_wbtest.mbt:43-56](../cli/stats_cmd_wbtest.mbt#L43-L56) 与
  [cli/list_cmd_wbtest.mbt:18-40](../cli/list_cmd_wbtest.mbt#L18-L40) 断言的是
  `json_stats` / `json_entries` 纯函数返回值，不是 `list --json` / `stats --json`
  命令真正写出的 stdout。
- 修复方向：增加通过 `run_inner` 捕获标准输出的端到端测试，至少覆盖一行 JSON 能被
  `@json.parse` 解析且 `redacted` / `kind` 字段一致。

---

## 三、CI / 工程遗留

- **CNB 仅 Linux**：[.cnb.yml:2-30](../.cnb.yml#L2-L30) 的 `moon-check` 只在 Linux Docker 里跑
  编译 / 检查 / 测试 / release 构建，没有 Windows / macOS / 剪贴板工具 / 图形会话；
  跨平台矩阵由 GitHub Actions 承担。[docs/development.md:25-26](development.md#L25-L26)
  已如实说明，不再是文档矛盾，但申报书「CI 确保质量」仍依赖未实跑的 Actions。
- **Windows 冒烟绕过 SIGINT 兜底**：[check.yml:147-172](../.github/workflows/check.yml#L147-L172)
  用 `Stop-Process -Force` 结束 `watch`，而 [platform/stub.c:15-25](../platform/stub.c#L15-L25)
  安装的是 SIGINT handler；注释称「兜底落盘仍然会写盘」与实际不符，实际依赖等待窗口内
  消费者已经写盘，未验证正常退出时的兜底路径。
- **Wayland job 不跑单测**：wayland-check 只跑 `moon update` + release 构建 + 冒烟
  （[check.yml:174-238](../.github/workflows/check.yml#L174-L238)），不跑
  `check` / `fmt` / `test`；Wayland 后端也没有可重复的单元测试。
- **容量硬编码**：1000 条 / 256 KiB 是常量（[history/store.mbt:17-21](../history/store.mbt#L17-L21)），
  全固定时可超上限且无告警。申报书未要求可配置，作为已知限制记录。
- **`clear --full` 语义 surprising**：[cli/args.mbt:137-141](../cli/args.mbt#L137-L141) 让
  `--include-pinned` 和 `-f` 都置 `full=true`，因此 `clear --full` 也会删除固定条目，
  而文档只把 `-f` 写作别名。建议保留 `--full` 只做「显示完整内容」，或明确记入文档。
- **`help` / 未知命令不校验选项**：[cli/args.mbt:169-184](../cli/args.mbt#L169-L184) 对
  `help` / `version` / 未知命令返回 `None`（不校验），`mtuck help --bogus` 仍打印帮助并返回 0；
  与真实命令的严格用法校验口径不一致。

---

## 四、路线图（非申报书要求）

[README.mbt.md:157-160](../README.mbt.md#L157-L160) 列为未完成：

- **图片**：记录剪贴板图片（PNG 原图落盘 + 终端内预览），`copy` 时写回图片；
- **模糊搜索 / 按类型筛选**（`mtuck list --kind url`）；
- **交互式选择界面**（配合 fzf 或内置 TUI）；
- **历史加密存储**：与已知限制呼应——密钥条目在 `history.tsv` 中明文落盘，只靠 0700/0600 权限保护。

---

## 五、建议修复顺序

1. **真实运行时正确性**：1（macOS AppKit 加载）、2（编码 DSN 打码）、
   3（watch 测试平台解耦）；
2. **用户可感知的 bug / 误导**：4（错误去重与空读）、5（SIGINT 安装失败）、
   6（X11 .lock 误判）、7（README 明文表述）、8（批量编号说明）；
3. **交付口径**：9（mooncakes 版本与库产物说明）、10（JSON stdout 断言）；
4. **工程收尾**：CNB / Windows 冒烟 / Wayland 单测、容量与 `clear --full`、路线图功能按赛事取舍。

---

## 验证限制

- `moon test --target native` 162/162 通过，但其中变更计数快路径在 Linux 上被跳过，
  且两条「启动瞬间内容」测试在 macOS / Windows 上存在平台依赖（见第 2 条）。
- CI / release 工作流与全部真剪贴板路径（Windows Win32、macOS AppKit、X11、Wayland）
  仅做静态核查，未在任何 runner 上实际运行；第 1、5 条需在真机环境验证。
- mooncakes.io 线上版本通过公开页面读取，可能滞后于作者手动发布操作。
