/* 剪贴板读写的原生实现。
 *
 * 分两条路：
 *   - Windows / macOS：直接调系统 API（Win32 剪贴板、AppKit NSPasteboard），不依赖外部命令。
 *   - Linux / 其他类 Unix：图形服务器没有统一 ABI，走 wl-clipboard / xclip / xsel。
 *
 * 这里只负责“能不能用”和“怎么读怎么写”的原始动作。挑哪个后端、怎么探测显示服务器
 * 可达、失败怎么措辞，都在 MoonBit 侧（platform/backend.mbt）做，便于测试。
 *
 * 错误码与 MoonBit 侧的 `ClipRc` 一一对应（见下方 MTUCK_RC_*）。
 */
#define _POSIX_C_SOURCE 200809L

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "moonbit.h"

/* access()/F_OK 在 mtuck_path_exists 里跨平台（非 Windows）使用，
 * 不能只放在下面的类 Unix 分支里，否则 macOS 会缺少声明。 */
#if !defined(_WIN32)
#include <unistd.h>
#endif

#if defined(_WIN32)
#include <windows.h>
#ifdef _MSC_VER
#pragma comment(lib, "user32.lib")
#endif
#elif defined(__APPLE__)
#include <dlfcn.h>
#else
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <signal.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
/* execve 需要显式传入环境；POSIX 不在头文件里声明 environ。 */
extern char **environ;
#endif

#define MTUCK_RC_OK 0
#define MTUCK_RC_READ_FAILED 1
#define MTUCK_RC_WRITE_FAILED 2
#define MTUCK_RC_NO_BACKEND 3
#define MTUCK_RC_NO_DISPLAY 4
/* 剪贴板里没有可记录的文本（图片、超长或二进制内容），不是后端故障。 */
#define MTUCK_RC_NO_TEXT 5

/* 文本超过这个长度就判定不是“一段可记录的剪贴板文本”，避免把图片、
 * 巨大的转储读进内存再逐帧比对。 */
#define MTUCK_MAX_TEXT (1024 * 1024)

/* 子进程硬超时：后端卡在等图形服务器响应时不能把 mtuck 一起拖死。 */
#define MTUCK_CHILD_TIMEOUT_MS 2000

/* 单个子命令：可执行文件 + 参数（以 NULL 结尾）。 */
typedef struct {
  const char *program;
  const char *const *argv;
} mtuck_tool;

typedef struct {
  int32_t len;
  char *data;
} mtuck_buffer;

#if defined(_WIN32)
/* ------------------------------------------------------------------ Win32 */

static int mtuck_win32_status(DWORD err) {
  if (err == ERROR_ACCESS_DENIED || err == ERROR_CLIPBOARD_NOT_OPEN) {
    return MTUCK_RC_NO_DISPLAY;
  }
  return MTUCK_RC_READ_FAILED;
}

/* 打开剪贴板。别的程序短暂占着剪贴板时重试几次再认输。 */
static int mtuck_win32_open(void) {
  for (int attempt = 0; attempt < 20; attempt++) {
    if (OpenClipboard(NULL)) {
      return 1;
    }
    Sleep(10);
  }
  return 0;
}

static int mtuck_read_native(mtuck_buffer *out) {
  if (!mtuck_win32_open()) {
    return mtuck_win32_status(GetLastError());
  }
  if (!IsClipboardFormatAvailable(CF_UNICODETEXT)) {
    CloseClipboard();
    return MTUCK_RC_NO_TEXT;
  }
  HANDLE handle = GetClipboardData(CF_UNICODETEXT);
  if (handle == NULL) {
    int rc = mtuck_win32_status(GetLastError());
    CloseClipboard();
    return rc;
  }
  const wchar_t *wide = (const wchar_t *)GlobalLock(handle);
  if (wide == NULL) {
    int rc = mtuck_win32_status(GetLastError());
    CloseClipboard();
    return rc;
  }
  /* -1 的写法返回的字节数含结尾的 NUL，正好让下面的 utf8_len 少一个字节。 */
  int needed = WideCharToMultiByte(CP_UTF8, 0, wide, -1, NULL, 0, NULL, NULL);
  if (needed <= 0 || needed > MTUCK_MAX_TEXT) {
    GlobalUnlock(handle);
    CloseClipboard();
    return MTUCK_RC_NO_TEXT;
  }
  char *buf = (char *)malloc((size_t)needed);
  if (buf == NULL) {
    GlobalUnlock(handle);
    CloseClipboard();
    return MTUCK_RC_READ_FAILED;
  }
  int written = WideCharToMultiByte(CP_UTF8, 0, wide, -1, buf, needed, NULL, NULL);
  GlobalUnlock(handle);
  CloseClipboard();
  if (written <= 0) {
    free(buf);
    return MTUCK_RC_READ_FAILED;
  }
  out->data = buf;
  out->len = written - 1;
  return MTUCK_RC_OK;
}

