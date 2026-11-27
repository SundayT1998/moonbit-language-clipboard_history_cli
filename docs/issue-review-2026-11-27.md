# 项目问题复查记录（2026-11-27）

> 基线：`main` 最新提交 `0b08afa`，工作区干净。
> 工具链：`moon 0.1.20261126`、`moonc v1.0.0-rc1+3c0520448`。
> 标记说明：**实测**＝构造数据或真实运行二进制复现；**静态**＝读代码推断；**文档**＝文档与代码 / 实际输出不一致。

## 复查环境与构建状态

首次运行 `moon check` / `moon test` 失败：

```text
Failed to resolve registry dependency `moonbitlang/x` for module `SundayT1998/mtuck`: module was not found in the registry
```

原因是本机 mooncakes 索引缓存为空；执行 `moon update` 后依赖解析成功。CI 在 `check` 前都先跑 `moon update`，所以 CI 不受影响。但 [docs/development.md](development.md) 的本地自查命令没有提到新 clone 需要先 `moon update`，容易误导贡献者。

更新依赖后实测：

| 命令 | 结果 |
| --- | --- |
| `moon check --target native` | 通过，但有 1 条 unused-package 警告 |
| `moon fmt --check` | 通过 |
| `moon test --target native` | 通过，141/141 |
| `moon check --deny-warn --target native` | 失败：unused package |
| `moon test --deny-warn --target native` | 失败：unused package |

---

## 优先级总览

| # | 问题 | 级别 | 验证方式 | 状态 |
| --- | --- | --- | --- | --- |
| 1 | 历史文件读取失败被当成空历史，后续写盘会清空原历史 | 高 | 静态 | ✅ 已修复 |
| 2 | `watch` 退出前兜底落盘不可达；队列满时最后一条可能丢 | 高 | 静态 | ✅ 已修复 |
| 3 | Linux 剪贴板子进程的「2 秒硬超时」在读管道阶段不生效 | 高 | 静态 | ✅ 已修复 |
| 4 | 文档承诺的 `-1` 下标写法实际被参数解析拒绝 | 高 | 实测 | ✅ 已修复 |
| 5 | `MTUCK_DEBUG` 遗留调试输出未删除 | 中 | 静态 | ✅ 已修复 |
| 6 | `-q` 的取值以 `-` 开头时被 `check_options` 二次误判为选项 | 中 | 实测 | ✅ 已修复 |
| 7 | 类型判定与文档不符：`mailto:` 和短 `Authorization: Bearer` | 中 | 实测 | ✅ 已修复 |
| 8 | `moon.mod` 是 0.1.1，`mtuck version` 仍输出 0.1.0 | 中 | 实测 | ✅ 已修复 |
| 9 | `--deny-warn` 失败，与 `docs/issue.md` 第三轮记录矛盾 | 中 | 实测 | ✅ 已修复 |
| 10 | `save_to` 吞掉 `chmod` 失败，权限承诺无法保证 | 中 | 静态 | ✅ 已修复 |
| 11 | `stats` 的「类型分布」文档口径自相矛盾 | 低 | 实测 | ✅ 已修复 |
| 12 | README 的 `watch` 示例间隔与打码样式不准 | 低 | 静态 | ✅ 已修复 |
| 13 | 已记录的第 15 条「部分失败仍整体落盘」仍有残留 | 低 | 静态 | ✅ 已修复 |
| 14 | 提交材料项（mooncakes 账号 / Gitlink / 仓库地址）仍待确认 | 低 | 文档 | 已记录未修复 |

---

## 1. 历史文件读取失败被当成空历史

