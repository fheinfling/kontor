#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <string.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <unistd.h>
int main(int argc, char **argv) {
    if (argc != 2) return 2;
    struct addrinfo hints, *res, *p;
    memset(&hints, 0, sizeof hints);
    hints.ai_socktype = SOCK_STREAM;
    if (getaddrinfo(argv[1], "443", &hints, &res) != 0) return 3;
    for (p = res; p; p = p->ai_next) {
        int s = socket(p->ai_family, p->ai_socktype, p->ai_protocol);
        if (s < 0) continue;
        if (s >= FD_SETSIZE || fcntl(s, F_SETFL, O_NONBLOCK) < 0) { close(s); continue; }
        if (connect(s, p->ai_addr, p->ai_addrlen) == 0) { close(s); return 0; }
        if (errno == EINPROGRESS) {
            fd_set w; FD_ZERO(&w); FD_SET(s, &w);
            struct timeval tv = {5, 0};
            if (select(s + 1, NULL, &w, NULL, &tv) == 1) {
                int err = 0; socklen_t len = sizeof err;
                if (getsockopt(s, SOL_SOCKET, SO_ERROR, &err, &len) == 0 && err == 0) { close(s); return 0; }
            }
        }
        close(s);
    }
    return 1;
}
