#ifndef CNEURAL_PTY_H
#define CNEURAL_PTY_H

#include <sys/types.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Spawns a child process attached to a new pseudo-terminal.
/// Returns the master file descriptor (>= 0) on success, or -1 on error.
/// Populates `out_pid` with the child process ID.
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
);

/// Updates the window size of the PTY master descriptor.
/// Returns 0 on success, -1 on failure.
int neural_pty_resize(
    int master_fd,
    uint16_t cols,
    uint16_t rows,
    uint16_t pixel_width,
    uint16_t pixel_height
);

/// Queries live tty ECHO and ICANON flags from the PTY master descriptor.
/// Returns 0 on success, -1 on failure.
int neural_pty_query_termios(
    int master_fd,
    uint8_t *out_echo,
    uint8_t *out_icanon
);

#ifdef __cplusplus
}
#endif

#endif
