#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <linux/if_packet.h>
#include <net/ethernet.h>
#include <net/if.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#define SLOT 2048
#define RING 16384

struct pkt {
    int64_t due;
    int len;
    uint8_t data[SLOT];
};

struct flow {
    int64_t last;
    double tokens;
};

struct dir {
    int out_fd;
    double flow_rate;
    struct flow flows[1024];
    int64_t delay_ns;
    double rate_bps;
    double loss;
    long qlimit;
    int drop_over;
    int drop_udp_over;
    int police_port;
    double police_bps;
    double police_tokens;
    int64_t police_last;
    double udp_bps;
    double udp_tokens;
    int64_t udp_last;
    int64_t tx_free;
    struct pkt *ring;
    unsigned head;
    unsigned tail;
    unsigned long sent;
    unsigned long dropped_loss;
    unsigned long dropped_queue;
    unsigned long dropped_size;
};

static volatile sig_atomic_t stop_flag;

static void on_signal(int s)
{
    (void)s;
    stop_flag = 1;
}

static int64_t now_ns(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000000000LL + ts.tv_nsec;
}

static int open_sock(const char *ifname)
{
    int fd = socket(AF_PACKET, SOCK_RAW, htons(ETH_P_ALL));
    if (fd < 0) {
        perror("socket");
        exit(1);
    }
    struct sockaddr_ll sll;
    memset(&sll, 0, sizeof sll);
    sll.sll_family = AF_PACKET;
    sll.sll_protocol = htons(ETH_P_ALL);
    sll.sll_ifindex = if_nametoindex(ifname);
    if (!sll.sll_ifindex) {
        fprintf(stderr, "no such interface: %s\n", ifname);
        exit(1);
    }
    if (bind(fd, (struct sockaddr *)&sll, sizeof sll) < 0) {
        perror("bind");
        exit(1);
    }
    int sz = 16 * 1024 * 1024;
    setsockopt(fd, SOL_SOCKET, SO_RCVBUFFORCE, &sz, sizeof sz);
    setsockopt(fd, SOL_SOCKET, SO_SNDBUFFORCE, &sz, sizeof sz);
    return fd;
}

static void dir_init(struct dir *d, int out_fd)
{
    memset(d, 0, sizeof *d);
    d->out_fd = out_fd;
    d->qlimit = 256 * 1024;
    d->ring = calloc(RING, sizeof(struct pkt));
    if (!d->ring) {
        perror("calloc");
        exit(1);
    }
}

static void enqueue(struct dir *d, const uint8_t *buf, int len, int64_t now)
{
    if (len > SLOT || len < 14) {
        d->dropped_size++;
        return;
    }
    int is_ip = 0;
    int ip_len = 0;
    int proto = 0;
    if (len >= 34 && buf[12] == 0x08 && buf[13] == 0x00) {
        is_ip = 1;
        ip_len = (buf[16] << 8) | buf[17];
        proto = buf[23];
    }
    if (is_ip) {
        if (d->drop_over && ip_len > d->drop_over) {
            d->dropped_size++;
            return;
        }
        if (d->drop_udp_over && proto == 17 && ip_len > d->drop_udp_over) {
            d->dropped_size++;
            return;
        }
        if (d->police_port && (proto == 6 || proto == 17)) {
            int ihl = (buf[14] & 0x0f) * 4;
            if (len >= 14 + ihl + 4) {
                int sp = (buf[14 + ihl] << 8) | buf[15 + ihl];
                int dp = (buf[16 + ihl] << 8) | buf[17 + ihl];
                if (sp == d->police_port || dp == d->police_port) {
                    double burst = 32 * 1024;
                    d->police_tokens += (double)(now - d->police_last) * d->police_bps / 8e9;
                    if (d->police_tokens > burst)
                        d->police_tokens = burst;
                    d->police_last = now;
                    if (d->police_tokens < len) {
                        d->dropped_queue++;
                        return;
                    }
                    d->police_tokens -= len;
                }
            }
        }
        if (d->udp_bps > 0 && proto == 17) {
            double burst = 64 * 1024;
            d->udp_tokens += (double)(now - d->udp_last) * d->udp_bps / 8e9;
            if (d->udp_tokens > burst)
                d->udp_tokens = burst;
            d->udp_last = now;
            if (d->udp_tokens < len) {
                d->dropped_queue++;
                return;
            }
            d->udp_tokens -= len;
        }
        if (d->flow_rate > 0 && proto == 6 && len >= 38) {
            uint32_t h = 2166136261u;
            for (int i = 26; i < 38; i++)
                h = (h ^ buf[i]) * 16777619u;
            struct flow *f = &d->flows[h & 1023];
            double burst = 48 * 1024;
            f->tokens += (double)(now - f->last) * d->flow_rate / 8e9;
            if (f->tokens > burst)
                f->tokens = burst;
            f->last = now;
            if (f->tokens < len) {
                d->dropped_queue++;
                return;
            }
            f->tokens -= len;
        }
        if (d->loss > 0 && drand48() < d->loss) {
            d->dropped_loss++;
            return;
        }
    }
    unsigned used = d->tail - d->head;
    if (used >= RING) {
        d->dropped_queue++;
        return;
    }
    int64_t due = now + d->delay_ns;
    if (d->rate_bps > 0) {
        int64_t start = d->tx_free > now ? d->tx_free : now;
        double backlog = (double)(start - now) * d->rate_bps / 8e9;
        if (backlog + len > (double)d->qlimit) {
            d->dropped_queue++;
            return;
        }
        d->tx_free = start + (int64_t)((double)(len * 8) * 1e9 / d->rate_bps);
        due = d->tx_free + d->delay_ns;
    }
    struct pkt *p = &d->ring[d->tail % RING];
    p->due = due;
    p->len = len;
    memcpy(p->data, buf, len);
    d->tail++;
}

