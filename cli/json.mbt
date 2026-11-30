///|
/// JSON 字符串转义。
fn json_escape(s : String) -> String {
  let out = StringBuilder()
  for c in s {
    match c {
      '"' => out.write_string("\\\"")
      '\\' => out.write_string("\\\\")
      '\n' => out.write_string("\\n")
      '\r' => out.write_string("\\r")
      '\t' => out.write_string("\\t")
      _ =>
        if c.to_int() < 0x20 {
          let hex = "0123456789abcdef"
          let n = c.to_int()
          out.write_string("\\u00")
          out.write_char(hex[(n / 16) & 0xF].unsafe_to_char())
          out.write_char(hex[n & 0xF].unsafe_to_char())
        } else {
          out.write_char(c)
        }
    }
  }
  out.to_string()
}

///|
/// `list --json`：把选中的条目拼成 JSON 数组文本。返回字符串而不是直接打印，
/// 让命令只负责 I/O、测试可以直接断言字段（尤其是 `redacted`）。
fn json_entries(
  history : @history.History,
  indexes : Array[Int32],
  full~ : Bool,
) -> String {
  let out = StringBuilder()
  out.write_string("[")
  let mut first = true
  for idx in indexes {
    match history.get(idx) {
      None => ()
      Some(e) => {
        if !first {
          out.write_string(",")
        }
        first = false
        out.write_string("{\"index\":\{idx},\"ts\":\{e.ts},\"hits\":\{e.hits}")
        out.write_string(
          ",\"pinned\":\{e.pinned},\"kind\":\"\{json_escape(e.kind_label)}\"",
        )
        out.write_string(",\"secret\":\{e.is_secret}")
        // 与列表视图一致：密钥默认打码，`-f` 才输出原文
        let text = if e.is_secret && !full {
          @history.mask(@history.summary(e.text, 24))
        } else {
          e.text
        }
        out.write_string(",\"redacted\":\{(e.is_secret && !full)}")
        out.write_string(",\"text\":\"\{json_escape(text)}\"}")
      }
    }
  }
  out.write_string("]")
  out.to_string()
}

///|
/// `stats --json`：条目规模、类型分布和存储路径。返回字符串供测试直接断言。
fn json_stats(stats : Stats, path : String) -> String {
  let out = StringBuilder()
  out.write_string("{\"total\":\{stats.total}")
  out.write_string(",\"pinned\":\{stats.pinned},\"secret\":\{stats.secrets}")
  out.write_string(",\"chars\":\{stats.chars}")
  out.write_string(",\"bytes\":\{stats.bytes}")
  out.write_string(",\"path\":\"\{json_escape(path)}\"")
  out.write_string(",\"kinds\":{")
  let mut first = true
  for k, v in stats.kinds {
    if !first {
      out.write_string(",")
    }
    first = false
    out.write_string("\"\{json_escape(k)}\":\{v}")
  }
  out.write_string("}}")
  out.to_string()
}

///|
test "json_escape 控制字符" {
  let esc = json_escape
  assert_eq(esc("a\u{01}").length(), 7)
  assert_eq(esc("a\u{01}"), "a" + "\\u0001")
  assert_eq(esc("a\u{00}"), "a" + "\\u0000")
  assert_eq(esc("a\u{09}"), "a" + "\\t")
  assert_eq(esc("a\u{0f}"), "a" + "\\u000f")
  assert_eq(esc("b\u{1f}c"), "b" + "\\u001f" + "c")
  assert_eq(esc("q\"\\\n\r\t"), "q" + "\\\"" + "\\\\" + "\\n" + "\\r" + "\\t")
}

///|
/// `kind` 来自磁盘文件，已经过 decode 白名单校验；这里仍对输出做 escape，
/// 保证即使有人绕过 decode 直接构造带引号的 Entry，JSON 也不会被注入破坏。
test "json_entries 对 kind 做转义，输出是合法 JSON" {
  let history = @history.History::new()
  history.entries.push({
    text: "hello",
    ts: 1L,
    hits: 1,
    pinned: false,
    kind_label: "te\"xt",
    is_secret: false,
  })
  let output = json_entries(history, [0], full=false)
  assert_true(output.contains("\"te\\\"xt\""))
  // 用核心库 JSON parser 验证整段能被解析
  let parsed = @json.parse(output) catch { e => abort(e.to_string()) }
  match parsed {
    @json.Array(_) => ()
    _ => abort("list --json 输出不是 JSON 数组")
  }
}
