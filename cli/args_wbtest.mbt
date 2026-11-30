///|
test "parse_args 正常解析" {
  let args = parse_args(["list", "-n", "5", "-f", "--json"])
  assert_true(args is Ok(a) && a.limit == 5 && a.full && a.json)
  let args2 = parse_args(["list", "--query"])
  assert_true(args2 is Err(_))
}

///|
test "parse_args 拒绝非法或缺失的取值" {
  assert_true(
    parse_args(["list", "-n", "abc"]) is Err(msg) && msg.contains("abc"),
  )
  assert_true(parse_args(["list", "-n"]) is Err(_))
  assert_true(parse_args(["list", "-n", "-5"]) is Err(_))
  assert_true(parse_args(["list", "-q"]) is Err(_))
  // 合法取值不受影响
  assert_true(parse_args(["list", "-n", "0"]) is Ok(a) && a.limit == 0)
}

///|
test "watch 间隔用独立选项，不再与 -n 冲突" {
  // `-n` 不属于 watch，按命令校验拒绝，而不是静默吞掉
  assert_true(parse_args(["watch", "-n", "5"]) is Err(_))
  assert_true(
    parse_args(["watch", "--interval", "100"]) is Ok(a) &&
    a.interval is Some(100),
  )
  assert_true(parse_args(["watch", "-i", "0"]) is Err(_))
  assert_true(parse_args(["watch", "-i", "abc"]) is Err(_))
}

///|
fn ok(argv : Array[String]) -> Args {
  match parse_args(argv) {
    Ok(a) => a
    Err(msg) => abort("预期解析成功，实际报错: \{msg}")
  }
}

///|
test "parse_args 默认值" {
  let a = ok(["list"])
  assert_eq(a.command, "list")
  assert_eq(a.limit, 20)
  assert_false(a.full)
  assert_false(a.pinned_only)
  assert_true(a.query is None)
  assert_false(a.json)
  assert_true(a.interval is None)
  assert_true(a.positional.is_empty())
  // 没有参数时命令为空串，main 会打印帮助
  assert_eq(ok([]).command, "")
}

///|
test "parse_args 支持 --opt=value 写法" {
  assert_eq(ok(["list", "--limit=7"]).limit, 7)
  assert_eq(ok(["list", "--query=foo bar"]).query, Some("foo bar"))
  assert_eq(ok(["watch", "--interval=250"]).interval, Some(250))
  // 空值也按“给了取值”处理，由各选项自己校验
  assert_true(parse_args(["list", "--limit="]) is Err(_))
  assert_eq(ok(["list", "--query="]).query, Some(""))
}

///|
test "parse_args 拒绝给不带取值的选项塞值" {
  assert_true(
    parse_args(["list", "--full=1"]) is Err(msg) && msg.contains("--full"),
  )
  assert_true(parse_args(["list", "--json=x"]) is Err(_))
}

///|
test "parse_args 收集位置参数并保留顺序" {
  let a = ok(["rm", "1", "3-5", "7,8"])
  assert_eq(a.positional, ["1", "3-5", "7,8"])
}

///|
test "parse_args 允许 -1 作为最新一条的下标" {
  let a = ok(["show", "-1"])
  assert_eq(a.positional, ["-1"])
}

///|
test "parse_args 不把 -q 的取值误判成选项" {
  // 以 `-` 开头的值要用内联写法传；分开写会被当作下一个选项
  let a = ok(["list", "--query=-secret"])
  assert_eq(a.query, Some("-secret"))
  assert_true(parse_args(["list", "-q", "-secret"]) is Err(_))
}

///|
test "parse_args 把 -- 之后的内容都当作位置参数" {
  let a = ok(["rm", "--", "-n", "-1"])
  // `-n` 不再被当成选项，原样进位置参数
  assert_eq(a.positional, ["-n", "-1"])
  assert_eq(a.limit, 20)
}

///|
test "parse_args 不把 -- 当作选项取值" {
  // `-q --` 报缺少取值，不把分隔符吞成查询词；后面的 --json 也不会被误解析
  assert_true(
    parse_args(["list", "-q", "--"]) is Err(msg) && msg.contains("取值"),
  )
  assert_true(parse_args(["list", "-q", "--", "--json"]) is Err(_))
  assert_true(parse_args(["list", "-n", "--"]) is Err(_))
  // 真正的位置参数分隔符仍然有效
  let a = ok(["rm", "--", "-n"])
  assert_eq(a.positional, ["-n"])
}

