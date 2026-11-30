///|
/// 测试夹具：多个命令的测试共用，集中放这里，避免各文件各造一份。
///
/// 造一份固定的历史：固定段一条，未固定段三条，时间戳是过去某个时刻。
/// 固定条目排在未固定段之前，所以 #0 是 "pinned note"，其后按最近使用顺序排列。
fn sample_history() -> @history.History {
  let h = @history.History::new()
  h.push("https://example.com/docs", 1_700_000_000_000L) |> ignore
  h.push("git status", 1_700_000_100_000L) |> ignore
  h.push("password=hunter2", 1_700_000_200_000L) |> ignore
  h.push("pinned note", 1_700_000_300_000L) |> ignore
  // 把最新一条固定；pin 会把它放进固定段，排在未固定条目之前
  h.pin(0)
  h
}

///|
/// 在下标集合里查某个文本是否被选中。
fn selected(history : @history.History, args : Args, text : String) -> Bool {
  select_with_count(history, args).0.any(fn(i) {
    match history.get(i) {
      Some(e) => e.text == text
      None => false
    }
  })
}

///|
/// 测试里读取历史：失败直接 abort，让测试代码保持简洁。
async fn load_expect(path : String) -> @history.History {
  match load_from(path) {
    Ok(h) => h
    Err(msg) => abort("读取历史失败：\{msg}")
  }
}

///|
/// 读-改-写：以给定路径为准（测试用临时目录，线上用默认路径）。
async fn with_history_at(
  path : String,
  action : async (@history.History) -> Unit,
) -> Unit {
  let history = match load_from(path) {
    Ok(h) => h
    Err(msg) => abort(msg)
  }
  action(history)
  let dir = path[:path.rev_find("/").unwrap_or(0)].to_owned()
  assert_true(save_to(history, path, dir))
}

///|
async fn with_tmp_history(f : async (String) -> Unit) -> Unit {
  // `tmpdir` 已经建好目录，不必再 mkdir
  let dir = @fs.tmpdir(prefix="mtuck-test-") catch { e => abort(e.to_string()) }
  let path = "\{dir}/history.tsv"
  assert_true(save_to(sample_history(), path, dir))
  f(path)
  @fs.remove(dir) catch {
    _ => ()
  }
}