static int mtuck_write_native(const char *text, int32_t len) {
  if (len > MTUCK_MAX_TEXT) {
    return MTUCK_RC_WRITE_FAILED;
  }
  int wide_len = (int)MultiByteToWideChar(CP_UTF8, 0, text, len, NULL, 0);
  if (len > 0 && wide_len <= 0) {
    return MTUCK_RC_WRITE_FAILED;
  }
  /* 写入的是文本，先拒绝含 NUL 的内容，否则 SetClipboardData 会把它截断。 */
  if (memchr(text, '\0', (size_t)len) != NULL) {
    return MTUCK_RC_WRITE_FAILED;
  }
  HGLOBAL handle = GlobalAlloc(GMEM_MOVEABLE, ((size_t)wide_len + 1) * sizeof(wchar_t));
  if (handle == NULL) {
    return MTUCK_RC_WRITE_FAILED;
  }
  wchar_t *buffer = (wchar_t *)GlobalLock(handle);
  if (buffer == NULL) {
    GlobalFree(handle);
    return MTUCK_RC_WRITE_FAILED;
  }
  if (len > 0 && MultiByteToWideChar(CP_UTF8, 0, text, len, buffer, wide_len) <= 0) {
    GlobalUnlock(handle);
    GlobalFree(handle);
    return MTUCK_RC_WRITE_FAILED;
  }
  buffer[wide_len] = L'\0';
  GlobalUnlock(handle);

  if (!mtuck_win32_open()) {
    GlobalFree(handle);
    return MTUCK_RC_NO_DISPLAY;
  }
  if (!EmptyClipboard()) {
    int rc = mtuck_win32_status(GetLastError());
    CloseClipboard();
    GlobalFree(handle);
    return rc;
  }
  /* SetClipboardData 成功后所有权归系统，不能再 GlobalFree。 */
  if (SetClipboardData(CF_UNICODETEXT, handle) == NULL) {
    int rc = mtuck_win32_status(GetLastError());
    CloseClipboard();
    GlobalFree(handle);
    return rc;
  }
  CloseClipboard();
  return MTUCK_RC_OK;
}

#elif defined(__APPLE__)
/* ----------------------------------------------------------------- AppKit */

/* 链接期不依赖 libobjc / AppKit：两者都在运行时 dlopen。
 * objc_getClass / sel_registerName / objc_msgSend 也用 dlsym 取函数指针，
 * 这样 /usr/bin/cc 不会因 Objective-C 符号未定义而失败（macOS runner
 * 默认不传 -lobjc，而 moon.pkg 的链接参数又不能按操作系统区分）。 */
typedef void *mtuck_objc_id;
typedef void *mtuck_objc_sel;

#define MTUCK_OBJ_CALL(ret, ...) ((ret (*)(__VA_ARGS__))mtuck_msg_send)

static mtuck_objc_id (*mtuck_get_class)(const char *) = NULL;
static mtuck_objc_sel (*mtuck_register_name)(const char *) = NULL;
static void *mtuck_msg_send = NULL;
static int mtuck_appkit_loaded = 0;

static int mtuck_load_appkit(void) {
  if (mtuck_appkit_loaded) {
    return 1;
  }
  void *objc = dlopen("/usr/lib/libobjc.A.dylib", RTLD_LAZY);
  if (objc == NULL) {
    return 0;
  }
  mtuck_get_class =
    (mtuck_objc_id(*)(const char *))dlsym(objc, "objc_getClass");
  mtuck_register_name =
    (mtuck_objc_sel(*)(const char *))dlsym(objc, "sel_registerName");
  mtuck_msg_send = dlsym(objc, "objc_msgSend");
  if (mtuck_get_class == NULL || mtuck_register_name == NULL ||
      mtuck_msg_send == NULL) {
    return 0;
  }
  void *handle = dlopen(
    "/System/Library/Frameworks/AppKit.framework/AppKit", RTLD_LAZY);
  if (handle == NULL) {
    return 0;
  }
  /* NSApplicationLoad 在 AppKit 里，调用它保证类已注册、可以安全发消息。 */
  void (*load_fn)(void) = (void (*)(void))dlsym(handle, "NSApplicationLoad");
  if (load_fn != NULL) {
    load_fn();
  }
  mtuck_appkit_loaded = 1;
  return 1;
}

