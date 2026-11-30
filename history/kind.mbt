///|
/// 剪贴板内容的类型判定结果。
/// `label` 用于 UI 简短说明，`is_secret` 决定会不会被打码。
pub(all) struct Kind {
  label : String
  is_secret : Bool
}

///|
let secret_kind : Kind = { label: "secret", is_secret: true, }

///|
let text_kind : Kind = { label: "text", is_secret: false, }

///|
fn lower_ascii(s : String) -> String {
  let out = StringBuilder()
  for c in s {
    if c >= 'A' && c <= 'Z' {
      out.write_char(Int32::unsafe_to_char(c.to_int() + 32))
    } else {
      out.write_char(c)
    }
  }
  out.to_string()
}

///|
fn starts_with_ci(s : StringView, prefix : String) -> Bool {
  let text = s.to_owned()
  if text.length() < prefix.length() {
    return false
  }
  lower_ascii(text[:prefix.length()].to_owned()) == prefix
}

///|
fn contains_any_ci(s : StringView, needles : Array[String]) -> Bool {
  let low = lower_ascii(s.to_owned())
  needles.any(fn(n) { low.contains(n) })
}

///|
/// 取 `scheme://...` 里小写化的 scheme，没有则返回空串。
fn scheme_of_token(token : StringView) -> String {
  let text = token.to_owned()
  match text.find("://") {
    Some(idx) => lower_ascii(text[:idx].to_owned())
    None =>
      // 只把已知的明文 scheme（`mailto:`）当作 URL；其他 `key:value`
      // 形式交给下面的关键词检查，避免把 `api_key:xxx` 误判成 DSN。
      if starts_with_ci(text, "mailto:") {
        "mailto"
      } else {
        ""
      }
  }
}

///|
fn sensitive_keywords() -> Array[String] {
  [
    "password", "passwd", "pwd", "secret", "token", "api_key", "apikey", "access_key",
    "private_key", "credential", "authorization", "bearer",
  ]
}

///|
/// 裸密钥的前缀特征。只按小写比较**前缀本身**，后面的格式另行校验，
/// 见 `has_secret_token`：`akia` / `sk-` 这类短前缀裸匹配会把
/// `https://example.com/akia_page`、`task-1` 之类整条打码。
fn secret_markers() -> Array[String] {
  [
    "bearer ", "sk-", "ghp_", "gho_", "ghs_", "github_pat_", "akia", "xoxb-", "xoxp-",
  ]
}

///|
fn is_lower(c : Char) -> Bool {
  c >= 'a' && c <= 'z'
}

///|
fn is_upper(c : Char) -> Bool {
  c >= 'A' && c <= 'Z'
}

///|
fn is_digit(c : Char) -> Bool {
  c >= '0' && c <= '9'
}

///|
fn is_letter(c : Char) -> Bool {
  is_lower(c) || is_upper(c)
}

///|
/// `s` 从 `at` 开始连续满足 `pred` 的字符数。
fn run_len(s : Array[Char], at : Int32, pred : (Char) -> Bool) -> Int32 {
  let mut n = 0
  while at + n < s.length() {
    let c = s[at + n]
    if !pred(c) {
      break
    }
    n = n + 1
  }
  n
}

///|
/// 关键词前缀之后允许的分隔符：`password`、`password=`、`password:`
/// 都算；`passwordless` 不算。值以引号开头时（`"password": "..."`、
/// `password='...'`）也认。
fn is_key_separator(c : Char) -> Bool {
  c == ' ' ||
  c == '\t' ||
  c == '=' ||
  c == ':' ||
  c == '"' ||
  c == '\'' ||
  c == '\\' ||
  c == ','
}

///|
/// `s[at..]` 是否像一段真正的密钥载荷：跳过开头的引号 / 等号后至少有
/// `min` 个非空白字符。`task-1`、`bearer test` 这种自然语言会被排除。
fn looks_like_payload(s : Array[Char], at : Int32, min : Int32) -> Bool {
  let mut pos = at
  while pos < s.length() {
    let c = s[pos]
    if c == '"' ||
      c == '\'' ||
      c == '=' ||
      c == ':' ||
      c == ',' ||
      c == ' ' ||
      c == '\t' {
      pos = pos + 1
    } else {
      break
    }
  }
  let mut n = 0
  while pos + n < s.length() {
    let c = s[pos + n]
    if c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '"' || c == '\'' {
      break
    }
    n = n + 1
  }
  n >= min
}

