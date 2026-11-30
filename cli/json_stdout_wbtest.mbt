///|
/// 第 10 项缺口：断言 `list --json` / `stats --json` 命令**真正写到 stdout 的字节**，
/// 而不是 `json_entries` / `json_stats` 纯函数的返回值。
///
/// `run_inner` 接受注入的 `print` 回调；这里用它把每次“打印一行”收集到
/// StringBuilder，拼成与真实 stdout 完全相同的字节流（行间 `\n`，末尾 `\n`）。
/// 随后用 `@json.parse` 解析整段输出，并逐字段核对 `kind` / `redacted` / `secret`。

///|
/// 收集 `run_inner` 的所有 stdout 行，拼成真实 stdout 的形态（每行一个 `\n`）。
async fn capture_stdout(args : Array[String], path : String) -> (Int32, String) {
  // `run_inner` 内部走默认的 history_path() = $MTUCK_DIR/history.tsv；
  // 这里把 MTUCK_DIR 指到测试历史所在的目录。
  let dir = path[:path.rev_find("/").unwrap()].to_owned()
  let lines : Array[String] = []
  let code = with_env("MTUCK_DIR", Some(dir), async fn() {
    run_inner(args, print=fn(s) { lines.push(s) })
  })
  let out = StringBuilder()
  for line in lines {
    out.write_string(line)
    out.write_char('\n')
  }
  (code, out.to_string())
}

///|
/// 取捕获的 stdout 里的唯一一行 JSON 并解析；多于一行 / 没有 / 非法都算失败。
fn parse_stdout_json(line : String) -> @json.Json raise {
  let raw = line.trim(chars="\r\n")
  assert_true(raw != "", msg="stdout 没有输出任何内容")
  @json.parse(raw) catch {
    e => abort("stdout 不是合法 JSON: \{e}")
  }
}

///|
/// 从捕获的多行 stdout 中取唯一一行并解析。
fn parse_single_line(stdout : String) -> @json.Json raise {
  let lines = stdout.trim(chars="\n").split("\n").to_array()
  assert_eq(lines.length(), 1, msg="--json 应当只输出一行")
  parse_stdout_json(lines[0].to_owned())
}

///|
/// 从 JSON 对象里取一个 Bool 字段。
fn bool_field(obj : @json.Json, key : String) -> Bool {
  match obj {
    @json.Object(fields) =>
      match fields.get(key) {
        Some(@json.True) => true
        Some(@json.False) => false
        _ => abort("字段不是 Bool")
      }
    _ => abort("JSON 顶层不是对象")
  }
}

///|
/// 从 JSON 对象里取一个字符串字段。
fn string_field(obj : @json.Json, key : String) -> String {
  match obj {
    @json.Object(fields) =>
      match fields.get(key) {
        Some(@json.String(s)) => s
        _ => abort("字段不是字符串")
      }
    _ => abort("JSON 顶层不是对象")
  }
}

///|
/// `list --json`：普通文本不是密钥、不脱敏；密钥条目默认脱敏；`-f` 输出原文。
async test "run_inner list --json: stdout 是一行可解析 JSON，redacted/kind 正确" {
  with_tmp_history(async fn(path) {
    let (code, stdout) = capture_stdout(["mtuck", "list", "--json"], path)
    assert_eq(code, 0)
    let parsed = parse_single_line(stdout)
    match parsed {
      @json.Array(entries) => {
        assert_eq(entries.length(), 4)
        // sample_history: #0 pinned 普通文本、#1 secret、#2 text、#3 url
        let first = entries[0]
        assert_eq(string_field(first, "kind"), "text")
        assert_false(bool_field(first, "secret"))
        assert_false(bool_field(first, "redacted"))
        let secret = entries[1]
        assert_eq(string_field(secret, "kind"), "secret")
        assert_true(bool_field(secret, "secret"))
        assert_true(bool_field(secret, "redacted"))
        // 密钥原文不应出现在 stdout 里
        assert_false(stdout.contains("password=hunter2"))
      }
      _ => abort("list --json 的 stdout 不是 JSON 数组")
    }
  })
}

