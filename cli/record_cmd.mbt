///|
async fn command_show(
  args : Args,
  path~ : String = history_path(),
  print~ : (String) -> Unit = fn(s) { println(s) },
) -> Int32 {
  let indexes = resolve_indexes(args)
  match indexes {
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
      let mut missing = false
      for idx in list {
        match history.get(idx) {
          None => {
            eprintln("mtuck: 没有第 \{idx} 条")
            missing = true
          }
          Some(e) =>
            if e.is_secret && !args.full {
              print(
                "[本次剪贴板内容被识别为保密信息，用 -f 才会显示原文]",
              )
              print(@history.mask(e.text))
            } else {
              print(e.text)
            }
        }
      }
      // 与 pin / rm 一致：编号越界属于用法错误，脚本要能感知到
      if missing {
        2
      } else {
        0
      }
    }
  }
}

///|
async fn command_pin(
  args : Args,
  pin : Bool,
  path~ : String = history_path(),
  print~ : (String) -> Unit = fn(s) { println(s) },
) -> Int32 {
  match resolve_indexes(args) {
    Err(msg) => {
      eprintln(msg)
      2
    }
    Ok(list) => {
      // 读失败直接返回 1，绝不基于空历史写盘。
      let read = read_from(path)
      let history = match read {
        Ok(h) => h
        Err(msg) => {
          eprintln("mtuck: 读取历史失败：\{msg}")
          return 1
        }
      }
      // 先全量校验：有任意一个编号不存在就整体失败，不写盘。
      let mut failed = false
      for idx in list {
        if history.get(idx) is None {
          eprintln("mtuck: 没有第 \{idx} 条")
          failed = true
        }
      }
      if failed {
        return 2
      }
      // 去重后统计实际改动条数：`pin 0 0` 只算一次。
      let unique = []
      for idx in list {
        if !unique.contains(idx) {
          unique.push(idx)
        }
      }
      // 逐个 pin/unpin 会移动条目，让后续原始下标指向别的条目；
      // 这里按原始下标一次性改状态，再统一重排固定段与未固定段。
      let pinned = []
      let unpinned = []
      let mut changed = 0
      for i, e in history.entries {
        let mut next = e
        if unique.contains(i) && e.pinned != pin {
          next = { ..e, pinned: pin, }
          changed = changed + 1
        }
        if next.pinned {
          pinned.push(next)
        } else {
          unpinned.push(next)
        }
      }
      let reordered = []
      for e in pinned {
        reordered.push(e)
      }
      for e in unpinned {
        reordered.push(e)
      }
      history.entries = reordered
      if !save_at(history, path) {
        return 1
      }
      if pin {
        print("已固定 \{changed} 条")
      } else {
        print("已取消固定 \{changed} 条")
      }
      0
    }
  }
}

///|
async fn command_remove(
  args : Args,
  path~ : String = history_path(),
  print~ : (String) -> Unit = fn(s) { println(s) },
) -> Int32 {
  match resolve_indexes(args) {
    Err(msg) => {
      eprintln(msg)
      2
    }
    Ok(list) => {
      // 读失败直接返回 1，绝不基于空历史写盘。
      let read = read_from(path)
      let history = match read {
        Ok(h) => h
        Err(msg) => {
          eprintln("mtuck: 读取历史失败：\{msg}")
          return 1
        }
      }
      // 先全量校验：有任意编号越界就整体失败，不写盘。
      let mut missing = false
      for idx in list {
        if idx >= history.len() {
          eprintln("mtuck: 没有第 \{idx} 条")
          missing = true
        }
      }
      if missing {
        return 2
      }
      // 去重后从大到小删，避免重复下标删错条目。
      let unique = []
      for idx in list {
        if !unique.contains(idx) {
          unique.push(idx)
        }
      }
      unique.sort_by(fn(a, b) { b.compare(a) })
      let removed = unique.length()
      for idx in unique {
        history.remove_at(idx)
      }
      if !save_at(history, path) {
        return 1
      }
      print("已删除 \{removed} 条")
      0
    }
  }
}

///|
async fn command_clear(
  args : Args,
  print~ : (String) -> Unit = fn(s) { println(s) },
) -> Int32 {
  let keep_pinned = !args.full
  // 成败都在回调里打印：写盘失败时不能再说“已清空”
  let mut report : () -> Unit = fn() { () }
  let saved = with_history(fn(history) {
    let before = history.len()
    history.clear(keep_pinned~)
    let after = history.len()
    report = fn() {
      print("已清空 \{before - after} 条")
      if after > 0 {
        print(
          "保留固定条目 \{after} 条；`mtuck clear --include-pinned` 连固定的也删",
        )
      }
    }
  })
  match saved {
    Ok(_) => {
      report()
      0
    }
    Err(msg) => {
      eprintln("mtuck: \{msg}")
      1
    }
  }
}
