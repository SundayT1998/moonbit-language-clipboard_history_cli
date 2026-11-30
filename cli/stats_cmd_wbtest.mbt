///|
test "compute_stats: 条目、固定、密钥与类型分布" {
  let h = sample_history()
  let stats = compute_stats(h)
  assert_eq(stats.total, 4)
  assert_eq(stats.pinned, 1)
  assert_eq(stats.secrets, 1)
  assert_eq(stats.kinds.get("url"), Some(1))
  assert_eq(stats.kinds.get("secret"), Some(1))
  assert_eq(stats.kinds.get("text"), Some(2))
}

///|
test "compute_stats: 字符数与 UTF-8 字节数分开统计" {
  let h = @history.History::new()
  // 三个汉字：3 个字符、9 个 UTF-8 字节
  h.push("中文字", 1L) |> ignore
  let stats = compute_stats(h)
  assert_eq(stats.chars, 3)
  assert_eq(stats.bytes, 9)
}

///|
test "compute_stats: 空历史" {
  let stats = compute_stats(@history.History::new())
  assert_eq(stats.total, 0)
  assert_eq(stats.chars, 0)
  assert_eq(stats.bytes, 0)
  assert_true(stats.kinds.is_empty())
}

///|
/// 旧条目（`kind=text, is_secret=0`）按当前规则应重判为 `secret`；
/// `list` 与 `stats` 看到的分类必须一致。
async test "list / stats 对旧条目的分类口径一致" {
  path_roundtrip(async fn(path) {
    let dir = path[:path.rev_find("/").unwrap()].to_owned()
    @fs.mkdir(dir, recursive=true)
    @fs.write_text(
      path, "mtuck-history\t1\n1000\t1\t0\ttext\t0\tpassword=hunter2\n",
    )
    let list_args = { ..default_args("list"), json: true, }
    assert_eq(command_list(list_args, path~), 0)
    assert_eq(command_stats({ ..default_args("stats"), json: true, }, path~), 0)
    let history = load_from(path)
    assert_eq(history.len(), 1)
    assert_true(history.get(0).unwrap().is_secret)
    assert_eq(history.get(0).unwrap().kind_label, "secret")
    let stats = compute_stats(history)
    assert_eq(stats.kinds.get("secret"), Some(1))
    assert_eq(stats.secrets, 1)
  })
}
