///|
/// 历史文件所在目录：优先 `MTUCK_DIR`，否则 `$HOME/.local/share/mtuck`。
pub fn data_dir() -> String {
  let custom = @env.get_env_var("MTUCK_DIR")
  if custom is Some(dir) && dir != "" {
    return absolute(dir)
  }
  match @env.get_env_var("HOME") {
    Some(home) if home != "" => "\{home}/.local/share/mtuck"
    // Windows 的 PowerShell 通常只设 USERPROFILE，不设 HOME。
    _ =>
      match @env.get_env_var("USERPROFILE") {
        Some(profile) if profile != "" => "\{profile}/.local/share/mtuck"
        _ => fallback_dir()
      }
  }
}

///|
/// 没有 `HOME` / `USERPROFILE` 时的兜底目录 `.mtuck`。补成绝对路径：相对路径
/// 要相对于**当前工作目录**算，`watch` 跑着的时候切换目录也不会写到别处去。
fn fallback_dir() -> String {
  absolute(".mtuck")
}

///|
fn absolute(path : String) -> String {
  // Unix 绝对路径以 `/` 开头；Windows 绝对路径还可能是 `C:\...` / `C:/...`。
  // 注意不能把 `C:foo`（盘符相对路径）算成绝对路径。
  let is_windows_absolute = path.length() >= 3 &&
    path[1] == ':' &&
    (path[2] == '\\' || path[2] == '/')
  if path.has_prefix("/") || is_windows_absolute {
    path
  } else {
    match @env.current_dir() {
      Some(cwd) => "\{cwd}/\{path}"
      None => path
    }
  }
}

///|
/// 去掉最后一级的父目录；没有 `/` 时返回 `"."`（相对路径就在当前目录建）。
fn parent_dir(path : String) -> String {
  match path.rev_find("/") {
    Some(0) => "/"
    Some(i) => path[:i].to_owned()
    None => "."
  }
}

///|
fn history_path() -> String {
  "\{data_dir()}/history.tsv"
}

///|
/// 读历史：文件不存在返回空历史，读失败返回 `Err`。
async fn load() -> Result[@history.History, String] {
  read_from(history_path())
}

///|
/// 写历史。先写 `.tmp` 再 rename，Ctrl-C 打断也不会留下半个文件。
///
/// 失败时错误已经打到 stderr，返回 `false` 让命令层把退出码改成 1：
/// 脚本 / CI 必须能感知到“历史没写进去”。
async fn save(history : @history.History) -> Bool {
  save_to(history, history_path(), data_dir())
}

///|
/// 写历史到显式路径（测试注入用）。
async fn save_at(history : @history.History, path : String) -> Bool {
  let dir = match path.rev_find("/") {
    Some(0) => "/"
    Some(i) => path[:i].to_owned()
    None => "."
  }
  save_to(history, path, dir)
}

///|
/// 创建并收紧历史目录；已存在的目录也再收一次权限，修掉老版本遗留的 0755。
async fn ensure_dir(
  dir : String,
  os_name~ : () -> String = fn() { @platform.os_name() },
) -> Unit {
  @fs.mkdir(parent_dir(dir), permission=0o700, recursive=true) catch {
    _ => ()
  }
  @fs.mkdir(dir, permission=0o700) catch {
    _ => ()
  }
  // Windows 的 chmod 不支持，也没有 POSIX 0700 语义，跳过。
  if os_name() != "windows" {
    @fs.chmod(dir, 0o700) catch {
      e => eprintln("mtuck: 收紧目录权限失败: \{e}")
    }
  }
}

///|
/// 打开与历史同目录的锁文件；进程崩溃时 OS 会自动释放锁，不留残余锁。
async fn open_history_lock(
  path : String,
  dir : String,
  os_name~ : () -> String = fn() { @platform.os_name() },
) -> @fs.File? {
  ensure_dir(dir, os_name~)
  let file = @fs.open(
    "\{path}.lock",
    mode=ReadWrite,
    create_mode=OpenOrCreate,
    permission=0o600,
  ) catch {
    e => {
      eprintln("mtuck: 打开历史锁失败: \{e}")
      return None
    }
  }
  Some(file)
}