static mtuck_objc_id mtuck_send(mtuck_objc_id receiver, const char *selector) {
  return MTUCK_OBJ_CALL(mtuck_objc_id, mtuck_objc_id, mtuck_objc_sel)(
    receiver, mtuck_register_name(selector));
}

static int mtuck_read_native(mtuck_buffer *out) {
  out->data = NULL;
  out->len = 0;
  if (!mtuck_load_appkit()) {
    return MTUCK_RC_NO_BACKEND;
  }
  mtuck_objc_id pasteboard_class = mtuck_get_class("NSPasteboard");
  if (pasteboard_class == NULL) {
    return MTUCK_RC_NO_BACKEND;
  }
  mtuck_objc_id pasteboard = mtuck_send(pasteboard_class, "generalPasteboard");
  if (pasteboard == NULL) {
    return MTUCK_RC_NO_DISPLAY;
  }

  /* 这一层调用的都是 returns-retained / autorelease 的对象，
   * 每次读剪贴板都开一个 pool 收掉，watch 轮询才不会涨内存。 */
  mtuck_objc_id pool_class = mtuck_get_class("NSAutoreleasePool");
  mtuck_objc_id pool = pool_class != NULL ? mtuck_send(pool_class, "new") : NULL;

  /* 默认表示“没有可记录的文本”；只有内存分配等真实故障才改成 READ_FAILED。 */
  int rc = MTUCK_RC_NO_TEXT;
  mtuck_objc_id string_class = mtuck_get_class("NSString");
  /* NSPasteboardTypeString 的实参就是字符串字面量。 */
  mtuck_objc_id type_name =
    string_class != NULL
      ? MTUCK_OBJ_CALL(mtuck_objc_id, mtuck_objc_id, mtuck_objc_sel, const char *)(
          string_class,
          mtuck_register_name("stringWithUTF8String:"),
          "public.utf8-plain-text")
      : NULL;
  if (type_name != NULL) {
    mtuck_objc_id text = MTUCK_OBJ_CALL(
      mtuck_objc_id, mtuck_objc_id, mtuck_objc_sel, mtuck_objc_id)(
      pasteboard, mtuck_register_name("stringForType:"), type_name);
    if (text != NULL) {
      /* NSUTF8StringEncoding == 4 */
      mtuck_objc_id data = MTUCK_OBJ_CALL(
        mtuck_objc_id, mtuck_objc_id, mtuck_objc_sel, unsigned long)(
        text, mtuck_register_name("dataUsingEncoding:"), 4UL);
      if (data != NULL) {
        unsigned long length = MTUCK_OBJ_CALL(
          unsigned long, mtuck_objc_id, mtuck_objc_sel)(
          data, mtuck_register_name("length"));
        const char *bytes = MTUCK_OBJ_CALL(
          const char *, mtuck_objc_id, mtuck_objc_sel)(
          data, mtuck_register_name("bytes"));
        if (length <= (unsigned long)MTUCK_MAX_TEXT) {
          char *buf = (char *)malloc((size_t)length + 1);
          if (buf != NULL) {
            if (length > 0 && bytes != NULL) {
              memcpy(buf, bytes, (size_t)length);
            }
            buf[length] = '\0';
            out->data = buf;
            out->len = (int32_t)length;
            rc = MTUCK_RC_OK;
          } else {
            rc = MTUCK_RC_READ_FAILED;
          }
        }
      }
    }
  }

  if (pool != NULL) {
    mtuck_send(pool, "drain");
  }
  return rc;
}

