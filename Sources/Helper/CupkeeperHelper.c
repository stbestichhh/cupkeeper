#include <launch.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <sys/time.h>
#include <fcntl.h>
#include <unistd.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <signal.h>

static int set_sleep_prevention(int enabled) {
    pid_t child = fork();
    if (child < 0) return 0;
    if (child == 0) {
        int nullfd = open("/dev/null", O_RDWR);
        if (nullfd >= 0) {
            dup2(nullfd, STDOUT_FILENO);
            dup2(nullfd, STDERR_FILENO);
            close(nullfd);
        }
        char *const args[] = {"/usr/bin/pmset", "-a", "disablesleep", enabled ? "1" : "0", NULL};
        execv(args[0], args);
        _exit(127);
    }
    int status = 0;
    pid_t waited;
    do { waited = waitpid(child, &status, 0); } while (waited < 0 && errno == EINTR);
    return waited == child && WIFEXITED(status) && WEXITSTATUS(status) == 0;
}

static void handle_client(int fd) {
    // Clients are served one at a time, so a silent one must not hold up the rest.
    struct timeval timeout = {.tv_sec = 2, .tv_usec = 0};
    (void)setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
    (void)setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
    char request = 0;
    ssize_t count = read(fd, &request, 1);
    char response = '0';
    if (count == 1) {
        if (request == 'P') response = '1';
        else if (request == '1') response = set_sleep_prevention(1) ? '1' : '0';
        else if (request == '0') response = set_sleep_prevention(0) ? '1' : '0';
    }
    (void)write(fd, &response, 1);
    close(fd);
}

static int run_daemon(void) {
    int *fds = NULL;
    size_t count = 0;
    if (launch_activate_socket("CupkeeperSocket", &fds, &count) != 0 || count == 0) return 1;
    for (;;) {
        int client = accept(fds[0], NULL, NULL);
        if (client < 0) {
            if (errno == EINTR) continue;
            return 1;
        }
        handle_client(client);
    }
}

static int send_request(char request) {
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return 1;
    struct timeval timeout = {.tv_sec = 2, .tv_usec = 0};
    (void)setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
    (void)setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
    struct sockaddr_un address;
    memset(&address, 0, sizeof(address));
    address.sun_family = AF_UNIX;
    strlcpy(address.sun_path, "/var/run/cupkeeper.sock", sizeof(address.sun_path));
    if (connect(fd, (struct sockaddr *)&address, sizeof(address)) != 0 || write(fd, &request, 1) != 1) {
        close(fd);
        return 1;
    }
    char response = 0;
    int result = read(fd, &response, 1) == 1 && response == '1' ? 0 : 1;
    close(fd);
    return result;
}

int main(int argc, char **argv) {
    signal(SIGPIPE, SIG_IGN);
    if (argc == 2 && strcmp(argv[1], "--daemon") == 0) return run_daemon();
    if (argc == 2 && strcmp(argv[1], "--enable") == 0) return send_request('1');
    if (argc == 2 && strcmp(argv[1], "--disable") == 0) return send_request('0');
    if (argc == 2 && strcmp(argv[1], "--ping") == 0) return send_request('P');
    return 2;
}
