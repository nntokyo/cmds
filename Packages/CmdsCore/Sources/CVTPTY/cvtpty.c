#include "cvtpty.h"

#include <TargetConditionals.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <unistd.h>

#if TARGET_OS_OSX

// Only async-signal-safe calls between fork and exec: the app has other threads.
static void child_fail(int report, int code) {
    (void)write(report, &code, sizeof code);
    _exit(127);
}

int cmds_vt_spawn(const char *path, char *const argv[], char *const envp[], const char *tty, const char *cwd,
                  pid_t *pid) {
    int pipefd[2];
    if (pipe(pipefd) != 0) return errno;
    // The child's end closes when exec succeeds, so the parent reads nothing then.
    if (fcntl(pipefd[0], F_SETFD, FD_CLOEXEC) != 0 || fcntl(pipefd[1], F_SETFD, FD_CLOEXEC) != 0) {
        int code = errno;
        close(pipefd[0]);
        close(pipefd[1]);
        return code;
    }
    int limit = getdtablesize();
    if (limit < 0 || limit > 65536) limit = 65536;

    pid_t child = fork();
    if (child < 0) {
        int code = errno;
        close(pipefd[0]);
        close(pipefd[1]);
        return code;
    }
    if (child == 0) {
        int report = pipefd[1];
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
        if (setsid() < 0) child_fail(report, errno);
        int fd = open(tty, O_RDWR);
        if (fd < 0) child_fail(report, errno);
        if (ioctl(fd, TIOCSCTTY, 0) != 0) child_fail(report, errno);
        if (dup2(fd, 0) < 0 || dup2(fd, 1) < 0 || dup2(fd, 2) < 0) child_fail(report, errno);
        for (int other = 3; other < limit; other++) {
            if (other != report) (void)close(other);
        }
        if (cwd != NULL && chdir(cwd) != 0) child_fail(report, errno);
        execve(path, argv, envp);
        child_fail(report, errno);
    }

    close(pipefd[1]);
    int code = 0;
    ssize_t got;
    do {
        got = read(pipefd[0], &code, sizeof code);
    } while (got < 0 && errno == EINTR);
    close(pipefd[0]);
    if (got == (ssize_t)sizeof code) {
        int status;
        while (waitpid(child, &status, 0) < 0 && errno == EINTR) {}
        return code != 0 ? code : EIO;
    }
    *pid = child;
    return 0;
}

#else

int cmds_vt_spawn(const char *path, char *const argv[], char *const envp[], const char *tty, const char *cwd,
                  pid_t *pid) {
    (void)path; (void)argv; (void)envp; (void)tty; (void)cwd; (void)pid;
    return ENOTSUP;
}

#endif