///|
async test "run_inner list --json -f: 密钥原文进入 stdout，redacted 变为 false" {
  with_tmp_history(async fn(path) {
    let (code, stdout) = capture_stdout(["mtuck", "list", "--json", "-f"], path)
    assert_eq(code, 0)
    let parsed = parse_single_line(stdout)
    match parsed {
      @json.Array(entries) => {
        let secret = entries[1]
        assert_eq(string_field(secret, "kind"), "secret")
        assert_true(bool_field(secret, "secret"))
        assert_false(bool_field(secret, "redacted"))
        assert_eq(string_field(secret, "text"), "password=hunter2")
      }
      _ => abort("list --json -f 的 stdout 不是 JSON 数组")
    }
  })
}

///|
/// `stats --json`：stdout 是单对象 JSON，secrets 计数与 list 的分类口径一致。
async test "run_inner stats --json: stdout 是一行可解析 JSON，分类与 list 一致" {
  with_tmp_history(async fn(path) {
    let (code, stdout) = capture_stdout(["mtuck", "stats", "--json"], path)
    assert_eq(code, 0)
    let parsed = parse_single_line(stdout)
    match parsed {
      @json.Object(fields) =>
        match fields.get("secret") {
          Some(@json.Number(n, ..)) => assert_eq(n, 1.0)
          _ => abort("stats --json 缺少 secret 计数")
        }
      _ => abort("stats --json 的 stdout 不是 JSON 对象")
    }
    // stats 输出的是真实存储路径，不是纯函数里随意传进去的值。
    // 不能用字符串包含来判断：Windows 上 path 里的反斜杠会被 JSON 转义成 `\\`。
    // 这里按 data_dir() 的规则重建期望值（capture_stdout 把 MTUCK_DIR 指到了 path 的目录）。
    let expected = "\{path[:path.rev_find("/").unwrap()].to_owned()}/history.tsv"
    assert_eq(string_field(parsed, "path"), expected)
  })
}

///|
/// 旧条目（kind=text, is_secret=0）会被 reclassify 成 secret：
/// 两条命令**实际打印的 stdout** 里 `kind` / `secret` / `redacted` 必须一致。
async test "run_inner: 旧条目经 list/stats --json 后的 stdout 分类一致" {
  path_roundtrip(async fn(path) {
    let dir = path[:path.rev_find("/").unwrap()].to_owned()
    @fs.mkdir(dir, recursive=true)
    @fs.write_text(
      path, "mtuck-history\t1\n1000\t1\t0\ttext\t0\tpassword=hunter2\n",
    )
    let (list_code, list_stdout) = capture_stdout(
      ["mtuck", "list", "--json"],
      path,
    )
    assert_eq(list_code, 0)
    let (stats_code, stats_stdout) = capture_stdout(
      ["mtuck", "stats", "--json"],
      path,
    )
    assert_eq(stats_code, 0)

    let list_json = parse_single_line(list_stdout)
    match list_json {
      @json.Array(entries) => {
        assert_eq(entries.length(), 1)
        let e = entries[0]
        assert_eq(string_field(e, "kind"), "secret")
        assert_true(bool_field(e, "secret"))
        assert_true(bool_field(e, "redacted"))
      }
      _ => abort("list --json 的 stdout 不是 JSON 数组")
    }
    let stats_json = parse_single_line(stats_stdout)
    match stats_json {
      @json.Object(fields) =>
        match fields.get("secret") {
          Some(@json.Number(n, ..)) => assert_eq(n, 1.0)
          _ => abort("stats --json 缺少 secret 计数")
        }
      _ => abort("stats --json 的 stdout 不是 JSON 对象")
    }
  })
}
