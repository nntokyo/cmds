#include "cvtpty.h"

#include <TargetConditionals.h>
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <pthread.h>
#include <signal.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <unistd.h>

int cmds_vt_shm_open(const char *name) { return shm_open(name, O_RDONLY, 0); }

#if TARGET_OS_OSX

// macOS only: iOS has no libproc.h (and no fork for apps).
#include <libproc.h>

// Only async-signal-safe calls between fork and exec: the app has other threads.
static void child_fail(int report, int code) {
    const char *bytes = (const char *)&code;
    size_t done = 0;
    while (done < sizeof code) {
        ssize_t wrote = write(report, bytes + done, sizeof code - done);
        if (wrote > 0) {
            done += (size_t)wrote;
        } else if (wrote < 0 && errno == EINTR) {
            continue;
        } else {
            break;
        }
    }
    _exit(127);
}

/// `fd` moved to a descriptor of 3 or more, close-on-exec; -1 on failure (`fd` is closed either way).
static int above_stdio(int fd) {
    int moved = fcntl(fd, F_DUPFD_CLOEXEC, 3);
    int code = errno;
    close(fd);
    errno = code;
    return moved;
}

/// Where the child stops closing descriptors (as POSIX_SPAWN_CLOEXEC_DEFAULT closes them all): past the highest
/// one open now with room for those other threads open meanwhile, and never past the open-files limit; without the
/// list, the limit itself (at most 2^20).
static rlim_t close_limit(void) {
    struct rlimit files;
    rlim_t limit = getrlimit(RLIMIT_NOFILE, &files) == 0 ? files.rlim_cur : (rlim_t)getdtablesize();
    if (limit == RLIM_INFINITY || limit > (1 << 20)) limit = 1 << 20;
    int size = proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, NULL, 0);
    if (size <= 0) return limit;
    size += 64 * (int)sizeof(struct proc_fdinfo);
    struct proc_fdinfo *fds = malloc((size_t)size);
    if (fds == NULL) return limit;
    int got = proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, fds, size);
    int highest = 2;
    for (int i = 0; got > 0 && i < got / (int)sizeof(struct proc_fdinfo); i++) {
        if (fds[i].proc_fd > highest) highest = fds[i].proc_fd;
    }
    free(fds);
    if (got <= 0) return limit;
    rlim_t wanted = (rlim_t)highest + 1 + 4096;
    return wanted < limit ? wanted : limit;
}

int cmds_vt_spawn(const char *path, char *const argv[], char *const envp[], const char *tty, const char *cwd,
                  pid_t *pid) {
    int pipefd[2];
    if (pipe(pipefd) != 0) return errno;
    // Both ends above 0–2 (the child's dup2 onto them must not close the report end) and close-on-exec, so the
    // parent reads nothing once exec succeeds. macOS has no pipe2: another thread that spawns without closing
    // descriptors between pipe() and here could inherit them, as with libghostty's own pipe on macOS.
    int reader = above_stdio(pipefd[0]);
    if (reader < 0) {
        int code = errno;
        close(pipefd[1]);
        return code;
    }
    int report = above_stdio(pipefd[1]);
    if (report < 0) {
        int code = errno;
        close(reader);
        return code;
    }
    rlim_t limit = close_limit();

    // No handler of the app may run in the child before its signals are back to their defaults.
    sigset_t all, saved;
    sigfillset(&all);
    pthread_sigmask(SIG_SETMASK, &all, &saved);
    pid_t child = fork();
    if (child == 0) {
        struct sigaction action;
        action.sa_handler = SIG_DFL;
        action.sa_flags = 0;
        sigemptyset(&action.sa_mask);
        for (int sig = 1; sig < NSIG; sig++) {
            if (sig != SIGKILL && sig != SIGSTOP) (void)sigaction(sig, &action, NULL);
        }
        sigset_t none;
        sigemptyset(&none);
        (void)sigprocmask(SIG_SETMASK, &none, NULL);
        close(reader);
        if (setsid() < 0) child_fail(report, errno);
        int fd = open(tty, O_RDWR);
        if (fd < 0) child_fail(report, errno);
        if (ioctl(fd, TIOCSCTTY, 0) != 0) child_fail(report, errno);
        if (dup2(fd, 0) < 0 || dup2(fd, 1) < 0 || dup2(fd, 2) < 0) child_fail(report, errno);
        if (fd > 2) close(fd);
        for (rlim_t other = 3; other < limit; other++) {
            if ((int)other != report) (void)close((int)other);
        }
        if (cwd != NULL && chdir(cwd) != 0) child_fail(report, errno);
        execve(path, argv, envp);
        child_fail(report, errno);
    }
    int forkError = child < 0 ? errno : 0;
    pthread_sigmask(SIG_SETMASK, &saved, NULL);
    close(report);
    if (child < 0) {
        close(reader);
        return forkError;
    }

    // Nothing to read: exec succeeded. A whole code: the child failed and has exited.
    int code = 0;
    char *bytes = (char *)&code;
    size_t total = 0;
    int readError = 0;
    while (total < sizeof code) {
        ssize_t got = read(reader, bytes + total, sizeof code - total);
        if (got > 0) {
            total += (size_t)got;
        } else if (got < 0 && errno == EINTR) {
            continue;
        } else {
            if (got < 0) readError = errno;
            break;
        }
    }
    close(reader);
    if (total == 0 && readError == 0) {
        *pid = child;
        return 0;
    }
    // Failed (or its state is unknown): the child is ended and reaped, never left running or a zombie.
    if (total < sizeof code) kill(child, SIGKILL);
    int status;
    while (waitpid(child, &status, 0) < 0 && errno == EINTR) {}
    if (total == sizeof code) return code != 0 ? code : EIO;
    return readError != 0 ? readError : EIO;
}

#else

int cmds_vt_spawn(const char *path, char *const argv[], char *const envp[], const char *tty, const char *cwd,
                  pid_t *pid) {
    (void)path; (void)argv; (void)envp; (void)tty; (void)cwd; (void)pid;
    return ENOTSUP;
}

#endif
