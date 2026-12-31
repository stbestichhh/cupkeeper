#include <launch.h>
#include <sys/socket.h>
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

// The launchd plist lists the approved user IDs after --daemon.
static int is_approved(int fd, int argc, char **argv) {
    uid_t uid;
    gid_t gid;
    if (getpeereid(fd, &uid, &gid) != 0) return 0;
    for (int i = 2; i < argc; i++) {
        if (strtoul(argv[i], NULL, 10) == uid) return 1;
    }
    return 0;
}

static int run_daemon(int argc, char **argv) {
    int *fds = NULL;
    size_t count = 0;
    if (launch_activate_socket("CupkeeperSocket", &fds, &count) != 0 || count == 0) return 1;
    for (;;) {
        int client = accept(fds[0], NULL, NULL);
        if (client < 0) {
            if (errno == EINTR) continue;
            return 1;
        }
        if (is_approved(client, argc, argv)) handle_client(client);
        else close(client);
    }
}

int main(int argc, char **argv) {
    signal(SIGPIPE, SIG_IGN);
    if (argc >= 2 && strcmp(argv[1], "--daemon") == 0) return run_daemon(argc, argv);
    return 2;
}