static int mtuck_write_native(const char *text, int32_t len) {
  int rc = MTUCK_RC_WRITE_FAILED;
  mtuck_objc_id value = NULL;
  mtuck_objc_id pool = NULL;

  if (!mtuck_load_appkit()) {
    return MTUCK_RC_NO_BACKEND;
  }
  /* 类型名等临时对象是 autorelease 的；和读路径一样开 pool，避免反复写剪贴板涨内存。 */
  mtuck_objc_id pool_class = mtuck_get_class("NSAutoreleasePool");
  if (pool_class != NULL) {
    pool = mtuck_send(pool_class, "new");
  }

  mtuck_objc_id pasteboard_class = mtuck_get_class("NSPasteboard");
  if (pasteboard_class == NULL) {
    rc = MTUCK_RC_NO_BACKEND;
    goto done;
  }
  mtuck_objc_id pasteboard = mtuck_send(pasteboard_class, "generalPasteboard");
  if (pasteboard == NULL) {
    rc = MTUCK_RC_NO_DISPLAY;
    goto done;
  }
  mtuck_objc_id string_class = mtuck_get_class("NSString");
  if (string_class == NULL) {
    rc = MTUCK_RC_NO_BACKEND;
    goto done;
  }
  if (memchr(text, '\0', (size_t)len) != NULL) {
    rc = MTUCK_RC_WRITE_FAILED;
    goto done;
  }
  /* [[NSString alloc] initWithBytes:len encoding:NSUTF8StringEncoding] */
  value = MTUCK_OBJ_CALL(
    mtuck_objc_id, mtuck_objc_id, mtuck_objc_sel, const void *, unsigned long,
    unsigned long)(
    MTUCK_OBJ_CALL(mtuck_objc_id, mtuck_objc_id, mtuck_objc_sel)(
      string_class, mtuck_register_name("alloc")),
    mtuck_register_name("initWithBytes:length:encoding:"),
    text,
    (unsigned long)len,
    4UL);
  if (value == NULL) {
    rc = MTUCK_RC_WRITE_FAILED;
    goto done;
  }
  /* 类型名用字面量字符串，免去依赖 AppKit 的 NSPasteboardTypeString 常量。 */
  mtuck_objc_id type_name = MTUCK_OBJ_CALL(
    mtuck_objc_id, mtuck_objc_id, mtuck_objc_sel, const char *)(
    string_class,
    mtuck_register_name("stringWithUTF8String:"),
    "public.utf8-plain-text");
  if (type_name == NULL) {
    rc = MTUCK_RC_WRITE_FAILED;
    goto done;
  }
  mtuck_send(pasteboard, "clearContents");
  signed char ok = MTUCK_OBJ_CALL(
    signed char, mtuck_objc_id, mtuck_objc_sel, mtuck_objc_id, mtuck_objc_id)(
    pasteboard, mtuck_register_name("setString:forType:"), value, type_name);
  rc = ok ? MTUCK_RC_OK : MTUCK_RC_WRITE_FAILED;

done:
  if (value != NULL) {
    mtuck_send(value, "release");
  }
  if (pool != NULL) {
    mtuck_send(pool, "drain");
  }
  return rc;
}

/* 变更计数原本放在 stub.c，里面也要解析同一组 objc 符号；挪到这里复用
 * mtuck_load_appkit / 函数指针，stub.c 就完全不再引用 Objective-C runtime。 */
uint64_t mtuck_clipboard_change_token(void) {
  if (!mtuck_load_appkit()) {
    return 0;
  }
  mtuck_objc_id pasteboard_class = mtuck_get_class("NSPasteboard");
  if (pasteboard_class == NULL) {
    return 0;
  }
  mtuck_objc_id pasteboard = mtuck_send(pasteboard_class, "generalPasteboard");
  if (pasteboard == NULL) {
    return 0;
  }
  long count = MTUCK_OBJ_CALL(long, mtuck_objc_id, mtuck_objc_sel)(
    pasteboard, mtuck_register_name("changeCount"));
  return (uint64_t)count;
}

#else
/* --------------------------------------------------------------- 类 Unix */

/* 在 PATH 里解析出工具的绝对路径。与 MoonBit 侧 is_command_in 的判定一致：
 * 只接受绝对路径目录（以 '/' 开头），跳过空段和相对目录，避免 PATH 末尾的
 * `:` 或 `.` 让当前工作目录里的同名程序被当成后端执行。
 * 返回 malloc 出来的字符串（out），调用方负责 free；失败返回 0。 */
