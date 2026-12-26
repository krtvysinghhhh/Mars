// Keep the memory inherited before exec below the footprint of the tested CLI.
#include <sys/resource.h>
#include <sys/wait.h>
#include <stdio.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
int main(int argc, char **argv) {
    if (argc < 2) return 2;
    pid_t pid = fork();
    if (pid < 0) return 3;
    if (pid == 0) {
        int sink = open("/dev/null", O_WRONLY);
        if (sink < 0 || dup2(sink, STDOUT_FILENO) < 0) _exit(126);
        close(sink);
        execv(argv[1], argv + 1);
        _exit(127);
    }
    int status;
    struct rusage usage;
    while (wait4(pid, &status, 0, &usage) < 0)
        if (errno != EINTR) return 4;
    if (!WIFEXITED(status) || WEXITSTATUS(status) != 0 || usage.ru_maxrss <= 0) return 5;
    printf("%ld\n", (long)usage.ru_maxrss);
    return 0;
}