**位置**：[cli/store_io.mbt:120-126](../cli/store_io.mbt#L120-L126)

```moonbit
let raw = @fs.read_text(path) catch { _ => "" }
@history.decode(raw)
```

文件存在但读取失败（权限变化、临时 I/O 错误等）时，`load_from` 返回空历史。随后 `mtuck rm 0` / `pin` / `clear` 会基于空历史调用 `with_history` 并整体写回，原历史因此被清空；`watch` 启动时也会带着空历史运行，淘汰和去重结果都会错。

文件**不存在**时返回空历史是合理的，但「读失败」应作为错误处理，不能和「不存在」合并。

**修复建议**：先区分 `exists` 为 `false` 与 `read_text` 失败；后者返回 `Result`，让命令层报错并放弃写盘。

---

## 2. `watch` 退出前兜底落盘不可达，队列满时最后一条可能丢

**位置**：[cli/watch_cmd.mbt:93-94](../cli/watch_cmd.mbt#L93-L94)、[cli/watch_cmd.mbt:119-167](../cli/watch_cmd.mbt#L119-L167)

`watch_loop` 的回调恒返回 `true`（第 144 行），循环本身不会正常结束；源码里也没有 SIGINT 处理。用户按 Ctrl-C 时进程默认终止，第 94 行的 `save(saved)` 实际不会执行。

同时，第 139 行的 `queue.try_put` 在 `Blocking(1)` 队列满时返回失败被静默忽略。若最后一次复制发生在队列满的窗口内，之后没有新的复制来交付最新快照就退出，这条内存里的最新条目从未写盘。代码注释「退出前也一定有一次完整落盘」「内存里的条目一条不少」不成立。

**修复建议**：

- 注册 SIGINT / 退出清理，通知 `watch_loop` 退出、关闭并 join 消费任务，再执行最终 `save`；
- 或改用可覆盖的「待保存快照」槽位（始终保留最新内存状态），退出时无条件刷盘；
- 补一个白盒测试：队列满时连续 push 两条，验证退出后磁盘包含最后一条。

---

## 3. Linux 剪贴板子进程的硬超时对读管道无效

**位置**：[platform/clipboard_backend.c:377-404](../platform/clipboard_backend.c#L377-L404)、[docs/internals.md:109](../docs/internals.md#L109)

`collected != NULL` 分支在超时逻辑之前阻塞调用 `read(out_pipe[0], ...)`，直到子进程关闭 stdout 或写入超长内容。若 `wl-paste` / `xclip` 卡住且不关 stdout，父进程会永久阻塞，后面的 `waitpid` 超时循环（第 404 行起）永远到不了。文档却写「子进程 2 秒硬超时（服务器卡住不会一起拖死）」。

**修复建议**：用 `poll` / `select` 或非阻塞读实现读取阶段超时，超时后走现有的 `SIGTERM` → `SIGKILL` 清理路径。

---

## 4. `-1` 下标写法被参数解析拒绝

**位置**：[cli/args.mbt:130-134](../cli/args.mbt#L130-L134)、[cli/resolve.mbt:5](../cli/resolve.mbt#L5)、[docs/commands.md:36](../docs/commands.md#L36)

`resolve_indexes` 支持 `-1`，文档也列为「最新一条」的写法，但 `parse_args` 在选项解析阶段把所有以 `-` 开头的 token 当未知选项报错。实测：

```console
$ mtuck show -1
mtuck: 未知选项 `-1`（`--` 之后的内容按位置参数处理）
# 退出码 2

$ mtuck show -- -1
hello
# 退出码 0
```

现有测试只覆盖 `resolve_indexes(args_of(["-1"]))`，没有覆盖 `parse_args` → `dispatch` 的整条链路，所以回归没有被发现。

**修复建议**：在 `parse_args` 中把 `-1` / `last` / `latest` 作为位置参数放行（仅对接受下标的命令），并补一条 `run_inner(["mtuck", "show", "-1"])` 的测试。

---

## 5. 遗留调试代码

**位置**：[platform/clipboard.mbt:37-40](../platform/clipboard.mbt#L37-L40)

```moonbit
if @env.get_env_var("MTUCK_DEBUG") is Some(_) {
  // 临时排查用，提交前删掉
  println("debug: rc=\{code} slot=\{slot}")
}
```

注释明确写着「提交前删掉」但代码已合入 `main`。设置 `MTUCK_DEBUG` 时会把内部指针字节打到 stdout，污染 JSON 输出和脚本消费。

**修复建议**：删除这段代码；若确实需要调试开关，改走 stderr 并避免打印原始指针字节。

---

## 6. `-q` 的取值以 `-` 开头时被误判为选项

**位置**：[cli/args.mbt:179-190](../cli/args.mbt#L179-L190)、[cli/args.mbt:196-210](../cli/args.mbt#L196-L210)

`parse_args` 能正确把 `-q -hello` 的第二个 token 当查询词，但 `check_options` 通过 `option_names` 扫描全部 argv，不看哪些位置已被用作取值，于是把 `-hello` 当未知选项。实测：

```console
$ mtuck list -q -hello
mtuck: `list` 只支持 -n, --limit, ... ，收到 `-hello`
# 退出码 2
```

**修复建议**：`option_names` 跳过被选项消费的取值位置，或直接复用 `parse_args` 已记录的实际选项名。

---

## 7. 类型判定与文档不符

### 7.1 `mailto:` 被判为 `text`

**位置**：[history/kind.mbt:45-51](../history/kind.mbt#L45-L51)、[history/kind.mbt:353](../history/kind.mbt#L353)

`scheme_of_token` 只识别 `://` 形式，`mailto:foo@example.com` 返回的 scheme 为空，最终落到 `text`。但 [docs/internals.md:42](internals.md#L42) 明确把 `mailto:` 列为 `url`。实测 `list` 显示 `[text] mailto:foo@example.com`。

### 7.2 短的 `Authorization: Bearer` 头不判为密钥

**位置**：[history/kind.mbt:164-172](../history/kind.mbt#L164-L172)、[docs/internals.md:45](internals.md#L45)

裸 `bearer ` 要求载荷至少 20 个字符，而 `authorization:` 冒号形式不进入赋值关键词检查。实测 `authorization: bearer abc123` 显示 `[text]` 且原文可见，与文档「`authorization` / `bearer` 头算 secret」矛盾；长度 ≥20 的 `Bearer ...` 才会被打码。

**修复建议**：为 `scheme:` 形式（无 `//`）增加识别；对 `authorization: bearer ...` 使用独立的头字段判定，或把文档改成实际规则。

---

## 8. 版本号不一致

**位置**：[moon.mod:14](../moon.mod#L14)、[cli/cli.mbt:55](../cli/cli.mbt#L55)

`moon.mod` 是 `0.1.1`，但 `mtuck version` 仍打印 `mtuck 0.1.0`。现有测试只断言退出码为 0，没有断言输出内容。

**修复建议**：把版本号集中到一个常量 / 生成文件，发布时一起更新，并补一条输出断言。

---

## 9. `--deny-warn` 失败，与既有验收记录矛盾

**位置**：[cmd/main/moon.pkg:7](../cmd/main/moon.pkg#L7)、[docs/issue.md:319-320](issue.md#L319-L320)

`cmd/main/main.mbt` 只使用 `@env` 和 `@cli`，`moonbitlang/core/async` 是重构后遗留的 import。当前工具链给出 warning：

```text
Unused package 'moonbitlang/core/async'
```

`moon check --deny-warn` 与 `moon test --deny-warn` 均因此失败，但 `docs/issue.md` 第三轮记录称两者在干净 clone 上通过。两个 CI（`.github/workflows/check.yml` 与 `.cnb.yml`）都没有 `--deny-warn`，不会拦住这类回归。

**修复建议**：删除未使用的 import（及其 `allow-experimental-packages` 项，如不再需要）；若要维持 `--deny-warn` 的验收口径，把严格检查加入 CI。

---

## 10. `save_to` 吞掉 `chmod` 失败

**位置**：[cli/store_io.mbt:91-93](../cli/store_io.mbt#L91-L93)、[cli/store_io.mbt:106-108](../cli/store_io.mbt#L106-L108)

目录 0700、临时文件 0600 的收紧都写成 `catch { _ => () }`；`chmod` 失败时函数仍返回 `true`。文档 [docs/internals.md:66](internals.md#L66) 承诺「目录权限 0700、文件 0600」，实际可能不成立。

**修复建议**：`chmod` 失败时返回 `false` 并报告错误，或写盘后校验权限。

---

## 11. `stats` 的「类型分布」文档口径自相矛盾

**位置**：[cli/stats_cmd.mbt:50-55](../cli/stats_cmd.mbt#L50-L55)、[cli/json.mbt:64-72](../cli/json.mbt#L64-L72)、[README.mbt.md:105](README.mbt.md#L105)、[docs/commands.md:15](commands.md#L15)、[docs/issue.md:328-345](issue.md#L328-L345)

`stats` 实际会打印「类型分布」，`stats --json` 也输出 `kinds`；但 README 与 commands 的命令表已按 `docs/issue.md` 第 19 条删掉了这个描述，而 `docs/internals.md:38` 和 `docs/development.md:34` 又提到类型分布。第 19 条的结论与当前代码不符。

**修复建议**：统一为实际行为——在 README / commands 命令表恢复「类型分布」，并修正 `docs/issue.md` 第 19 条记录。

---

## 12. README 示例不准

**位置**：[README.mbt.md:85-89](README.mbt.md#L85-L89)

- 示例写「每 1000ms 检查一次」，实际默认间隔是 400ms（help 文本也写 400ms）；
- 示例 `ghp••••••••` 与 `mask()` 不一致：实际保留前 4 个字符再追加最多 8 个点，应为 `ghp_••••••••`。

**修复建议**：按实际输出更新示例。

---

## 13. 已记录但未修复：部分失败仍整体落盘

`docs/issue.md` 第 15 条仍有效：[cli/record_cmd.mbt:48-75](../cli/record_cmd.mbt#L48-L75)、[cli/record_cmd.mbt:78-118](../cli/record_cmd.mbt#L78-L118)。

`pin 1,9`（只有 2 条）会固定第 1 条并写盘后返回 2；`rm 0 0` 会删两条；`pin 0 0` 只切换一次却打印「已固定 2 条」。本次复查只是重新确认代码路径，不重复展开。

---

## 14. 提交材料项（非代码问题）

沿用 [docs/issue.md:354-363](issue.md#L354-L363) 的记录，尚未见到解决：

- mooncakes 命名空间 `SundayT1998` 是否确为参赛者账号；
- Gitlink 仓库此前返回 404；
- `moon.mod` 与 README 的 `repository` 指向 GitHub 镜像，CNB 主仓库地址只在 `CONTRIBUTING.md` 中列出。

本次复查未联网重新核验这些外部状态。

---

## 建议修复顺序

1. **1 / 2 / 3**：数据完整性和进程退出行为，优先处理；
2. **4 / 6 / 7**：用户可见的命令与分类错误，补端到端测试；
3. **9 / 5 / 8**：清理构建警告和版本 / 调试残留；
4. **10 / 11 / 12 / 13 / 14**：权限、文档口径与提交材料收尾。

## 修复进展（2026-11-27）

第 1～12 条已修复并合入本轮工作区，验证结果：

- `moon check --deny-warn --target native`：通过；
- `moon fmt --check`：通过；
- `moon test --deny-warn --target native`：149/149 通过；
- 实测 `show -1`、`list -q -hello`、版本号、`mailto:` 与短 Bearer 头的分类均符合预期。

第 13 条（部分失败仍整体落盘）本轮也已修复：`pin` / `rm` 会先全量校验所有编号，
有越界就整体失败且不写盘；重复编号去重处理，成功提示使用实际改动条数。

第 14 条（提交材料）非代码问题，本轮未处理。

### 关键改动

- `cli/store_io.mbt`：读历史失败返回 `Err`，写路径拒绝用空历史覆盖；`chmod` 失败不再吞掉。
- `cli/watch_cmd.mbt` / `watch/watch.mbt` / `platform/stub.c` / `platform/sys.mbt`：SIGINT 只置标志，轮询循环每轮检查停止请求；队列满时用 `latest` 兜底并在退出后完整落盘。
- `platform/clipboard_backend.c`：用 `poll()` + 单调时钟实现真正的子进程读管道超时。
- `cli/args.mbt`：`-1` 作为位置参数放行，选项取值位置不再被 `check_options` 误判。
- `history/kind.mbt`：识别 `mailto:` URL 与 `Authorization: Bearer` 头。
- 删除遗留 `MTUCK_DEBUG` 输出，统一版本号为 0.1.1，清理未使用 import，修正文档口径。
