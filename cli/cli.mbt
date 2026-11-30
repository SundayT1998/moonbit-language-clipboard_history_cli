///|
/// `mtuck` 的命令行入口，供 `cmd/main` 这样的 shell 调用。
///
/// 所有命令共享一句话的定位：把系统剪贴板当成可回溯的时间线。
/// 参数错误、未知命令返回 2，对应文档里“用法错误”的退出码。

///|
/// CLI 显示的版本号。与 `moon.mod` 的 `version` 保持一致；修改版本时两处同步。
/// 注意：MoonBit 代码无法在运行时读取 `moon.mod`，所以这里用常量。
const VERSION : String = "0.1.10"

///|
/// 版本子命令打印的内容。拆出来供测试断言，避免只检查退出码而漏掉版本回归。
pub fn version_text() -> String {
  "mtuck \{VERSION}"
}

///|
/// 执行一条命令并返回退出码。`args` 含程序名（`@env.args()` 的返回值），
/// 由 `cmd/main` 的 `main` 交给 `@env.exit`。
pub async fn run(args : Array[String]) -> Int32 {
  let code = run_inner(args) catch {
    e => {
      eprintln("mtuck: \{e}")
      1
    }
  }
  code
}

///|
/// `run` 去掉“捕获异常”那层，便于测试。`watch` 的剪贴板读取器同样可以注入，
/// 测试用它喂一段固定文本，从而覆盖 `run` → 分发 → `watch` → 落盘的整条链路。
pub async fn run_inner(
  args : Array[String],
  read_clip~ : async () -> Result[String?, String] = fn() { read_clipboard() },
  print~ : (String) -> Unit = fn(s) { println(s) },
) -> Int32 {
  let argv : Array[String] = if args.is_empty() {
    []
  } else {
    args[1:].to_owned()
  }
  let parsed = match parse_args(argv) {
    Ok(parsed) => parsed
    Err(msg) => {
      eprintln(msg)
      return 2
    }
  }
  dispatch(parsed, read_clip~, print~)
}

///|
/// 按命令名分发。纯命令（help / version / 未知命令）可以脱离文件系统测试，
/// 其余命令各自读历史文件。`print` 由 `run_inner` 注入，便于端到端捕获 stdout。
async fn dispatch(
  parsed : Args,
  read_clip~ : async () -> Result[String?, String],
  print~ : (String) -> Unit,
) -> Int32 {
  match parsed.command {
    "help" | "--help" | "-h" | "" => {
      print_help(print~)
      0
    }
    "version" | "--version" => {
      print(version_text())
      0
    }
    "watch" => command_watch(parsed, read=read_clip, print~)
    "list" | "ls" => command_list(parsed, print~)
    "show" => command_show(parsed, print~)
    "copy" | "cp" => command_copy(parsed, print~)
    "pin" => command_pin(parsed, true, print~)
    "unpin" => command_pin(parsed, false, print~)
    "rm" | "remove" => command_remove(parsed, print~)
    "clear" => command_clear(parsed, print~)
    "stats" => command_stats(parsed, print~)
    other => {
      eprintln("未知命令 `\{other}`，试 `mtuck help`")
      2
    }
  }
}
