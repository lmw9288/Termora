#include "CNeuralPTY.h"

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <termios.h>
#include <unistd.h>
#include <util.h>

int neural_pty_spawn(
    const char *executable,
    char *const argv[],
    char *const envp[],
    const char *working_directory,
    uint16_t cols,
    uint16_t rows,
    uint16_t pixel_width,
    uint16_t pixel_height,
    pid_t *out_pid
) {
    struct winsize ws;
    memset(&ws, 0, sizeof(ws));
    ws.ws_col = cols > 0 ? cols : 80;
    ws.ws_row = rows > 0 ? rows : 24;
    ws.ws_xpixel = pixel_width;
    ws.ws_ypixel = pixel_height;

    int master_fd = -1;
    pid_t pid = forkpty(&master_fd, NULL, NULL, &ws);
    if (pid < 0) {
        return -1;
    }

    if (pid == 0) {
        // Child process: reset signal handlers and set working directory
        signal(SIGPIPE, SIG_DFL);
        signal(SIGINT, SIG_DFL);
        signal(SIGQUIT, SIG_DFL);
        signal(SIGTSTP, SIG_DFL);
        signal(SIGTTIN, SIG_DFL);
        signal(SIGTTOU, SIG_DFL);
        signal(SIGCHLD, SIG_DFL);

        if (working_directory != NULL && working_directory[0] != '\0') {
            chdir(working_directory);
        }

        if (envp != NULL) {
            execve(executable, argv, envp);
        } else {
            execv(executable, argv);
        }
        _exit(127);
    }

    // Parent process: mark master_fd non-blocking + close-on-exec
    int flags = fcntl(master_fd, F_GETFL, 0);
    if (flags >= 0) {
        fcntl(master_fd, F_SETFL, flags | O_NONBLOCK);
    }
    fcntl(master_fd, F_SETFD, FD_CLOEXEC);

    if (out_pid != NULL) {
        *out_pid = pid;
    }
    return master_fd;
}

int neural_pty_resize(
    int master_fd,
    uint16_t cols,
    uint16_t rows,
    uint16_t pixel_width,
    uint16_t pixel_height
) {
    if (master_fd < 0) {
        errno = EBADF;
        return -1;
    }
    struct winsize ws;
    memset(&ws, 0, sizeof(ws));
    ws.ws_col = cols > 0 ? cols : 1;
    ws.ws_row = rows > 0 ? rows : 1;
    ws.ws_xpixel = pixel_width;
    ws.ws_ypixel = pixel_height;
    return ioctl(master_fd, TIOCSWINSZ, &ws);
}

int neural_pty_query_termios(
    int master_fd,
    uint8_t *out_echo,
    uint8_t *out_icanon
) {
    if (master_fd < 0) {
        errno = EBADF;
        return -1;
    }
    struct termios tio;
    if (tcgetattr(master_fd, &tio) != 0) {
        return -1;
    }
    if (out_echo != NULL) {
        *out_echo = (tio.c_lflag & ECHO) ? 1 : 0;
    }
    if (out_icanon != NULL) {
        *out_icanon = (tio.c_lflag & ICANON) ? 1 : 0;
    }
    return 0;
}
