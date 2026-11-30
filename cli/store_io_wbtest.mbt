///|
/// 临时改环境变量，测试结束后恢复。
///
/// `moon test` 默认并发跑用例，环境变量却是进程级全局状态：改值的用例和
/// 别的读环境变量的用例同时进行就会读到半途的值。这里改值 → 跑 `f` →
/// 恢复中间不出现挂起点，把窗口压到最小；读写的用例仍然走显式路径
/// （见下面的 `path_roundtrip`），不依赖环境变量。
async fn[T] with_env(key : String, value : String?, f : async () -> T) -> T {
  let old = @env.get_env_var(key)
  match value {
    Some(v) => @env.set_env_var(key, v)
    None => @env.unset_env_var(key)
  }
  let result = f()
  match old {
    Some(v) => @env.set_env_var(key, v)
    None => @env.unset_env_var(key)
  }
  result
}

///|
async test "data_dir 优先使用 MTUCK_DIR" {
  with_env("MTUCK_DIR", Some("/tmp/mtuck-test-dir"), () => {
    assert_eq(data_dir(), "/tmp/mtuck-test-dir")
    assert_eq(history_path(), "/tmp/mtuck-test-dir/history.tsv")
  })
}

///|
async test "data_dir 忽略空的 MTUCK_DIR" {
  with_env("HOME", Some("/home/someone"), () => {
    with_env("MTUCK_DIR", Some(""), () => {
      assert_eq(data_dir(), "/home/someone/.local/share/mtuck")
    })
    with_env("MTUCK_DIR", None, () => {
      assert_eq(data_dir(), "/home/someone/.local/share/mtuck")
    })
  })
}

///|
async test "data_dir 没有 HOME 时兜底为绝对路径" {
  with_env("MTUCK_DIR", None, () => {
    with_env("USERPROFILE", None, () => {
      with_env("HOME", Some(""), () => {
        // 相对路径会被补成 `$PWD/.mtuck`
        assert_eq(data_dir(), "\{@env.current_dir().unwrap()}/.mtuck")
      })
      with_env("HOME", None, () => {
        assert_eq(data_dir(), "\{@env.current_dir().unwrap()}/.mtuck")
      })
    })
  })
}

///|
async test "data_dir 在没有 HOME 时用 USERPROFILE（Windows PowerShell）" {
  with_env("MTUCK_DIR", None, () => {
    with_env("HOME", None, () => {
      with_env("USERPROFILE", Some("C:\\Users\\tester"), () => {
        assert_eq(data_dir(), "C:\\Users\\tester/.local/share/mtuck")
      })
    })
  })
}

///|
async test "data_dir 把相对的 MTUCK_DIR 补成绝对路径" {
  with_env("MTUCK_DIR", Some("relative/dir"), () => {
    assert_eq(data_dir(), "\{@env.current_dir().unwrap()}/relative/dir")
  })
}

///|
async test "data_dir 不改动已经是绝对路径的 MTUCK_DIR" {
  with_env("MTUCK_DIR", Some("/already/absolute"), () => {
    assert_eq(data_dir(), "/already/absolute")
  })
}

///|
async test "data_dir 不改动 Windows 盘符绝对路径的 MTUCK_DIR" {
  with_env("MTUCK_DIR", Some("D:\\clipboard-history"), () => {
    assert_eq(data_dir(), "D:\\clipboard-history")
  })
}

///|
async test "history_path 跟着 data_dir 走" {
  with_env("MTUCK_DIR", Some("/x/y"), () => {
    assert_eq(history_path(), "/x/y/history.tsv")
  })
}

///|
async test "data_dir 在没有任何目录配置时也能给出可写目录名" {
  with_env("MTUCK_DIR", None, () => {
    with_env("HOME", Some("/home/u"), () => {
      assert_eq(history_path(), "/home/u/.local/share/mtuck/history.tsv")
    })
  })
}

///|
/// 用显式路径的 `save_to` / `load_from` 测文件读写。这里不改进程环境变量：
/// 环境变量是全局状态，测试异步交错时会互相干扰。
async fn path_roundtrip(f : async (String) -> Unit) -> Unit {
  let dir = @fs.tmpdir(prefix="mtuck-test-") catch { e => abort(e.to_string()) }
  let path = "\{dir}/data/history.tsv"
  f(path)
  @fs.remove(dir) catch {
    _ => ()
  }
}

///|
async test "load_from 在文件不存在时返回空历史" {
  path_roundtrip(async fn(path) {
    let h = load_expect(path)
    assert_true(h.is_empty())
  })
}

///|
async test "save_to/load_from 往返，固定与密钥标记都保留" {
  path_roundtrip(async fn(path) {
    let h = @history.History::new()
    h.push("hello", 1L) |> ignore
    h.push("password=xyz", 2L) |> ignore
    h.pin(1)
    let dir = path[:path.rev_find("/").unwrap()].to_owned()
    assert_true(save_to(h, path, dir))
    let back = load_expect(path)
    assert_eq(back.len(), 2)
    assert_eq(back.get(0).unwrap().text, "hello")
    assert_true(back.get(0).unwrap().pinned)
    assert_eq(back.get(1).unwrap().text, "password=xyz")
    assert_true(back.get(1).unwrap().is_secret)
    // 临时文件已经被 rename 掉
    assert_false(@fs.exists("\{path}.tmp") catch { _ => true })
    // 文件带表头，与 encode 一致
    let raw = @fs.read_text(path)
    assert_true(raw.has_prefix("mtuck-history\t1\n"))
  })
}

