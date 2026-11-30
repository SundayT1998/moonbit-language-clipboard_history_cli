///|
test "读取错误码区分无文本与后端故障" {
  assert_true(ClipRc::from_int(5) is NoText)
  assert_true(ClipRc::from_int(1) is ReadFailed)
  assert_true(
    read_error(ClipRc::from_int(5)).contains("没有可读取的文本"),
  )
  assert_eq(read_error(ClipRc::from_int(1)), "剪贴板读取失败")
}
