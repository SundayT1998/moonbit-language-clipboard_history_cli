/* 平台“剪贴板变更计数”的 C 侧实现（Windows / 非 Apple 平台）。
 * macOS 的实现在 clipboard_backend.c，复用那里的 objc 函数指针。
 * 有原生接口就直接问系统，没有就返回 0 —— 上层收到 0 会退化成轮询读文本。 */
#include <stdint.h>
#include <signal.h>
#include <stddef.h>
#if defined(_WIN32)
#include <windows.h>
#endif

/* Ctrl-C 只置标志，不在这里退出：让 MoonBit 侧的 watch 循环有机会收尾并落盘。 */
static volatile sig_atomic_t mtuck_stop_flag = 0;

static void mtuck_on_stop(int sig) {
  (void)sig;
  mtuck_stop_flag = 1;
}

#if defined(_WIN32)
/* Windows 上不用 signal()：UCRT 对 SIGINT 的模拟只覆盖 CRT 内部的
 * console handler 链，对另一个进程用 GenerateConsoleCtrlEvent 程序化
 * 发来的 CTRL_C_EVENT 不可靠。直接注册 console ctrl handler，事件
 * 回调在系统新建的线程上执行，置 volatile 标志是安全的。 */
static BOOL WINAPI mtuck_on_stop_console(DWORD event) {
  if (event == CTRL_C_EVENT || event == CTRL_BREAK_EVENT) {
    mtuck_stop_flag = 1;
    /* 已处理：阻止系统按默认行为（STATUS_CONTROL_C_EXIT）直接杀进程。 */
    return TRUE;
  }
  /* 关窗 / 注销等其他事件：同样请求退出，再交给系统默认处理。 */
  mtuck_stop_flag = 1;
  return FALSE;
}
#endif

int32_t mtuck_install_stop_handler(void) {
#if defined(_WIN32)
  if (!SetConsoleCtrlHandler(mtuck_on_stop_console, TRUE)) {
    return 0;
  }
  /* 以 CREATE_NEW_PROCESS_GROUP 启动的子进程默认"忽略 Ctrl-C"
   * （链表头是忽略处理器），NULL/FALSE 把它移除以重新启用。 */
  SetConsoleCtrlHandler(NULL, FALSE);
  return 1;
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
/* macOS 的实现在 clipboard_backend.c：复用那里运行时解析的 objc 函数指针，
 * 避免本文件也引用 Objective-C 符号，导致 native 链接需要 -lobjc。 */
#elif defined(_WIN32)
#include <windows.h>

uint64_t mtuck_clipboard_change_token(void) {
  return (uint64_t)GetClipboardSequenceNumber();
}

#else

uint64_t mtuck_clipboard_change_token(void) { return 0; }

#endif