static int mtuck_resolve_tool(const char *name, char *out, size_t out_size) {
  if (name == NULL || name[0] == '\0' || strchr(name, '/') != NULL) {
    return 0;
  }
  const char *path = getenv("PATH");
  if (path == NULL || path[0] == '\0') {
    return 0;
  }
  const char *cur = path;
  for (;;) {
    const char *sep = strchr(cur, ':');
    size_t len = sep != NULL ? (size_t)(sep - cur) : strlen(cur);
    /* 只认 Unix 绝对路径；空段、'.'、相对目录统统跳过。 */
    if (len > 0 && len < out_size && cur[0] == '/') {
      int written = snprintf(out, out_size, "%.*s/%s", (int)len, cur, name);
      if (written > 0 && (size_t)written < out_size && access(out, X_OK) == 0) {
        return 1;
      }
    }
    if (sep == NULL) {
      break;
    }
    cur = sep + 1;
  }
  return 0;
}

/* 把读到的字节追加进 out，返回 1 表示成功。 */
static int mtuck_append(mtuck_buffer *out, const char *chunk, ssize_t len) {
  char *next = (char *)realloc(out->data, (size_t)out->len + (size_t)len + 1);
  if (next == NULL) {
    return 0;
  }
  memcpy(next + out->len, chunk, (size_t)len);
  out->data = next;
  out->len += (int32_t)len;
  out->data[out->len] = '\0';
  return 1;
}

/* 子进程硬超时。后端卡在等图形服务器响应时不能把 mtuck 一起拖死；
 * MTUCK_CLIPBOARD_TIMEOUT_MS 只是给调试留的逃生口。 */
static int32_t mtuck_child_timeout_ms(void) {
  const char *override = getenv("MTUCK_CLIPBOARD_TIMEOUT_MS");
  if (override != NULL && override[0] != '\0') {
    long value = strtol(override, NULL, 10);
    /* 上限与 MoonBit 侧 --interval 一致；防止环境变量意外设成天文数字
     * 让 watch / copy 卡住几十天。 */
    if (value >= 10 && value <= 60000) {
      return (int32_t)value;
    }
  }
  return MTUCK_CHILD_TIMEOUT_MS;
}

/* 跑完一个子命令，带超时。返回子进程退出码，-1 表示 fork/exec 失败或超时。
 * collected 不为 NULL 时收集子进程 stdout（超过 MTUCK_MAX_TEXT 直接判失败）。
 * 超时后先 SIGTERM 再 SIGKILL，原因见 mtuck_child_timeout_ms。 */
