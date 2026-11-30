# 开发指南

## 常用命令

```bash
moon update                 # 首次 clone 后先更新依赖索引
moon check --target native   # 类型检查
moon test --target native    # 跑测试（最后一行的 Total tests 是当前数量）
moon fmt                     # 格式化
moon info                    # 更新 .mbti 接口文件，检查对外 API 是否变化
```

提交前建议启用仓库自带的 hook：

```bash
git config core.hooksPath .githooks   # 每次 commit 自动 moon check
```

CI 在 [`.github/workflows/check.yml`](../.github/workflows/check.yml) 与 [`.cnb.yml`](../.cnb.yml)：
`moon check` → `moon fmt --check` → `moon test` → `moon build --release`。
GitHub Actions 按 `ubuntu-latest` / `macos-latest` / `windows-latest` 矩阵跑（Windows 用 MSVC
准备 `cl.exe`，并在真剪贴板上做 `Set-Clipboard` / `Get-Clipboard` 冒烟）；
Linux 用 Xvfb + `xclip` 跑 X11 冒烟，另有独立 job 用 `weston --backend=headless-backend.so`
+ `wl-clipboard` 跑 Wayland 冒烟；macOS 用 `osascript`。
CNB 的 `moon-check` 目前只在 Linux Docker 里跑编译 / 检查 / 测试 / release 构建；
跨平台矩阵与真剪贴板冒烟由 GitHub Actions 负责。
首次 clone 记得先跑 `moon update`，否则依赖解析会失败（本机 registry 缓存为空时尤其如此）。

发布走 [`.github/workflows/release.yml`](../.github/workflows/release.yml)：
可以在 Actions 页手动触发（填写已存在的 `vX.Y.Z` tag，并可选择草稿发布），
推送 `v*` tag 也会自动触发。工作流会为 Linux（amd64 / arm64）、macOS（Intel / Apple Silicon）、
Windows（amd64）各自构建 release 二进制，打包成 `mtuck-<平台>.tar.gz` / `.zip`，
生成 `CHECKSUMS.txt`，最后上传到对应 tag 的 GitHub Release。

## 项目结构

```
.
├── cmd/main/            # 可执行外壳：只有 main.mbt，把 @env.args() 交给 cli
├── cli/                 # 命令行层：参数解析、各子命令、终端展示、文件读写
│   ├── cli.mbt          #   入口 run / run_inner、命令分发
│   ├── args.mbt         #   命令行解析与 help
│   ├── resolve.mbt      #   "last" / "1,3" / "2-5" 下标解析
│   ├── store_io.mbt     #   历史文件路径与安全落盘
│   ├── list_cmd.mbt     #   list：过滤、截断、底部提示、行渲染
│   ├── watch_cmd.mbt    #   watch（轮询 / 落盘双任务）与 copy
│   ├── record_cmd.mbt   #   show / pin / unpin / rm / clear
│   ├── stats_cmd.mbt    #   stats：规模统计与类型分布
│   ├── time_fmt.mbt     #   相对时间、毫秒时间戳
│   ├── json.mbt         #   JSON 转义与 list / stats 的 JSON 输出
│   └── test_fixtures_wbtest.mbt  # 多个测试文件共用的夹具
├── history/             # 纯逻辑，无 I/O：可任意后端测试
│   ├── store.mbt        #   History 模型：去重、固定、上限淘汰、重判密钥
│   ├── kind.mbt         #   类型判定与打码
│   └── codec.mbt        #   TSV 编解码
├── watch/           # 事件源：剪贴板轮询器 + 变更计数快路径
└── platform/        # 平台小能力：macOS/Windows 原生变更计数（C stub）
```

依赖关系单向：`cmd/main` → `cli` → `watch` / `history`，`watch` → `platform`；
`history` 不依赖任何 I/O。

### 为什么入口与命令行层分成两个包

Go 生态里常见 `cmd/<程序>/main.go` 只有十几行、真正的命令都在
`internal/` 或 `pkg/cmd/` 里（`gh` 的 `cmd/gh/main.go` 只转交给
`internal/ghcmd`），MoonBit 这边没有 `internal` 的可见性限制，对应的是：

- `cmd/main` 是 `executable` 包，**不能**被子包依赖，也不适合放逻辑；
  它只保留 `main.mbt`，内容就是 `@env.exit(@cli.run(@env.args()))`。
- `cli` 是普通库包，`_wbtest.mbt` 可以直接测 `run` / `run_inner` /
  `command_*` 的返回值，不用在分发里加“测试时不退出”的分支。
- 依赖注入在模块边界上：历史文件路径（`path~`）、当前时间（`now~`）、
  剪贴板读取（`read~`）都是带默认值的具名参数，测试传假实现即可。

`cli` 内部按职责分文件：新增一个子命令就加一个 `<命令>_cmd.mbt` 和配套的
`<命令>_cmd_wbtest.mbt`。能在 `history` 里表达成模型行为的逻辑（如
`History::reclassify`）就下沉过去，`cli` 只留 I/O 和终端展示；参数解析
（`args.mbt` / `resolve.mbt`）保持纯函数，不碰文件。

## 测试策略

`history` 与 `watch` 都是纯逻辑，用假读取器与构造数据覆盖；
平台相关的原生变更计数与剪贴板 FFI 由 GitHub Actions 的四平台真剪贴板冒烟覆盖，
不在 `moon test` 里跑。
`cli` 的测试按文件对应：夹具放 `test_fixtures_wbtest.mbt`，
跨文件共用的历史样本统一从那里取；`entry_wbtest.mbt` 覆盖
`run_inner` 的整条链路（解析 → 分发 → 退出码）。

---

[← 返回 README](../README.mbt.md)
