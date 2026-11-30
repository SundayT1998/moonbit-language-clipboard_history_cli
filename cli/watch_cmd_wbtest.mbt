///|
/// Ctrl-C 停止后必须有一次最终落盘，且磁盘里包含最后一次变更。
async test "run_watch 停止时把最新历史落盘" {
  let history = @history.History::new()
  let saved = Ref(@history.History::new())
  let stop = Ref(false)
  let writes = Ref(0)
  let reads = Ref(0)
  let watcher = @watch.Watcher::new(
    fn() {
      reads.val = reads.val + 1
      match reads.val {
        1 => Ok(Some("first"))
        2 => Ok(Some("last change"))
        _ => {
          stop.val = true
          Ok(None)
        }
      }
    },
    initial=None,
    // 测试不依赖平台变更计数：否则 macOS / Windows 上快路径会跳过读取
    token=fn() { None },
  )
  let failed = run_watch(history, watcher, 0, stop=fn() { stop.val }, save_history=fn(
    h,
  ) {
    saved.val = h
    writes.val = writes.val + 1
    true
  })
  assert_false(failed)
  assert_true(writes.val >= 1)
  assert_eq(saved.val.len(), 2)
  assert_eq(saved.val.get(0).unwrap().text, "last change")
  assert_eq(saved.val.get(1).unwrap().text, "first")
}

///|
async test "run_watch 保存失败时返回失败" {
  let history = @history.History::new()
  let stop = Ref(false)
  let reads = Ref(0)
  let watcher = @watch.Watcher::new(
    fn() {
      reads.val = reads.val + 1
      if reads.val >= 3 {
        stop.val = true
        Ok(None)
      } else {
        Ok(Some("change-\{reads.val}"))
      }
    },
    token=fn() { None },
  )
  let failed = run_watch(
    history,
    watcher,
    0,
    stop=fn() { stop.val },
    save_history=fn(_) { false },
    print=fn(_) { () },
  )
  assert_true(failed)
}

///|
async test "run_watch 连续快速变更且落盘较慢时仍保存最新内容" {
  let history = @history.History::new()
  let saved = Ref(@history.History::new())
  let stop = Ref(false)
  let reads = Ref(0)
  let watcher = @watch.Watcher::new(
    fn() {
      let i = reads.val
      reads.val = i + 1
      if i < 6 {
        Ok(Some("item-\{i}"))
      } else {
        stop.val = true
        Ok(None)
      }
    },
    token=fn() { None },
  )
  let failed = run_watch(
    history,
    watcher,
    0,
    stop=fn() { stop.val },
    save_history=async fn(h) {
      // 让消费者慢于生产者，尽量触发队列满后的 latest / dirty 兜底
      @async.sleep(2)
      saved.val = h
      true
    },
    print=fn(_) { () },
  )
  assert_false(failed)
  assert_eq(saved.val.len(), 6)
  assert_eq(saved.val.get(0).unwrap().text, "item-5")
}

///|
/// `copy` 走统一编号语法：多选 / 区间按给定顺序依次写剪贴板，最后一次胜出，
/// 并逐条打印“已写回”。
async test "command_copy: 多选按顺序写回，最后一条胜出" {
  with_tmp_history(async fn(path) {
    let written : Array[String] = []
    let printed : Array[String] = []
    let args = { ..default_args("copy"), positional: ["1", "0", "2"], }
    let code = command_copy(
      args,
      path~,
      write=fn(text) {
        written.push(text)
        0
      },
      print=fn(s) { printed.push(s) },
    )
    assert_eq(code, 0)
    // sample_history 编码后按最新在前：#1=password=hunter2, #0=pinned note, #2=git status
    assert_eq(written, ["password=hunter2", "pinned note", "git status"])
    assert_eq(printed, [
      "已写回剪贴板：#1", "已写回剪贴板：#0", "已写回剪贴板：#2",
    ])
  })
}

///|
/// 区间语法同样可用于 `copy`，解析顺序即写入顺序。
async test "command_copy: 中途写剪贴板失败时返回非 0，仍继续写后续条目" {
  with_tmp_history(async fn(path) {
    let written : Array[String] = []
    let printed : Array[String] = []
    let args = { ..default_args("copy"), positional: ["0", "1", "2"], }
    let code = command_copy(
      args,
      path~,
      write=fn(text) {
        written.push(text)
        // #1 是 password=hunter2，模拟一次写剪贴板失败
        if text == "password=hunter2" {
          1
        } else {
          0
        }
      },
      print=fn(s) { printed.push(s) },
    )
    assert_eq(code, 1)
    assert_eq(written, ["pinned note", "password=hunter2", "git status"])
    assert_eq(printed, ["已写回剪贴板：#0", "已写回剪贴板：#2"])
  })
}

///|
async test "command_copy: 区间退化为单条与多条均按编号顺序写回" {
  with_tmp_history(async fn(path) {
    let written : Array[String] = []
    let single = { ..default_args("copy"), positional: ["0-0"], }
    assert_eq(
      command_copy(
        single,
        path~,
        write=fn(text) {
          written.push(text)
          0
        },
        print=fn(_) { () },
      ),
      0,
    )
    assert_eq(written, ["pinned note"])
    written.clear()

    let range = { ..default_args("copy"), positional: ["2-1"], }
    // 倒序区间被 resolve_indexes 拒绝，退出码 2 且不写剪贴板
    assert_eq(
      command_copy(
        range,
        path~,
        write=fn(text) {
          written.push(text)
          0
        },
        print=fn(_) { () },
      ),
      2,
    )
    assert_true(written.is_empty())
  })
}

///|
/// 与 show / pin / rm 一致：任一编号越界就整体失败，不写剪贴板。
async test "command_copy: 多选中有越界编号时整体失败且不写" {
  with_tmp_history(async fn(path) {
    let written : Array[String] = []
    let args = { ..default_args("copy"), positional: ["1", "9"], }
    assert_eq(
      command_copy(
        args,
        path~,
        write=fn(text) {
          written.push(text)
          0
        },
        print=fn(_) { () },
      ),
      2,
    )
    assert_true(written.is_empty())
  })
}