static int mtuck_run_child(
  const mtuck_tool *tool,
  const char *resolved_path,
  int input_fd,
  mtuck_buffer *collected
) {
  int out_pipe[2] = {-1, -1};
  if (collected != NULL && pipe(out_pipe) != 0) {
    return -1;
  }
  fflush(stdout);
  fflush(stderr);
  pid_t pid = fork();
  if (pid < 0) {
    if (collected != NULL) {
      close(out_pipe[0]);
      close(out_pipe[1]);
    }
    return -1;
  }
  if (pid == 0) {
    int devnull = open("/dev/null", O_RDWR);
    if (input_fd >= 0) {
      /* 临时文件已经 unlink，只通过 fd 交给子进程，不存在路径被替换的窗口。
       * fork 后父子共享同一个 open file description，偏移量也共享，所以
       * 每次子进程读取前都先回到文件头，重试下一个工具时才有完整输入。 */
      if (lseek(input_fd, 0, SEEK_SET) < 0 || dup2(input_fd, STDIN_FILENO) < 0) {
        _exit(126);
      }
    } else if (devnull >= 0) {
      dup2(devnull, STDIN_FILENO);
    }
    if (collected != NULL) {
      dup2(out_pipe[1], STDOUT_FILENO);
      close(out_pipe[0]);
      close(out_pipe[1]);
    } else if (devnull >= 0) {
      dup2(devnull, STDOUT_FILENO);
    }
    if (devnull >= 0) {
      dup2(devnull, STDERR_FILENO);
      close(devnull);
    }
    /* execve 用父进程已经解析好的绝对路径，绝不重新搜 PATH：
     * 否则探测阶段认可的工具名可能在 exec 时被当前目录里的同名程序顶掉。 */
    execve(resolved_path, (char *const *)tool->argv, environ);
    /* 沿用 shell 的约定：127 = 命令不存在，126 = 不可执行 */
    _exit(errno == ENOENT ? 127 : 126);
  }

  int32_t timeout_ms = mtuck_child_timeout_ms();
  struct timespec start;
  clock_gettime(CLOCK_MONOTONIC, &start);
  if (collected != NULL) {
    close(out_pipe[1]);
    char chunk[4096];
    int overflow = 0;
    int timed_out = 0;
    for (;;) {
      struct timespec now;
      clock_gettime(CLOCK_MONOTONIC, &now);
      int64_t elapsed_ms =
        (int64_t)(now.tv_sec - start.tv_sec) * 1000 +
        (now.tv_nsec - start.tv_nsec) / 1000000;
      if (elapsed_ms >= timeout_ms) {
        timed_out = 1;
        break;
      }
      struct pollfd fd = {out_pipe[0], POLLIN, 0};
      int ready = poll(&fd, 1, (int)(timeout_ms - elapsed_ms));
      if (ready < 0) {
        if (errno == EINTR) {
          continue;
        }
        overflow = 1;
        break;
      }
      if (ready == 0) {
        timed_out = 1;
        break;
      }
      ssize_t got = read(out_pipe[0], chunk, sizeof(chunk));
      if (got > 0) {
        if (!mtuck_append(collected, chunk, got) || collected->len > MTUCK_MAX_TEXT) {
          overflow = 1;
          break;
        }
      } else if (got == 0) {
        break;
      } else if (errno != EINTR) {
        overflow = 1;
        break;
      }
    }
    close(out_pipe[0]);
    if (overflow || timed_out) {
      /* 内容太大或等待超时：直接杀掉，下面的 waitpid 循环仍会回收子进程。 */
      kill(pid, SIGKILL);
      int status;
      waitpid(pid, &status, 0);
      return -1;
    }
  }

  int status = 0;
  for (;;) {
    pid_t done = waitpid(pid, &status, WNOHANG);
    if (done == pid) {
      return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
    }
    if (done < 0 && errno != EINTR) {
      return -1;
    }
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    int64_t elapsed_ms =
      (int64_t)(now.tv_sec - start.tv_sec) * 1000 +
      (now.tv_nsec - start.tv_nsec) / 1000000;
    if (elapsed_ms >= timeout_ms) {
      break;
    }
    struct timespec nap = {0, 5 * 1000 * 1000};
    nanosleep(&nap, NULL);
  }
  kill(pid, SIGTERM);
  for (int i = 0; i < 20; i++) {
    if (waitpid(pid, &status, WNOHANG) == pid) {
      return -1;
    }
    struct timespec nap = {0, 5 * 1000 * 1000};
    nanosleep(&nap, NULL);
  }
  kill(pid, SIGKILL);
  waitpid(pid, &status, 0);
  return -1;
}

/* 依次尝试工具列表，第一个成功的就是后端。全部失败时按“最像的原因”回报：
 * 全部不存在 → 没有后端；存在但不可执行 → 执行失败；其余 → 读写失败。 */
static int mtuck_try_tools(
  const mtuck_tool *tools,
  int count,
  int input_fd,
  mtuck_buffer *collected,
  int write_mode
) {
  int saw_missing = 0;
  int saw_exec_error = 0;
  for (int i = 0; i < count; i++) {
    char resolved[4096];
    if (!mtuck_resolve_tool(tools[i].program, resolved, sizeof(resolved))) {
      saw_missing = 1;
      continue;
    }
    int rc = mtuck_run_child(&tools[i], resolved, input_fd, collected);
    if (rc == 0) {
      if (input_fd >= 0) {
        close(input_fd);
      }
      return MTUCK_RC_OK;
    }
    if (collected != NULL && collected->data != NULL) {
      free(collected->data);
      collected->data = NULL;
      collected->len = 0;
    }
    if (rc == 127) {
      saw_missing = 1;
    } else if (rc == 126) {
      saw_exec_error = 1;
    }
  }
  if (input_fd >= 0) {
    close(input_fd);
  }
  if (saw_missing && !saw_exec_error) {
    return MTUCK_RC_NO_BACKEND;
  }
  return write_mode ? MTUCK_RC_WRITE_FAILED : MTUCK_RC_READ_FAILED;
}

#if defined(__linux__)

static const char *const mtuck_wl_paste_argv[] = {"wl-paste", "--no-newline", NULL};
static const char *const mtuck_xclip_read_argv[] = {
  "xclip", "-selection", "clipboard", "-o", NULL};
static const char *const mtuck_xsel_read_argv[] = {
  "xsel", "--clipboard", "--output", NULL};
static const char *const mtuck_wl_copy_argv[] = {"wl-copy", NULL};
static const char *const mtuck_xclip_write_argv[] = {
  "xclip", "-selection", "clipboard", "-i", NULL};