///|
/// 在 `at` 处检查一种裸密钥前缀，命中时返回 `true`。
///
/// 除前缀本身外还要求：
/// - 前缀前面不是字母或数字（`zhakia` 不算，`e.g. sk-...` 中空格后的 `sk-` 算）；
/// - 前缀后面是“更像密钥”的字符序列，而不是普通单词。
fn match_secret_marker(s : Array[Char], at : Int32, marker : String) -> Bool {
  if at > 0 {
    let prev = s[at - 1]
    if is_letter(prev) || is_digit(prev) {
      return false
    }
  }
  let after = at + marker.length()
  if marker == "bearer " {
    let t = at + 7
    if t >= s.length() {
      return false
    }
    let body = run_len(s, t, fn(c) {
      is_letter(c) || is_digit(c) || c == '_' || c == '-'
    })
    return body >= 20
  }
  if marker == "sk-" {
    // `sk-ant-...` / `sk-proj-...` 是一长串，`task-1`、`risk-free` 不是
    return looks_like_payload(s, after, 12)
  }
  if marker == "akia" {
    // AWS Access Key ID：`AKIA` + 16 位大写字母 / 数字
    let body = run_len(s, after, fn(c) { is_upper(c) || is_digit(c) })
    return body >= 16
  }
  if marker == "ghp_" ||
    marker == "gho_" ||
    marker == "ghs_" ||
    marker == "github_pat_" {
    return run_len(s, after, fn(c) { is_letter(c) || is_digit(c) }) >= 20
  }
  if marker == "xoxb-" || marker == "xoxp-" {
    // `xoxb-1234-5678-abcd`：前缀后一直到空白 / 引号为止，
    // 至少包含两段由 `-` 连接的字母数字
    let mut pos = after
    let mut segments = 0
    while pos < s.length() {
      let c = s[pos]
      if is_letter(c) || is_digit(c) {
        pos = pos + 1
        continue
      }
      let prev = s[pos - 1]
      if c == '-' && (is_letter(prev) || is_digit(prev)) {
        segments = segments + 1
        pos = pos + 1
        continue
      }
      break
    }
    return segments >= 2
  }

  false
}

///|
/// 文本里是否含有裸密钥前缀。匹配位置之外的部分不看，误判面比
/// “整段小写后找子串”小得多。
fn has_secret_token(text : String) -> Bool {
  let chars : Array[Char] = []
  for c in text {
    chars.push(c)
  }
  // 按值拷贝成 `Array[Char]`：直接用 `String` 的下标会得到 UTF-16 码元
  let markers : Array[Array[Char]] = secret_markers().map(fn(m) {
    let out : Array[Char] = []
    for c in m {
      out.push(c)
    }
    out
  })
  for i in 0..<chars.length() {
    if i > 0 && (is_letter(chars[i - 1]) || is_digit(chars[i - 1])) {
      continue
    }
    for marker in markers {
      if i + marker.length() > chars.length() {
        continue
      }
      // 逐个字符小写化后比较
      let mut same = true
      for k in 0..<marker.length() {
        let c = chars[i + k]
        let lower = if is_upper(c) {
          Int32::unsafe_to_char(c.to_int() + 32)
        } else {
          c
        }
        if lower != marker[k] {
          same = false
          break
        }
      }
      let prefix = StringBuilder()
      for c in marker {
        prefix.write_char(c)
      }
      if same && match_secret_marker(chars, i, prefix.to_string()) {
        return true
      }
    }
  }
  false
}

///|
/// 敏感关键词（`password`、`token` …）后面必须跟分隔符，不能是单词的一部分。
fn contains_keyword(s : String, keywords : Array[String]) -> Bool {
  let chars : Array[Char] = []
  for c in lower_ascii(s) {
    chars.push(c)
  }
  keywords.any(fn(k) {
    let needle : Array[Char] = []
    for c in k {
      needle.push(c)
    }
    let mut at = 0
    while at + needle.length() <= chars.length() {
      let mut same = true
      let mut i = 0
      while i < needle.length() {
        if chars[at + i] != needle[i] {
          same = false
          break
        }
        i = i + 1
      }
      if same {
        let after = at + needle.length()
        if after == chars.length() {
          return true
        }
        let next = chars[after]
        if is_key_separator(next) {
          return true
        }
      }
      at = at + 1
    }
    false
  })
}

