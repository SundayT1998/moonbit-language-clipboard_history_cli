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