static const char *const mtuck_xsel_write_argv[] = {
  "xsel", "--clipboard", "--input", NULL};

static const mtuck_tool mtuck_read_tools[] = {
  {"wl-paste", mtuck_wl_paste_argv},
  {"xclip", mtuck_xclip_read_argv},
  {"xsel", mtuck_xsel_read_argv},
};

static const mtuck_tool mtuck_write_tools[] = {
  {"wl-copy", mtuck_wl_copy_argv},
  {"xclip", mtuck_xclip_write_argv},
  {"xsel", mtuck_xsel_write_argv},
};

#define MTUCK_READ_TOOL_COUNT ((int)(sizeof(mtuck_read_tools) / sizeof(mtuck_read_tools[0])))
#define MTUCK_WRITE_TOOL_COUNT ((int)(sizeof(mtuck_write_tools) / sizeof(mtuck_write_tools[0])))

/* 临时文件：xclip / wl-copy 都要从 stdin 读，跨进程写管道容易在 fork 后
 * 复制一份写端导致子进程永远等不到 EOF，所以先把文本落到临时文件再重定向。
 * 创建后立即 unlink：只通过 fd 把内容交给子进程，路径不再出现在文件系统里，
 * 同用户其他进程也无法替换文件内容。返回打开的 fd（已定位到文件头），失败返回 -1。 */
static int mtuck_make_temp_file(const char *text, int32_t len) {
  char path[4096];
  const char *dir = getenv("TMPDIR");
  if (dir == NULL || dir[0] == '\0') {
    dir = "/tmp";
  }
  int written = snprintf(path, sizeof(path), "%s/mtuck-clip-XXXXXX", dir);
  if (written <= 0 || (size_t)written >= sizeof(path)) {
    return -1;
  }
  int fd = mkstemp(path);
  if (fd < 0) {
    return -1;
  }
  unlink(path); /* 之后内容只存在于这个 fd 里，没有任何路径可以替换它 */
  int32_t offset = 0;
  while (offset < len) {
    ssize_t put = write(fd, text + offset, (size_t)(len - offset));
    if (put <= 0) {
      if (errno == EINTR) {
        continue;
      }
      close(fd);
      return -1;
    }
    offset += (int32_t)put;
  }
  if (lseek(fd, 0, SEEK_SET) < 0) {
    close(fd);
    return -1;
  }
  return fd;
}

static int mtuck_read_native(mtuck_buffer *out) {
  out->data = NULL;
  out->len = 0;
  return mtuck_try_tools(mtuck_read_tools, MTUCK_READ_TOOL_COUNT, -1, out, 0);
}

static int mtuck_write_native(const char *text, int32_t len) {
  if (len > MTUCK_MAX_TEXT) {
    return MTUCK_RC_WRITE_FAILED;
  }
  int input_fd = mtuck_make_temp_file(text, len);
  if (input_fd < 0) {
    return MTUCK_RC_WRITE_FAILED;
  }
  return mtuck_try_tools(
    mtuck_write_tools,
    MTUCK_WRITE_TOOL_COUNT,
    input_fd,
    NULL,
    1
  );
}

#else

static int mtuck_read_native(mtuck_buffer *out) {
  out->data = NULL;
  out->len = 0;
  return MTUCK_RC_NO_BACKEND;
}

static int mtuck_write_native(const char *text, int32_t len) {
  (void)text;
  (void)len;
  return MTUCK_RC_NO_BACKEND;
}

#endif
#endif

/* ------------------------------------------------------------ 分发出口 */

/* 平台分派层：Windows / macOS 走原生 API，其余走图形服务器命令行后端。
 * 指向原生实现而不是直接写在 FFI 出口里，macOS 分支里才不用再套一层 #if。 */
static int mtuck_read_dispatch(mtuck_buffer *out) { return mtuck_read_native(out); }

static int mtuck_write_dispatch(const char *text, int32_t len) {
  return mtuck_write_native(text, len);
}

/* ------------------------------------------------------------- FFI 出口 */

static moonbit_bytes_t mtuck_bytes_or_empty(const char *data, int32_t len) {
  if (data == NULL || len <= 0) {
    return moonbit_make_bytes(0, 0);
  }
  moonbit_bytes_t bytes = moonbit_make_bytes(len, 0);
  memcpy(bytes, data, (size_t)len);
  return bytes;
}

