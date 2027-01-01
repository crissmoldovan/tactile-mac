#include "DirectPeer.h"
#include <bsm/libbsm.h>
#include <fcntl.h>
#include <mach/mach.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

pid_t TDPeer(int fd, audit_token_t *peer) {
    audit_token_t me;
    mach_msg_type_number_t count = TASK_AUDIT_TOKEN_COUNT;
    socklen_t size = sizeof(*peer);
    if (task_info(mach_task_self(), TASK_AUDIT_TOKEN, (task_info_t)&me, &count) != KERN_SUCCESS ||
        count != TASK_AUDIT_TOKEN_COUNT ||
        getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, peer, &size) || size != sizeof(*peer) ||
        audit_token_to_euid(*peer) != geteuid() ||
        audit_token_to_asid(*peer) != audit_token_to_asid(me)) return 0;
    return audit_token_to_pid(*peer);
}

static int configure(int fd) {
    if (fd < 0) return -1;
    int yes = 1;
    if (fcntl(fd, F_SETFD, FD_CLOEXEC) < 0 || fcntl(fd, F_SETFL, O_NONBLOCK) < 0 ||
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes))) {
        close(fd);
        return -1;
    }
    return fd;
}

int TDAccept(int listener) {
    return configure(accept(listener, NULL, NULL));
}

// The server holds the private directory's advisory lock while bound.
void TDUnlink(const char *path, int listener) {
    struct stat s;
    if (listener >= 0 && !lstat(path, &s) && S_ISSOCK(s.st_mode) && s.st_uid == geteuid()) {
        unlink(path);
    }
}

int TDOpen(const char *path, int serving) {
    struct sockaddr_un addr = { .sun_family = AF_UNIX, .sun_len = sizeof(addr) };
    if (strlcpy(addr.sun_path, path, sizeof(addr.sun_path)) >= sizeof(addr.sun_path)) return -1;
    int fd = configure(socket(AF_UNIX, SOCK_STREAM, 0));
    if (fd < 0) return -1;
    if (serving) {
        TDUnlink(path, fd); // Only a stale socket after an unclean exit.
        if (!bind(fd, (struct sockaddr *)&addr, sizeof(addr))) {
            if (!chmod(path, 0600) && !listen(fd, 2)) return fd;
            TDUnlink(path, fd);
        }
    } else if (!connect(fd, (struct sockaddr *)&addr, sizeof(addr))) {
        return fd;
    }
    close(fd);
    return -1;
}
