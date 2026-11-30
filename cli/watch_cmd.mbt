///|
/// 写剪贴板。后端不可用时不能只说“写失败”：用户需要知道装什么、开什么。
fn copy_to_clipboard(text : String) -> Int32 {
  match @platform.availability() {
    Unavailable(error) => {
      eprintln("mtuck: \{error}")
      1
    }
    Ready(_) =>
      match @platform.write_text(text) {
        Ok(_) => 0
        Err(msg) => {
          eprintln("mtuck: 写剪贴板失败：\{msg}")
          1
        }
      }
  }
}

///|
async fn command_copy(
  args : Args,
  path~ : String = history_path(),
  write~ : async (String) -> Int32 = fn(text) { copy_to_clipboard(text) },
  print~ : (String) -> Unit = fn(s) { println(s) },
) -> Int32 {
  match resolve_indexes(args) {
    Err(msg) => {
      eprintln(msg)
      2
    }
    Ok(list) => {
      let history = match load_from(path) {
        Ok(h) => h
        Err(msg) => {
          eprintln("mtuck: 读取历史失败：\{msg}")
          return 1
        }
      }
      // 与其他条目命令一致：先用统一编号语法解析，再全量校验所有编号。
      // 剪贴板只有一格，多选时按给定顺序依次写入，最后一次写入胜出。
      let mut missing = false
      for idx in list {
        if history.get(idx) is None {
          eprintln("mtuck: 没有第 \{idx} 条")
          missing = true
        }
      }
      if missing {
        return 2
      }
      let mut code = 0
      for idx in list {
        let text = history.get(idx).unwrap().text
        let result = write(text)
        if result != 0 && code == 0 {
          code = result
        }
        if result == 0 {
          print("已写回剪贴板：#\{idx}")
        }
      }
      code
    }
  }
}

///|
/// 读系统剪贴板。`command_watch` 的默认事件源。
fn read_clipboard() -> Result[String?, String] {
  @platform.read_text()
}

///|
async fn command_watch(
  args : Args,
  read~ : async () -> Result[String?, String] = fn() { read_clipboard() },
  print~ : (String) -> Unit = fn(s) { println(s) },
) -> Int32 {
  // 后端先探一次：等到轮询里才失败的话，用户会看见每 400ms 一行错误
  match @platform.availability() {
    Unavailable(error) => {
      eprintln("mtuck: \{error}")
      return 1
    }
    Ready(backend) => print("剪贴板后端：\{backend}")
  }
  let interval = match args.interval {
    Some(ms) => ms
    None => 400
  }
  let history = match load() {
    Ok(history) => history
    Err(msg) => {
      eprintln("mtuck: 读取历史失败：\{msg}")
      return 1
    }
  }
  let initial : String? = match read() {
    Ok(Some(text)) => Some(text)
    _ => None
  }
  let watcher = @watch.Watcher::new(read, initial~)
  print(
    "监听剪贴板中（每 \{interval}ms 检查一次，Ctrl-C 退出）",
  )
  if !history.is_empty() {
    print("已有 \{history.len()} 条历史")
  }
  // 安装失败时 Ctrl-C 会走默认处理直接结束进程，退出兜底落盘不会执行。
  // 明确告警，让用户知道此时不能用 Ctrl-C 优雅退出。
  if !@platform.install_stop_handler() {
    eprintln(
      "mtuck: 警告：无法安装 SIGINT 处理器，Ctrl-C 将直接退出且不会兜底落盘",
    )
  }
  let saved = history
  let loop_failed = run_watch(
    saved,
    watcher,
    interval,
    stop=@platform.stop_requested,
    print~,
  )
  if !loop_failed {
    0
  } else {
    1
  }
}

///|
async fn run_watch(
  saved : @history.History,
  watcher : @watch.Watcher,
  interval : Int32,
  stop~ : () -> Bool = fn() { false },
  save_history~ : async (@history.History) -> Bool = async fn(history) {
    save(history)
  },
  print~ : (String) -> Unit = fn(s) { println(s) },
) -> Bool {
  // 轮询和落盘拆成两个任务：消费者按序把快照写进磁盘，轮询只负责
  // `poll` + `push`，写完一条再去读剪贴板。回调里直接 `save` 的话，一次
  // 全量编码 + 写临时文件 + fsync 期间读不到剪贴板，连续复制的中间内容会丢。
  //
  // 队列满时不丢弃快照：`latest` 始终保存最新内存状态，消费者在队列空时
  // 优先刷 `latest`。这样即使最后一次复制发生在队列满的窗口里，退出前
  // （`with_task_group` 等两个任务都结束后）也一定有一次完整落盘。
  let queue : @aqueue.Queue[@history.History] = @aqueue.Queue::Queue(
    kind=Blocking(1),
  )
  let latest = Ref(Some(saved))
  let dirty = Ref(false)
  let mut save_failed = false
  @async.with_task_group(fn(group) {
    group.spawn_bg(async fn() {
      @watch.watch_loop(
        watcher,
        interval,
        fn(text) {
          let result = saved.push(text, now_ms())
          match result {
            Some(_) => {
              let kind = @history.classify(text)
              let preview = @history.summary(text, 48)
              if kind.is_secret {
                print(
                  "+ [\{kind.label}] \{@history.mask(preview)}  (\{text.length()} 字符)",
                )
              } else {
                print("+ [\{kind.label}] \{preview}")
              }
              // 队列满时不静默丢弃：更新 latest，消费者空闲时会刷盘。
              latest.val = Some(saved)
              dirty.val = true
              let queued = queue.try_put(saved) catch { _ => false }
              if queued {
                dirty.val = false
              }
            }
            None => eprintln("mtuck: 内容过长或为空，已忽略")
          }
          true
        },
        on_error=fn(msg) { eprintln("mtuck: 读剪贴板失败: \{msg}") },
        should_stop=stop,
      )
      queue.close()
    })
    // 消费者：每拿到一份快照就写一次盘；队列空且 latest 还是脏的，补一次。
    // 队列关闭后 `try_get` 抛错表示结束。
    group.spawn_bg(async fn() {
      let running = Ref(true)
      while running.val {
        let entry = queue.get() catch {
          _ => {
            // 队列关闭时先把未交付的 latest 刷盘，再退出消费者。
            if dirty.val {
              match latest.val {
                Some(entry) => if !save_history(entry) { save_failed = true }
                None => ()
              }
              dirty.val = false
            }
            running.val = false
            @history.History::new()
          }
        }
        if running.val && !save_history(entry) {
          save_failed = true
        }
      }
    })
  })
  // 兜底：两个任务都结束后，把最新内存状态写一次（含队列满时的最后一条）。
  if !save_history(saved) {
    save_failed = true
  }
  save_failed
}
