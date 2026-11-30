///|
async test "with_history_at: 读-改-写三步" {
  with_tmp_history(async fn(path) {
    with_history_at(path, fn(h) {
      h.push("newest", 1_700_000_400_000L) |> ignore
    })
    let back = load_expect(path)
    assert_eq(back.len(), 5)
    // 固定条目始终在顶部，新条目插在固定段之后
    assert_eq(back.get(0).unwrap().text, "pinned note")
    assert_eq(back.get(1).unwrap().text, "newest")
    // 再改一次，确认是读-改-写而不是覆盖：取消固定后移到未固定段顶部
    with_history_at(path, fn(h) {
      match h.search("pinned note").get(0) {
        Some(i) => h.unpin(i)
        None => ()
      }
    })
    let back2 = load_expect(path)
    assert_eq(back2.len(), 5)
    assert_false(back2.get(0).unwrap().pinned)
  })
}

///|
async test "删除多条：降序删除不会错位" {
  with_tmp_history(async fn(path) {
    // 模拟 `rm 0 2`：先删大的下标
    with_history_at(path, fn(h) {
      let sorted = [0, 2]
      sorted.sort_by(fn(a, b) { b.compare(a) })
      for idx in sorted {
        h.remove_at(idx)
      }
    })
    let back = load_expect(path)
    assert_eq(back.len(), 2)
    // 原顺序是 [pinned note, password=hunter2, git status, URL]，
    // 删掉 #0 和 #2 之后剩 #1 和 #3
    assert_eq(back.get(0).unwrap().text, "password=hunter2")
    assert_eq(back.get(1).unwrap().text, "https://example.com/docs")
  })
}

///|
async test "clear: 默认保留固定条目，-f 全清" {
  with_tmp_history(async fn(path) {
    with_history_at(path, fn(h) { h.clear(keep_pinned=true) })
    let back = load_expect(path)
    assert_eq(back.len(), 1)
    assert_true(back.get(0).unwrap().pinned)
    with_history_at(path, fn(h) { h.clear(keep_pinned=false) })
    assert_true(load_expect(path).is_empty())
  })
}

///|
async test "保存再读取后分类信息还在，密钥仍被打码" {
  with_tmp_history(async fn(path) {
    let back = load_expect(path)
    back.reclassify()
    let secret = back.search("password=hunter2").get(0).unwrap()
    let e = back.get(secret).unwrap()
    assert_true(e.is_secret)
    assert_false(@history.mask(e.text).contains("hunter2"))
    assert_true(@history.mask(e.text).has_prefix("pass"))
  })
}

///|
async test "pin 部分编号越界时整体失败，不写盘" {
  with_tmp_history(async fn(path) {
    let before = @fs.read_text(path)
    let args = { ..default_args("pin"), positional: ["1", "9"], }
    assert_eq(command_pin(args, true, path~), 2)
    assert_eq(@fs.read_text(path), before)
  })
}

///|
async test "rm 重复编号只删一条；越界时不写盘" {
  with_tmp_history(async fn(path) {
    let twice = { ..default_args("rm"), positional: ["0", "0"], }
    assert_eq(command_remove(twice, path~), 0)
    assert_eq(load_expect(path).len(), 3)

    let before = @fs.read_text(path)
    let missing = { ..default_args("rm"), positional: ["0", "9"], }
    assert_eq(command_remove(missing, path~), 2)
    assert_eq(@fs.read_text(path), before)
  })
}

///|
async test "pin 对已固定条目重复操作不虚报数量" {
  with_tmp_history(async fn(path) {
    let args = { ..default_args("pin"), positional: ["0", "0"], }
    // #0 已是固定条目，重复 pin 不算新增
    assert_eq(command_pin(args, true, path~), 0)
  })
}

///|
async test "pin 把条目移到列表顶部，unpin 移到未固定段顶部" {
  with_tmp_history(async fn(path) {
    // 夹具固定段：pinned note(#0)；未固定段：password(#1)、git(#2)、URL(#3)
    let pin_args = { ..default_args("pin"), positional: ["2"], }
    assert_eq(command_pin(pin_args, true, path~), 0)
    let after_pin = load_expect(path)
    assert_eq(after_pin.get(0).unwrap().text, "pinned note")
    assert_eq(after_pin.get(1).unwrap().text, "git status")
    assert_true(after_pin.get(0).unwrap().pinned)
    assert_true(after_pin.get(1).unwrap().pinned)

    // 取消固定最旧的固定条目，它应落在未固定段顶部
    let unpin_args = { ..default_args("unpin"), positional: ["0"], }
    assert_eq(command_pin(unpin_args, false, path~), 0)
    let after_unpin = load_expect(path)
    assert_eq(after_unpin.get(0).unwrap().text, "git status")
    assert_eq(after_unpin.get(1).unwrap().text, "pinned note")
    assert_true(after_unpin.get(0).unwrap().pinned)
    assert_false(after_unpin.get(1).unwrap().pinned)
  })
}

