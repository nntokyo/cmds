#ifndef CVTPTY_H
#define CVTPTY_H

#include <sys/types.h>

/// Starts `path` with `argv` and `envp` on the terminal `tty` as libghostty's pty.zig `childPreExec` does: every
/// signal back to its default and none blocked, a new session, `tty` its controlling terminal (TIOCSCTTY: on macOS
/// opening a terminal never makes it one, so posix_spawn cannot do this) and its standard input, output and error,
/// every other descriptor closed, then `cwd` (NULL: kept) and exec. Returns 0 and the child's pid, or the errno of
/// the step that failed (in the child: reported back through a pipe, the child reaped).
int cmds_vt_spawn(const char *path, char *const argv[], char *const envp[], const char *tty, const char *cwd,
                  pid_t *pid);

/// shm_open for reading (Swift cannot call variadic C functions). -1 and errno when it fails.
int cmds_vt_shm_open(const char *name);

#endif
