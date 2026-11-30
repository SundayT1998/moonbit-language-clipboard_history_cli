/* 平台“剪贴板变更计数”的 C 侧实现。
 * 有原生接口就直接问系统，没有就返回 0 —— 上层收到 0 会退化成轮询读文本。 */
#include <stdint.h>
#include <signal.h>
#include <stddef.h>

/* Ctrl-C 只置标志，不在这里退出：让 MoonBit 侧的 watch 循环有机会收尾并落盘。 */
static volatile sig_atomic_t mtuck_stop_flag = 0;

static void mtuck_on_stop(int sig) {
  (void)sig;
  mtuck_stop_flag = 1;
}

int32_t mtuck_install_stop_handler(void) {
#if defined(_WIN32)
  /* MSVC 没有 sigaction；signal() 在 Windows 上语义足够（只置标志）。 */
  return signal(SIGINT, mtuck_on_stop) == SIG_ERR ? 0 : 1;
#else
  struct sigaction action;
  action.sa_handler = mtuck_on_stop;
  sigemptyset(&action.sa_mask);
  action.sa_flags = 0;
  return sigaction(SIGINT, &action, NULL) == 0 ? 1 : 0;
#endif
}

int32_t mtuck_stop_requested(void) { return mtuck_stop_flag; }

#if defined(__APPLE__)
#include <objc/message.h>
#include <objc/runtime.h>

uint64_t mtuck_clipboard_change_token(void) {
  Class pbcls = objc_getClass("NSPasteboard");
  if (pbcls == NULL) {
    return 0;
  }
  SEL general = sel_registerName("generalPasteboard");
  id pb = ((id(*)(id, SEL))objc_msgSend)((id)pbcls, general);
  if (pb == NULL) {
    return 0;
  }
  SEL change_count = sel_registerName("changeCount");
  return (uint64_t)((long(*)(id, SEL))objc_msgSend)(pb, change_count);
}

#elif defined(_WIN32)
#include <windows.h>

uint64_t mtuck_clipboard_change_token(void) {
  return (uint64_t)GetClipboardSequenceNumber();
}

#else

uint64_t mtuck_clipboard_change_token(void) { return 0; }

#endif