///|
async test "多选 pin / unpin 按原始编号操作，不因重排而改错条目" {
  with_tmp_history(async fn(path) {
    // 夹具：[P pinned note, U password, U git, U URL]
    // pin 3,1：两条都应固定，且保持原有相对顺序
    let pin_args = { ..default_args("pin"), positional: ["3", "1"], }
    assert_eq(command_pin(pin_args, true, path~), 0)
    let after_pin = load_expect(path)
    assert_eq(after_pin.len(), 4)
    assert_eq(after_pin.get(0).unwrap().text, "pinned note")
    assert_eq(after_pin.get(1).unwrap().text, "password=hunter2")
    assert_eq(after_pin.get(2).unwrap().text, "https://example.com/docs")
    assert_true(after_pin.get(1).unwrap().pinned)
    assert_true(after_pin.get(2).unwrap().pinned)

    // unpin 0,2：取消的是原编号 0 与 2 对应的条目，而不是移动后的位置
    let unpin_args = { ..default_args("unpin"), positional: ["0", "2"], }
    assert_eq(command_pin(unpin_args, false, path~), 0)
    let after_unpin = load_expect(path)
    assert_eq(after_unpin.len(), 4)
    assert_eq(after_unpin.get(0).unwrap().text, "password=hunter2")
    assert_eq(after_unpin.get(1).unwrap().text, "pinned note")
    assert_eq(after_unpin.get(2).unwrap().text, "https://example.com/docs")
    assert_true(after_unpin.get(0).unwrap().pinned)
    assert_false(after_unpin.get(1).unwrap().pinned)
    assert_false(after_unpin.get(2).unwrap().pinned)
  })
}

///|
async test "command_show: 编号越界返回退出码 2，与 pin / rm 一致" {
  with_tmp_history(async fn(path) {
    // 下标的有效性取决于加载后的历史，这里直接换一份只有两条的文件
    let two = @history.History::new()
    two.push("first", 1_700_000_000_000L) |> ignore
    two.push("second", 1_700_000_100_000L) |> ignore
    let dir = path[:path.rev_find("/").unwrap_or(0)].to_owned()
    assert_true(save_to(two, path, dir))
    let args = { ..default_args("show"), positional: ["0"], }
    assert_eq(command_show(args, path~), 0)
    let missing = { ..default_args("show"), positional: ["5"], }
    assert_eq(command_show(missing, path~), 2)
  })
}

///|
/// 只读命令遇到不可读的历史文件也必须报错，不能输出空结果并返回 0。
async test "show / copy: 读历史失败返回 1" {
  path_roundtrip(async fn(path) {
    let dir = path[:path.rev_find("/").unwrap()].to_owned()
    @fs.mkdir(dir, recursive=true)
    @fs.mkdir(path)
    let show_args = { ..default_args("show"), positional: ["0"], }
    assert_eq(command_show(show_args, path~), 1)
    let copy_args = { ..default_args("copy"), positional: ["0"], }
    // copy 先解析下标再读历史；注入的 write 回调不该被调用
    assert_eq(
      command_copy(copy_args, path~, write=fn(_) { abort("不应写剪贴板") }),
      1,
    )
  })
}

///|
/// 文件不可读（路径上是目录）时，pin / rm 必须直接失败，不能把空历史写回去。
async test "pin / rm: 读历史失败返回 1 且不写盘" {
  path_roundtrip(async fn(path) {
    let dir = path[:path.rev_find("/").unwrap()].to_owned()
    @fs.mkdir(dir, recursive=true)
    @fs.mkdir(path)
    let pin_args = { ..default_args("pin"), positional: ["0"], }
    let rm_args = { ..default_args("rm"), positional: ["0"], }
    assert_eq(command_pin(pin_args, true, path~), 1)
    assert_eq(command_remove(rm_args, path~), 1)
    // 目录仍在，说明没有被 rename 成文件
    assert_true(@fs.exists(path) catch { _ => false })
  })
}