///|
/// 把历史写进给定的 `path`（目录 `dir` 会被创建并收紧到 0700）。
///
/// 路径显式传进来而不是内部读环境变量，测试才能在不改进程环境的前提下
/// 把文件写进临时目录。成功返回 `true`。
///
/// 写盘入口：先拿跨进程独占锁，避免多个进程抢同一个 `.tmp` 互相覆盖。
async fn save_to(
  history : @history.History,
  path : String,
  dir : String,
  os_name~ : () -> String = fn() { @platform.os_name() },
) -> Bool {
  let lock = match open_history_lock(path, dir, os_name~) {
    Some(file) => file
    None => return false
  }
  defer lock.close()
  lock.lock(Exclusive)
  defer lock.unlock()
  save_to_unlocked(history, path, dir, os_name~)
}

///|
/// 调用方已持有历史锁时真正写盘：先写 `.tmp` 再 rename。
async fn save_to_unlocked(
  history : @history.History,
  path : String,
  dir : String,
  os_name~ : () -> String = fn() { @platform.os_name() },
) -> Bool {
  let tmp = "\{path}.tmp"
  ensure_dir(dir, os_name~)
  // 历史文件里有密码和 token 原文：文件 0600，只给当前用户读。
  @fs.write_text(
    tmp,
    @history.encode(history),
    permission=0o600,
    create_mode=CreateOrTruncate,
    sync=Full,
  ) catch {
    e => {
      eprintln("mtuck: 写历史失败: \{e}")
      return false
    }
  }
  // `permission` 只对新建文件生效，tmp 可能来自更早的版本；rename 之前再收一次。
  // 与目录权限同理：Windows 不支持 chmod，跳过，别让权限收紧挡住写盘。
  if os_name() != "windows" {
    @fs.chmod(tmp, 0o600) catch {
      e => eprintln("mtuck: 收紧文件权限失败: \{e}")
    }
  }
  @fs.rename(tmp, path, replace=true) catch {
    e => {
      eprintln("mtuck: 保存历史失败: \{e}")
      return false
    }
  }
  true
}

///|
/// 从给定路径读历史：文件不存在返回空历史，读失败返回 `Err`。
///
/// 读失败绝不能当成空历史——读-改-写命令会把空历史写回，直接清空用户数据。
/// 读成功后统一按当前规则重判未标记为密钥的条目，`list` / `stats` / `show`
/// 等命令看到的类型与 `secret` 标记始终一致。
async fn read_from(path : String) -> Result[@history.History, String] {
  let exists = @fs.exists(path) catch { e => return Err(e.to_string()) }
  if !exists {
    return Ok(@history.History::new())
  }
  let raw = @fs.read_text(path) catch { e => return Err(e.to_string()) }
  let history = @history.decode(raw)
  history.reclassify()
  Ok(history)
}

///|
/// 只读命令用：文件不存在返回空历史；**读失败返回 Err**，绝不当成空历史。
/// 脚本会据此把退出码置为 1，而不是把历史文件不可读误判成“没有历史”。
async fn load_from(path : String) -> Result[@history.History, String] {
  read_from(path)
}

///|
/// 读-改-写三步的快捷封装。读取或写入失败都返回 `Err(message)`。
async fn with_history(
  action : async (@history.History) -> Unit,
) -> Result[Unit, String] {
  read_modify_write_at(history_path(), action)
}

///|
/// 显式路径版：读失败立刻返回 `Err`，绝不把空历史交给会写盘的回调。
async fn read_modify_write_at(
  path : String,
  action : async (@history.History) -> Unit,
) -> Result[Unit, String] {
  let dir = parent_dir(path)
  let lock = match open_history_lock(path, dir) {
    Some(file) => file
    None => return Err("历史没有写入磁盘")
  }
  defer lock.close()
  lock.lock(Exclusive)
  defer lock.unlock()
  let history = match read_from(path) {
    Ok(history) => history
    Err(msg) => return Err(msg)
  }
  action(history)
  if save_to_unlocked(history, path, dir) {
    Ok(())
  } else {
    Err("历史没有写入磁盘")
  }
}