///|
/// 把 URL 里的 `%XX` 还原成对应字符，只用于 userinfo 判定。
/// 只有形如 `%3A` / `%3a` 的百分号编码会被解码；其他内容原样保留。
/// 这样 `admin%3Apass@host` 也会被当作带口令的连接串。
fn decode_percent(s : String) -> String {
  let chars = s.to_array()
  let out = StringBuilder()
  let mut i = 0
  while i < chars.length() {
    if chars[i] == '%' && i + 2 < chars.length() {
      let hi = hex_value(chars[i + 1])
      let lo = hex_value(chars[i + 2])
      match (hi, lo) {
        (Some(h), Some(l)) => {
          out.write_char(Int32::unsafe_to_char(h * 16 + l))
          i = i + 3
          continue
        }
        _ => ()
      }
    }
    out.write_char(chars[i])
    i = i + 1
  }
  out.to_string()
}

///|
fn hex_value(c : Char) -> Int32? {
  if c >= '0' && c <= '9' {
    Some(c.to_int() - '0'.to_int())
  } else if c >= 'a' && c <= 'f' {
    Some(c.to_int() - 'a'.to_int() + 10)
  } else if c >= 'A' && c <= 'F' {
    Some(c.to_int() - 'A'.to_int() + 10)
  } else {
    None
  }
}

///|
/// `user:pass@` 形式的账号密码：`@` 前面同一段里要有冒号（含 `%3A` 编码）。
fn has_userinfo(s : StringView) -> Bool {
  let text = decode_percent(s.to_owned())
  let mut seg = StringBuilder()
  for c in text {
    if c == '@' {
      let part = seg.to_string()
      if part.contains(":") && !part.contains("/") {
        return true
      }
      seg = StringBuilder()
    } else if c == '/' {
      seg = StringBuilder()
    } else {
      seg.write_char(c)
    }
  }
  false
}

///|
/// 是否含有 `Authorization: Bearer <token>` / `Proxy-Authorization: ...` 头。
/// 头字段后必须有非空的 bearer 载荷；不要求载荷达到裸 `bearer ` 的 20 字符下限。
fn has_auth_header(text : String) -> Bool {
  let lines = text.split("\n")
  for line in lines {
    let colon = line.find(":")
    match colon {
      Some(idx) => {
        let name = lower_ascii(line[:idx].to_owned()).trim().to_owned()
        if name == "authorization" || name == "proxy-authorization" {
          let value = lower_ascii(line[idx + 1:].to_owned()).trim()
          if value.has_prefix("bearer ") && value[7:].trim().length() > 0 {
            return true
          }
        }
      }
      None => ()
    }
  }
  false
}

///|
/// 是否是 JWT：`eyJ` 前缀 + 恰好三段。对单行文本调用，多行由 `classify` 逐行处理。
fn is_jwt(s : String) -> Bool {
  starts_with_ci(s, "eyj") && s.split(".").count() == 3
}

///|
/// `secret: xxx` / `api_key: xxx` / `password: xxx` 这类冒号赋值。
/// 只认左值是单个词（无空白、长度合理）、右侧非空的行，避免误伤
/// `note: hello` 这种自然语言，以及 URL 的 `http://`（左值含 `//` 不是单词）。
fn has_colon_secret(s : String) -> Bool {
  let chars = s.to_array()
  let mut i = 0
  while i < chars.length() {
    let c = chars[i]
    if c == ':' {
      // 冒号左边必须是单词字符（含 `_`），且左边不能有空白
      let mut start = i
      while start > 0 {
        let p = chars[start - 1]
        if is_letter(p) || is_digit(p) || p == '_' {
          start = start - 1
        } else {
          break
        }
      }
      let key = if start < i { s[start:i].to_owned() } else { "" }
      if key.length() > 0 &&
        key.length() <= 32 &&
        contains_keyword(key, sensitive_keywords()) {
        // 右侧跳过空格 / 引号后要有内容，且左端紧邻冒号不能是空白
        let mut value = i + 1
        while value < chars.length() &&
              (
                chars[value] == ' ' ||
                chars[value] == '\t' ||
                chars[value] == '"' ||
                chars[value] == '\''
              ) {
          value = value + 1
        }
        if value < chars.length() && chars[value] != ' ' && chars[value] != '\t' {
          return true
        }
      }
    }
    i = i + 1
  }
  false
}