///|
async test "save_to 使用独立锁文件，释放后仍能重复写入" {
  path_roundtrip(async fn(path) {
    let h = @history.History::new()
    h.push("first", 1L) |> ignore
    let dir = path[:path.rev_find("/").unwrap()].to_owned()
    assert_true(save_to(h, path, dir))
    assert_true(@fs.exists("\{path}.lock") catch { _ => false })
    // 同一进程重复拿锁不应阻塞；锁释放后还能继续覆盖写
    h.push("second", 2L) |> ignore
    assert_true(save_to(h, path, dir))
    assert_eq(load_expect(path).get(0).unwrap().text, "second")
  })
}

///|
async test "save_to 覆盖旧文件而不是追加" {
  path_roundtrip(async fn(path) {
    let dir = path[:path.rev_find("/").unwrap()].to_owned()
    let old = @history.History::new()
    old.push("old", 1L) |> ignore
    old.push("older", 0L) |> ignore
    assert_true(save_to(old, path, dir))
    let fresh = @history.History::new()
    fresh.push("new", 2L) |> ignore
    assert_true(save_to(fresh, path, dir))
    let back = load_expect(path)
    assert_eq(back.len(), 1)
    assert_eq(back.get(0).unwrap().text, "new")
  })
}

///|
async test "save_to 会创建缺失的多级目录" {
  path_roundtrip(async fn(path) {
    // path 是 "<tmp>/data/history.tsv"，data 目录还不存在
    let dir = path[:path.rev_find("/").unwrap()].to_owned()
    let h = @history.History::new()
    h.push("deep", 1L) |> ignore
    assert_true(save_to(h, path, dir))
    assert_true(@fs.exists(path) catch { _ => false })
  })
}

///|
async test "read_from 读失败返回 Err，不能降级成空历史" {
  path_roundtrip(async fn(path) {
    let dir = path[:path.rev_find("/").unwrap()].to_owned()
    @fs.mkdir(dir, recursive=true)
    // 目录在 `history.tsv` 的路径上：exists 成功，read_text 失败
    @fs.mkdir(path)
    match read_from(path) {
      Err(_) => ()
      Ok(_) => abort("read_from 应当返回 Err")
    }
  })
}

///|
async test "load_from 跳过坏行，不会崩" {
  path_roundtrip(async fn(path) {
    let dir = path[:path.rev_find("/").unwrap()].to_owned()
    @fs.mkdir(dir, recursive=true)
    @fs.write_text(path, "garbage\n1\t1\t0\ttext\t0\tgood\n")
    let back = load_expect(path)
    assert_eq(back.len(), 1)
    assert_eq(back.get(0).unwrap().text, "good")
  })
}

///|
async test "load_from 读失败返回 Err，不再静默降级成空历史" {
  path_roundtrip(async fn(path) {
    let dir = path[:path.rev_find("/").unwrap()].to_owned()
    @fs.mkdir(dir, recursive=true)
    @fs.mkdir(path) // 路径上是目录，exists 成功但 read 失败
    match load_from(path) {
      Err(_) => ()
      Ok(_) => abort("load_from 应当返回 Err")
    }
  })
}

///|
/// 在不可能写进去的路径上调用 `save_to`：把目标放在一个已有的普通文件下面，
/// 这个目录无法创建，写 `.tmp` 必然失败。
/// 不能用 `/dev/null`——Windows 上没有这个设备，`mkdir` 反而会成功。
async test "save_to 写失败时返回 false" {
  path_roundtrip(async fn(path) {
    let h = @history.History::new()
    h.push("x", 1L) |> ignore
    let dir = path[:path.rev_find("/").unwrap()].to_owned()
    @fs.mkdir(dir, recursive=true)
    let blocker = "\{dir}/not-a-directory"
    @fs.write_text(blocker, "just a file")
    assert_false(save_to(h, "\{blocker}/history.tsv", blocker))
  })
}

///|
/// 回归：Windows 上 core 的 `@fs.chmod` 会报 "The request is not supported"。
/// 之前 save_to 把这次失败当成致命错误直接返回 false，watch 里每条都打印
/// 「+ [url] ...」但历史一个字节都没落盘，ls 一直显示为空。
/// 模拟 os_name()=="windows"：即使真跑了 chmod 也应当成功写入并读回。
async test "save_to 在 Windows（chmod 不支持）下仍能写入并读回" {
  path_roundtrip(async fn(path) {
    let dir = path[:path.rev_find("/").unwrap()].to_owned()
    let h = @history.History::new()
    h.push("win-clipboard-entry", 1L) |> ignore
    assert_true(save_to(h, path, dir, os_name=fn() { "windows" }))
    let back = load_expect(path)
    assert_eq(back.len(), 1)
    assert_eq(back.get(0).unwrap().text, "win-clipboard-entry")
  })
}

///|
/// Windows 模拟下连续写两次：第二次覆盖时 tmp 已存在（旧版本可能留 0644），
/// 跳过 chmod 后依然能正确 rename 覆盖并读到最新内容。
async test "save_to 在 Windows 下覆盖旧文件也不受 chmod 影响" {
  path_roundtrip(async fn(path) {
    let dir = path[:path.rev_find("/").unwrap()].to_owned()
    let first = @history.History::new()
    first.push("old", 1L) |> ignore
    assert_true(save_to(first, path, dir, os_name=fn() { "windows" }))
    let second = @history.History::new()
    second.push("new", 2L) |> ignore
    assert_true(save_to(second, path, dir, os_name=fn() { "windows" }))
    let back = load_expect(path)
    assert_eq(back.len(), 1)
    assert_eq(back.get(0).unwrap().text, "new")
  })
}