///|
test "parse_args 拒绝未知选项，单个 - 仍当位置参数" {
  // 拼错的选项按用法错误处理，退出码与其他用法错误一致（2）
  assert_true(
    parse_args(["list", "--wat"]) is Err(msg) && msg.contains("--wat"),
  )
  assert_true(parse_args(["list", "-n5"]) is Err(_))
  let a = ok(["list", "-"])
  // `-` 习惯上表示 stdin，当位置参数处理
  assert_eq(a.positional, ["-"])
}

///|
test "parse_args 按命令校验选项" {
  // watch 只认 -i / --interval
  assert_true(parse_args(["watch", "-q", "foo"]) is Err(_))
  assert_true(parse_args(["watch", "--json"]) is Err(_))
  assert_true(ok(["watch", "-i", "100"]).interval is Some(100))
  // clear 认 -f 与 --include-pinned（同一语义）
  assert_true(parse_args(["clear", "--json"]) is Err(_))
  assert_true(ok(["clear", "-f"]).full)
  assert_true(ok(["clear", "--include-pinned"]).full)
  assert_true(parse_args(["list", "--include-pinned"]) is Err(_))
  // list 的组合都认得
  assert_true(
    parse_args(["list", "-n", "5", "-f", "-p", "-q", "x", "--json"]) is Ok(_),
  )
  // stats 只认 --json
  assert_true(parse_args(["stats", "-n", "3"]) is Err(_))
  // 不需要选项的命令
  assert_true(parse_args(["copy", "-f", "0"]) is Err(_))
  assert_true(parse_args(["rm", "0", "1-3"]) is Ok(_))
  // `--` 之后的 -n 是位置参数，不算选项
  assert_true(parse_args(["rm", "--", "-n"]) is Ok(_))
}

///|
test "parse_args 对 help / version / 未知命令也校验选项" {
  assert_true(parse_args(["help", "--bogus"]) is Err(_))
  assert_true(parse_args(["version", "-f"]) is Err(_))
  assert_true(parse_args(["frobnicate", "--json"]) is Err(_))
  // 命令本身写成 --help / -h / --version 仍然合法
  assert_true(parse_args(["--help"]) is Ok(_))
  assert_true(parse_args(["-h"]) is Ok(_))
  assert_true(parse_args(["--version"]) is Ok(_))
}

///|
test "parse_args 组合短选项" {
  let a = ok(["list", "-f", "-p", "-q", "abc", "-n", "3"])
  assert_true(a.full)
  assert_true(a.pinned_only)
  assert_eq(a.query, Some("abc"))
  assert_eq(a.limit, 3)
}

///|
test "parse_args 的间隔上限" {
  assert_eq(ok(["watch", "-i", "60000"]).interval, Some(60000))
  assert_true(parse_args(["watch", "-i", "60001"]) is Err(_))
  assert_true(parse_args(["watch", "-i", "-1"]) is Err(_))
}

///|
test "parse_args 不支持短选项与取值粘连" {
  // `-n5` 整体是未知选项，直接报错，不会误读成 `-n 5`
  assert_true(parse_args(["list", "-n5"]) is Err(_))
}

///|
test "parse_args 不把下一个选项当成取值吞掉" {
  // `-q -p` 应报缺值，而不是把 `-p` 当搜索词静默按过滤执行
  assert_true(
    parse_args(["list", "-q", "-p"]) is Err(msg) && msg.contains("取值"),
  )
  assert_true(parse_args(["list", "--query", "--json"]) is Err(_))
  assert_true(parse_args(["list", "-n", "--json"]) is Err(_))
  assert_true(parse_args(["watch", "-i", "-f"]) is Err(_))
  // 用内联写法仍可传以 - 开头的值
  assert_eq(ok(["list", "--query=-secret"]).query, Some("-secret"))
  assert_true(parse_args(["list", "-q", "-secret"]) is Err(_))
}