///|
/// 单行分类：URL / JWT / 私钥 / 密钥赋值等结构判定。
///
/// 按空白切词。带凭据的连接串可能出现在句中，不能只看第一个空格前的词。
fn split_words(line : String) -> Array[String] {
  let out = []
  let mut current = StringBuilder()
  for c in line {
    if c == ' ' || c == '\t' || c == '\r' || c == '\n' {
      let word = current.to_string()
      if !word.is_empty() {
        out.push(word)
        current = StringBuilder()
      }
    } else {
      current.write_char(c)
    }
  }
  let last = current.to_string()
  if !last.is_empty() {
    out.push(last)
  }
  out
}

///|
/// 单行分类：URL / JWT / 私钥 / 密钥赋值等结构判定。
fn classify_line(line : String) -> Kind {
  if contains_any_ci(line, ["-----begin", "private key"]) {
    return secret_kind
  }
  // 敏感子串优先于 URL / DSN 结构判定：`https://x/?token=...`、
  // `authorization: bearer ...`、裸 `sk-...` 都必须在打码范围内。
  if has_secret_token(line) ||
    contains_any_ci(line, ["token=", "token:", "password=", "passwd="]) {
    return secret_kind
  }
  // `Authorization: Bearer <token>` 头无论 token 长短都算密钥；
  // 裸 `bearer ` 的 20 字符下限只适用于没有头字段的自然语言文本。
  if has_auth_header(line) {
    return secret_kind
  }
  // `scheme://user:pass@host` 可能出现在句中，不只行首；逐个词检查
  for word in split_words(line) {
    let word_scheme = scheme_of_token(word)
    if word_scheme != "" && word.contains("://") && has_userinfo(word) {
      return secret_kind
    }
  }
  let first = match line.split(" ").next() {
    Some(w) => w
    None => line
  }
  let scheme = scheme_of_token(first)
  if scheme != "" {
    let plain : Array[String] = ["http", "https", "ftp", "file", "mailto"]
    if plain.contains(scheme) {
      return { label: "url", is_secret: false, }
    }
    return { label: "dsn", is_secret: false, }
  }
  if is_jwt(line) {
    return { label: "jwt", is_secret: true, }
  }
  match line.find("=") {
    Some(eq) if eq > 0 =>
      // 键名按单词匹配：`task=` 里的 `sk` 不算敏感键
      if contains_keyword(line[:eq].to_owned(), sensitive_keywords()) {
        return secret_kind
      }
    _ => ()
  }
  if has_colon_secret(line) {
    return secret_kind
  }
  text_kind
}

///|
/// 判定一段剪贴板文本的类型。多行文本逐行分类，任一行命中密钥就整条打码；
/// 否则保持旧规则：多行不做 URL / JWT 的整体结构判定。
pub fn classify(text : String) -> Kind {
  let trimmed = text.trim()
  if trimmed.is_empty() {
    return { label: "empty", is_secret: false, }
  }
  if !trimmed.contains("\n") {
    return classify_line(trimmed.to_owned())
  }
  // 私钥块仍然整段识别；JWT 与赋值按行扫描。
  if contains_any_ci(trimmed, ["-----begin", "private key"]) {
    return secret_kind
  }
  for line in trimmed.split("\n") {
    // 逐行再 trim：整段 trim 只去掉首尾空白，行首缩进会让 JWT / 赋值
    // 的前缀匹配落空（`note\n  eyJ…` 之前会被判成 text）。
    let kind = classify_line(line.trim().to_owned())
    if kind.is_secret {
      // 保留命中行的原始类型（`jwt` / `secret` / ...），让多行 JWT 与单行
      // JWT 在 list/stats 的统计口径一致；私钥块已在上面统一为 secret。
      return kind
    }
  }
  text_kind
}

///|
/// 打码：保留开头几个字符，其余用 `•` 覆盖，最多再显示 8 个点。
pub fn mask(text : String) -> String {
  let chars = text.to_array()
  let keep = if chars.length() <= 6 { 1 } else { 4 }
  let out = StringBuilder()
  for i in 0..<keep.min(chars.length()) {
    out.write_char(chars[i])
  }
  let hidden = (chars.length() - keep).min(8)
  for _ in 0..<hidden {
    out.write_char('•')
  }
  out.to_string()
}