static void flush(struct dir *d, int64_t now)
{
    while (d->head != d->tail) {
        struct pkt *p = &d->ring[d->head % RING];
        if (p->due > now)
            break;
        if (send(d->out_fd, p->data, p->len, MSG_DONTWAIT) >= 0)
            d->sent++;
        d->head++;
    }
}

static void drain(int fd, struct dir *d)
{
    static uint8_t buf[65536];
    for (int i = 0; i < 256; i++) {
        struct sockaddr_ll from;
        socklen_t fl = sizeof from;
        ssize_t n = recvfrom(fd, buf, sizeof buf, MSG_DONTWAIT, (struct sockaddr *)&from, &fl);
        if (n < 0)
            break;
        if (from.sll_pkttype == PACKET_OUTGOING)
            continue;
        enqueue(d, buf, (int)n, now_ns());
    }
}

static void parse_opt(struct dir *a, struct dir *b, const char *key, const char *val)
{
    struct dir *t[2] = {a, b};
    int lo = 0, hi = 1;
    if (!strncmp(key, "a2b-", 4)) {
        hi = 0;
        key += 4;
    } else if (!strncmp(key, "b2a-", 4)) {
        lo = 1;
        key += 4;
    }
    for (int i = lo; i <= hi; i++) {
        struct dir *d = t[i];
        if (!strcmp(key, "delay"))
            d->delay_ns = (int64_t)(atof(val) * 1e6);
        else if (!strcmp(key, "rate"))
            d->rate_bps = atof(val) * 1e6;
        else if (!strcmp(key, "udp-police"))
            d->udp_bps = atof(val) * 1e6;
        else if (!strcmp(key, "flow-police"))
            d->flow_rate = atof(val) * 1e6;
        else if (!strcmp(key, "loss"))
            d->loss = atof(val) / 100.0;
        else if (!strcmp(key, "queue"))
            d->qlimit = (long)(atof(val) * 1024);
        else if (!strcmp(key, "drop-over"))
            d->drop_over = atoi(val);
        else if (!strcmp(key, "drop-udp-over"))
            d->drop_udp_over = atoi(val);
        else if (!strcmp(key, "port-police")) {
            double mbit = 0;
            if (sscanf(val, "%d:%lf", &d->police_port, &mbit) != 2) {
                fprintf(stderr, "port-police wants PORT:MBIT\n");
                exit(1);
            }
            d->police_bps = mbit * 1e6;
        }
        else {
            fprintf(stderr, "unknown option: %s\n", key);
            exit(1);
        }
    }
}

int main(int argc, char **argv)
{
    if (argc < 3) {
        fprintf(stderr, "usage: impair IF_A IF_B [--[a2b-|b2a-]delay MS|rate MBIT|loss PCT|queue KB|flow-police MBIT|drop-over BYTES|drop-udp-over BYTES|port-police PORT:MBIT|udp-police MBIT]...\n");
        return 2;
    }
    int fa = open_sock(argv[1]);
    int fb = open_sock(argv[2]);
    struct dir a2b, b2a;
    dir_init(&a2b, fb);
    dir_init(&b2a, fa);
    for (int i = 3; i + 1 < argc; i += 2) {
        if (strncmp(argv[i], "--", 2)) {
            fprintf(stderr, "bad argument: %s\n", argv[i]);
            return 2;
        }
        parse_opt(&a2b, &b2a, argv[i] + 2, argv[i + 1]);
    }
    srand48(12345);
    signal(SIGINT, on_signal);
    signal(SIGTERM, on_signal);
    struct pollfd pf[2] = {{fa, POLLIN, 0}, {fb, POLLIN, 0}};
    while (!stop_flag) {
        int64_t now = now_ns();
        int64_t wait = 50 * 1000000LL;
        struct dir *ds[2] = {&a2b, &b2a};
        for (int i = 0; i < 2; i++) {
            if (ds[i]->head != ds[i]->tail) {
                int64_t w = ds[i]->ring[ds[i]->head % RING].due - now;
                if (w < wait)
                    wait = w;
            }
        }
        if (wait < 0)
            wait = 0;
        struct timespec ts = {wait / 1000000000LL, wait % 1000000000LL};
        ppoll(pf, 2, &ts, NULL);
        drain(fa, &a2b);
        drain(fb, &b2a);
        now = now_ns();
        flush(&a2b, now);
        flush(&b2a, now);
    }
    fprintf(stderr, "a2b sent=%lu loss=%lu queue=%lu size=%lu\n", a2b.sent, a2b.dropped_loss, a2b.dropped_queue, a2b.dropped_size);
    fprintf(stderr, "b2a sent=%lu loss=%lu queue=%lu size=%lu\n", b2a.sent, b2a.dropped_loss, b2a.dropped_queue, b2a.dropped_size);
    return 0;
}
