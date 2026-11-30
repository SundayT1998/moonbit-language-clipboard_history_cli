///|
/// 一次轮询的结果。
pub(all) enum Poll {
  /// 内容发生变化
  Changed(String)
  /// 没变化，或读到空内容
  Idle
  /// 后端报错，交给调用方决定是否打印
  Failed(String)
}

///|
pub impl Eq for Poll with fn equal(self, other) {
  match (self, other) {
    (Changed(a), Changed(b)) => a == b
    (Idle, Idle) => true
    (Failed(a), Failed(b)) => a == b
    _ => false
  }
}

///|
pub impl Debug for Poll with fn to_repr(self) {
  match self {
    Changed(text) => Repr::string("Changed(\{text})")
    Idle => Repr::string("Idle")
    Failed(msg) => Repr::string("Failed(\{msg})")
  }
}

///|
pub extend Poll with Eq::{equal, not_equal}

///|
pub extend Poll with @debug.Debug::{to_repr}

///|
/// 剪贴板轮询器。`read` 是抽象出来的读取动作，测试里可以塞假实现，
/// 上层不必碰真实的系统剪贴板。
pub(all) struct Watcher {
  read : async () -> Result[String?, String]
  /// 变更计数来源，默认取宿主平台实现；测试里可注入假计数器，
  /// 让 macOS / Windows 的快路径也能在任意平台上覆盖。
  token : () -> UInt64?
  mut last_token : UInt64?
  mut last_text : String?
  /// 最近一次 poll 是否真正读到了非空文本。`watch_loop` 用它判断
  /// 后端是否已恢复；空读、无变化和读取失败都不清除错误去重状态。
  mut read_got_text : Bool
}

///|
/// `initial` 是启动瞬间剪贴板里的内容，它本身不该被记进历史。
///
/// 难处在于“有没有变更计数”决定了初始值怎么用：
/// - 有计数（macOS / Windows）：先读一遍同时记下计数，之后计数不变就不必再读，
///   这次读到的内容就是 `initial`，不是“刚发生的变化”。
/// - 没计数（Linux）：只能靠文本比对。如果这里把 `initial` 记成 `last_text`，
///   一次刚发生、还没来得及记录的复制就会被当成“没变化”永久丢掉。
///   所以没有计数时保留第一次 poll 的结果，交给启动前那次读到的内容去去重。
pub fn Watcher::new(
  read : async () -> Result[String?, String],
  initial? : String?,
  token~ : () -> UInt64? = fn() { @platform.change_token() },
) -> Watcher {
  let start_token = token()
  {
    read,
    token,
    last_token: start_token,
    last_text: match (start_token, initial) {
      // 有计数：初始内容已经算“见过”了
      (Some(_), Some(Some(text))) => Some(text.trim().to_owned())
      _ => None
    },
    read_got_text: false,
  }
}

///|
/// 轮询一次。只有文本真的变了才返回 `Changed`。
///
/// 无论读取成功与否都会刷新 `last_token`：后端有变更计数时，失败的那一次
/// 不会被无限重试，`watch_loop` 的错误去重才能生效。
///
/// Linux 下（不论后端是 `wl-paste`、`xclip` 还是 `xsel`）都没有“值有没有变”的
/// 查询接口，只能读文本比对；macOS 的 `NSPasteboard.changeCount`、Windows 的
/// `GetClipboardSequenceNumber` 是现成的轻量变更计数，省掉整段文本的读。
pub async fn Watcher::poll(self : Watcher) -> Poll {
  let token = (self.token)()
  if token is Some(t) && self.last_token is Some(prev) && t == prev {
    // 快路径没有真正读剪贴板，不改变读取状态
    self.read_got_text = false
    return Idle
  }
  self.last_token = token
  let text = try {
    let read = self.read
    read()
  } catch {
    e => Err(e.to_string())
  }
  match text {
    Err(msg) => {
      self.read_got_text = false
      Failed(msg)
    }
    Ok(None) => {
      // 空内容：读成功但没有文本，不算“后端恢复”
      self.read_got_text = false
      Idle
    }
    Ok(Some(t)) => {
      let norm = t.trim().to_owned()
      if norm.is_empty() {
        self.read_got_text = false
        Idle
      } else {
        // 真正读到了非空文本（即使与上一条相同）
        self.read_got_text = true
        if self.last_text is Some(prev) && prev == norm {
          Idle
        } else {
          self.last_text = Some(norm)
          Changed(norm)
        }
      }
    }
  }
}

///|
/// 阻塞式监视循环：每 `interval_ms` 轮询一次，有变化就回调，回调返回
/// `false` 时退出。`on_error` 只在错误状态切换时触发一次，避免刷屏。
pub async fn watch_loop(
  watcher : Watcher,
  interval_ms : Int32,
  on_change : async (String) -> Bool,
  on_error~ : async (String) -> Unit = fn(_) { () },
  should_stop~ : () -> Bool = fn() { false },
) -> Unit {
  // 错误去重状态：反复读到同样的失败只报一次。
  let mut reported : String? = None
  while !should_stop() {
    let result = watcher.poll()
    // 只有真正读到文本才算“后端恢复”；空读 / 无变化 / 读取失败
    // 都不清掉去重状态，否则中间夹一次 Ok(None) 会让同一错误重复上报。
    if watcher.read_got_text {
      reported = None
    }
    match result {
      Changed(text) => if !on_change(text) { break }
      Idle => ()
      Failed(msg) => {
        let repeated = match reported {
          Some(prev) => prev == msg
          None => false
        }
        if !repeated {
          reported = Some(msg)
          on_error(msg)
        }
      }
    }
    @async.sleep(interval_ms)
  }
}