/* MoonBit 侧用一个 8 字节的 Bytes 承接送回的字节数组：
 * FFI 的返回值要留给结果码，文本地址写在调用方给的缓冲区头 8 个字节里。
 * 失败（含“内容不是文本”）时写空数组并返回对应错误码。 */
#define MTUCK_PAYLOAD_OFFSET 8

MOONBIT_FFI_EXPORT int32_t mtuck_clipboard_read(moonbit_bytes_t bytes) {
  if (bytes == NULL || Moonbit_array_length(bytes) < MTUCK_PAYLOAD_OFFSET) {
    return MTUCK_RC_READ_FAILED;
  }
  mtuck_buffer buffer = {0, NULL};
  int rc = mtuck_read_dispatch(&buffer);
  if (rc != MTUCK_RC_OK) {
    *(moonbit_bytes_t *)bytes = moonbit_make_bytes(0, 0);
    return rc;
  }
  /* 含 NUL 的内容不是可记录的文本（图片、二进制转储），当作读到了非文本。 */
  if (buffer.len > 0 && memchr(buffer.data, '\0', (size_t)buffer.len) != NULL) {
    free(buffer.data);
    *(moonbit_bytes_t *)bytes = moonbit_make_bytes(0, 0);
    return MTUCK_RC_NO_TEXT;
  }
  *(moonbit_bytes_t *)bytes = mtuck_bytes_or_empty(buffer.data, buffer.len);
  free(buffer.data);
  return MTUCK_RC_OK;
}

/* 写剪贴板文本，text 是 UTF-8 字节。返回 0 成功，其他见文件头的错误码。 */
MOONBIT_FFI_EXPORT int32_t mtuck_clipboard_write(moonbit_bytes_t text) {
  int32_t len = Moonbit_array_length(text);
  return mtuck_write_dispatch((const char *)text, len);
}

/* 平台名，与 MoonBit 侧 `detect` 的约定一致：windows / macos / linux / 其他。 */
MOONBIT_FFI_EXPORT moonbit_bytes_t mtuck_os_name(void) {
#if defined(_WIN32)
  const char *name = "windows";
#elif defined(__APPLE__)
  const char *name = "macos";
#elif defined(__linux__)
  const char *name = "linux";
#else
  const char *name = "unknown";
#endif
  return mtuck_bytes_or_empty(name, (int32_t)strlen(name));
}

/* 路径是否存在。符号链接按“存在”算；`DISPLAY` 的 socket 判定用它。 */
MOONBIT_FFI_EXPORT int32_t mtuck_path_exists(moonbit_bytes_t path) {
  char buffer[4096];
  int32_t len = Moonbit_array_length(path);
  if (len <= 0 || len >= (int32_t)sizeof(buffer)) {
    return 0;
  }
  memcpy(buffer, path, (size_t)len);
  buffer[len] = '\0';
#if defined(_WIN32)
  return GetFileAttributesA(buffer) == INVALID_FILE_ATTRIBUTES ? 0 : 1;
#else
  return access(buffer, F_OK) == 0 ? 1 : 0;
#endif
}

/* 把 `mtuck_clipboard_read` 写回 slot 的字节数组取出来。空指针表示没有文本。 */
MOONBIT_FFI_EXPORT moonbit_bytes_t mtuck_clipboard_slot_bytes(moonbit_bytes_t slot) {
  if (slot == NULL || Moonbit_array_length(slot) < MTUCK_PAYLOAD_OFFSET) {
    return moonbit_make_bytes(0, 0);
  }
  moonbit_bytes_t payload = *(moonbit_bytes_t *)slot;
  if (payload == NULL) {
    return moonbit_make_bytes(0, 0);
  }
  return payload;
}

/* 原生后端（不依赖外部命令）的别名：Windows 是 "Windows"，macOS 是 "AppKit"。
 * macOS 上只有真正能加载 AppKit 时才报告，避免探测通过后每次读写都失败。 */
MOONBIT_FFI_EXPORT moonbit_bytes_t mtuck_clipboard_native_kind(void) {
#if defined(_WIN32)
  const char *kind = "Windows";
#elif defined(__APPLE__)
  const char *kind = mtuck_load_appkit() ? "AppKit" : "";
#else
  const char *kind = "";
#endif
  return mtuck_bytes_or_empty(kind, (int32_t)strlen(kind));
}
