///|
/// `list` 命令本身的退出码与边界行为。过滤 / 截断 / 提示文案的纯逻辑在
/// `list_select_wbtest.mbt`；这里走 `command_list`，把历史文件路径和“现在”
/// 都注入进去，不碰进程环境变量。
async fn list_at(path : String, args : Args) -> Int32 {
  command_list(args, path~, now=1_700_000_400_000L)
}

///|
async test "command_list: 正常列出返回 0" {
  with_tmp_history(async fn(path) {
    assert_eq(list_at(path, default_args("list")), 0)
    assert_eq(list_at(path, { ..default_args("list"), json: true, }), 0)
  })
}

///|
test "list --json: redacted 只对密钥生效，-f 输出原文" {
  let history = sample_history()
  // sample_history 的最新一条是固定普通文本 #0，密钥在 #1。
  let indexes = [0, 1]
  let redacted = json_entries(history, indexes, full=false)
  assert_true(
    redacted.contains(
      "\"index\":1,\"ts\":1700000200000,\"hits\":1,\"pinned\":false,\"kind\":\"secret\",\"secret\":true,\"redacted\":true",
    ),
  )
  assert_true(
    redacted.contains("\"index\":0") && redacted.contains("\"redacted\":false"),
  )
  let full = json_entries(history, indexes, full=true)
  assert_true(
    full.contains(
      "\"kind\":\"secret\",\"secret\":true,\"redacted\":false,\"text\":\"password=hunter2\"",
    ),
  )
  assert_true(
    full.contains("\"index\":0") && full.contains("\"redacted\":false"),
  )
}

///|
async test "command_list: 历史文件读失败返回 1，不当成空历史" {
  path_roundtrip(async fn(path) {
    let dir = path[:path.rev_find("/").unwrap()].to_owned()
    @fs.mkdir(dir, recursive=true)
    @fs.mkdir(path) // 目录挡在文件路径上，读失败
    assert_eq(list_at(path, default_args("list")), 1)
    assert_eq(list_at(path, { ..default_args("list"), json: true, }), 1)
  })
}

///|
async test "command_list: 没有匹配仍返回 0，空历史也一样" {
  with_tmp_history(async fn(path) {
    let args = { ..default_args("list"), query: Some("nope"), }
    assert_eq(list_at(path, args), 0)
  })
  // 文件不存在：当成空历史，不是错误
  let dir = @fs.tmpdir(prefix="mtuck-test-") catch { e => abort(e.to_string()) }
  let path = "\{dir}/absent/history.tsv"
  assert_eq(list_at(path, default_args("list")), 0)
  @fs.remove(dir) catch {
    _ => ()
  }
}
