/*
 * K50U-Toolbox Native Event-Driven Charging Daemon (k50u_chgd) v3.7.0
 * Target: Redmi K50 Ultra (diting / SM8475 / qcom-battery), aarch64-linux-musl static
 *
 * Architecture:
 *  - Zero third-party dependencies (pure POSIX + Linux netlink/inotify/signalfd/poll)
 *  - Single-process poll() loop:
 *      1. PF_NETLINK (NETLINK_KOBJECT_UEVENT) filtered to SUBSYSTEM=power_supply
 *      2. inotify on CONF_DIR (config.conf, game_pkgs.list, .charge_test.lock)
 *      3. signalfd (SIGTERM/SIGINT/SIGHUP/SIGUSR1/SIGCHLD)
 *  - Unplugged standby: infinite poll(-1) -> 0 timer wakeups/day
 *  - Fixed-point integer PI + temperature-slope feedforward closed-loop current control
 *    with deadband (180mA), 50mA PMIC step rounding, asymmetric slew-rate clamp,
 *    and anti-windup (saturation + mi_thermald yield)
 */

#define _GNU_SOURCE
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <limits.h>
#include <linux/netlink.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/inotify.h>
#include <sys/signalfd.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

/* v3.7.3：版本号由 CI 从 module.prop 注入（单一事实来源），避免二进制 --version 与模块版本漂移 */
#ifndef DAEMON_VERSION
#define DAEMON_VERSION      "dev"
#endif
#define MAX_GAMES           128
#define MAX_PKG_LEN         128
#define PI_HIST_LEN         6
#define PI_MIN_MA           1000
#define PI_FALLBACK_MAX_MA  6000
#define PI_DEADBAND_MA      180
#define PI_SLEW_DOWN_MA     500
#define PI_SLEW_EMERG_MA    800
#define PI_SLEW_UP_MA       250
#define PI_KP_MA_PER_DECI   180    /* 180 mA per 0.1 C = 1800 mA/C */
#define PI_KI_UA_PER_DECI_S 15000  /* 15 mA / (0.1 C * s) */
#define PI_KFF_MA_PER_DPM   40     /* 40 mA per (0.1 C / min) warming rate */
#define PI_FF_MAX_CUT_MA    1500

/* Runtime paths (overridable for local regression testing) */
static char g_sysfs_root[256]   = "/sys";
static char g_conf_dir[256]     = "/data/adb/apple_k50u_toolbox";
static char g_proc_root[256]    = "/proc";
static char g_toolbox_path[256] = "/data/adb/modules/apple_k50u_toolbox/scripts/toolbox.sh";
static char g_cmd_log_path[256] = "";
static bool g_test_mode         = false;
static bool g_no_netlink        = false;
static int  g_pi_period_ms      = 3000;
static int  g_unplug_deb_ms     = 3000;
static int  g_test_hhmm         = -1;

typedef struct {
    int  charge_limit;
    char charge_backend[32];
    int  thermal_guard;
    int  thermal_bypass_temp;
    int  thermal_target_temp; /* 0, 36, 37, 38, 39 */
    int  step_thermal_limit;  /* legacy v3.6.4 compatibility */
    int  game_bypass;
    int  bypass_force;
    int  bypass_notify;
    int  slow_charge_ma;
    int  override_full;
    int  low_bat_guard;
    char refresh_mode[16];
    char sleep_charge_win[16];
} Config;

typedef struct {
    bool     active;
    bool     has_written;
    bool     yielded;
    int      last_target_c;
    int64_t  i_acc_ua;         /* integral accumulator in uA */
    int64_t  last_out_ma;
    int64_t  last_written_ma;
    int64_t  last_step_ms;
    int      hist_t[PI_HIST_LEN];
    int64_t  hist_ms[PI_HIST_LEN];
    int      hist_cnt;
} PiState;

typedef enum {
    SLOW_OK = 0,
    SLOW_ERR = 1,
    SLOW_YIELD = 2
} SlowRc;

static Config  g_cfg;
static PiState g_pi;
static char    g_games[MAX_GAMES][MAX_PKG_LEN];
static int     g_game_cnt = 0;

/* Slow-charge node state */
static char    g_slow_node[512] = "";
static bool    g_slow_probed    = false;
static bool    g_slow_owned     = false;
static bool    g_slow_is_ua     = true;
static int64_t g_slow_orig_val  = 0;
static int64_t g_slow_boot_max  = 0;
static int64_t g_last_written_raw = 0;

/* Daemon runtime state */
static bool    g_paused           = false;
static char    g_pause_cause[16]  = "";
static bool    g_unplug_pending   = false;
static int64_t g_unplug_start_ms  = 0;
static bool    g_low_bat_active   = false;
static char    g_saved_refresh[16]= "";
static int64_t g_last_game_chk_ms = 0;
static bool    g_last_game_fg     = false;
static int64_t g_last_scr_chk_ms  = 0;
static bool    g_last_scr_on      = false;
static volatile bool g_running    = true;

/* ---------- Time & Low-Level I/O Helpers ---------- */

static int64_t now_mono_ms(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0;
    return (int64_t)ts.tv_sec * 1000LL + (int64_t)(ts.tv_nsec / 1000000LL);
}

static bool file_exists(const char *path) {
    struct stat st;
    return stat(path, &st) == 0;
}

static bool read_str_file(const char *path, char *buf, size_t sz) {
    if (!buf || sz == 0) return false;
    buf[0] = '\0';
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return false;
    ssize_t n = read(fd, buf, sz - 1);
    close(fd);
    if (n <= 0) {
        buf[0] = '\0';
        return (n == 0);
    }
    buf[n] = '\0';
    char *nl = strchr(buf, '\n');
    if (nl) *nl = '\0';
    size_t len = strlen(buf);
    while (len > 0 && (buf[len - 1] == '\r' || buf[len - 1] == '\n')) {
        buf[--len] = '\0';
    }
    return true;
}

static int64_t read_num_file(const char *path) {
    char buf[128];
    if (!read_str_file(path, buf, sizeof(buf)) || buf[0] == '\0') return 0;
    char *p = buf;
    while (*p && isspace((unsigned char)*p)) p++;
    char *end = NULL;
    errno = 0;
    long long v = strtoll(p, &end, 10);
    if (errno != 0 || end == p) return 0;
    return (int64_t)v;
}

static bool write_str_raw(const char *path, const char *val, bool allow_chmod) {
    struct stat st;
    if (stat(path, &st) != 0 || !S_ISREG(st.st_mode)) return false;
    if (allow_chmod && (st.st_mode & S_IWUSR) == 0) {
        (void)chmod(path, 0644);
    }
    int fd = open(path, O_WRONLY | O_TRUNC | O_CLOEXEC);
    if (fd < 0) {
        fd = open(path, O_WRONLY | O_CLOEXEC);
        if (fd < 0) return false;
    }
    size_t len = strlen(val);
    ssize_t w = write(fd, val, len);
    close(fd);
    return (w == (ssize_t)len);
}

static bool write_node_idempotent(const char *path, const char *val) {
    char cur[128];
    if (!file_exists(path)) return false;
    if (read_str_file(path, cur, sizeof(cur)) && strcmp(cur, val) == 0) {
        return true;
    }
    if (!write_str_raw(path, val, true)) return false;
    if (!read_str_file(path, cur, sizeof(cur))) return false;
    return strcmp(cur, val) == 0;
}

static bool write_num_node_idempotent(const char *path, int64_t val, int64_t tol, int64_t *out_actual) {
    if (!file_exists(path)) return false;
    int64_t cur = read_num_file(path);
    if (cur == val) {
        if (out_actual) *out_actual = cur;
        return true;
    }
    char buf[64];
    snprintf(buf, sizeof(buf), "%" PRId64, val);
    if (!write_str_raw(path, buf, false)) return false;
    int64_t rb = read_num_file(path);
    int64_t diff = rb - val;
    if (diff < 0) diff = -diff;
    if (diff <= tol) {
        if (out_actual) *out_actual = rb;
        return true;
    }
    return false;
}

static bool write_file_atomic_idempotent(const char *path, const char *content) {
    char existing[512];
    if (read_str_file(path, existing, sizeof(existing))) {
        char cmp[512];
        snprintf(cmp, sizeof(cmp), "%s", content);
        size_t l = strlen(cmp);
        while (l > 0 && (cmp[l - 1] == '\n' || cmp[l - 1] == '\r')) cmp[--l] = '\0';
        if (strcmp(existing, cmp) == 0) return true;
    }
    char tmp[600];
    snprintf(tmp, sizeof(tmp), "%s.tmp.%d", path, (int)getpid());
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (fd < 0) return false;
    size_t len = strlen(content);
    ssize_t w = write(fd, content, len);
    close(fd);
    if (w != (ssize_t)len) {
        unlink(tmp);
        return false;
    }
    if (rename(tmp, path) != 0) {
        unlink(tmp);
        return false;
    }
    return true;
}

static void unlink_if_exists(const char *path) {
    if (access(path, F_OK) == 0) {
        (void)unlink(path);
    }
}

static void log_test_cmd(const char *fmt, ...) {
    if (g_cmd_log_path[0] == '\0') return;
    FILE *fp = fopen(g_cmd_log_path, "a");
    if (!fp) return;
    va_list ap;
    va_start(ap, fmt);
    vfprintf(fp, fmt, ap);
    fprintf(fp, "\n");
    va_end(ap);
    fclose(fp);
}

static void spawn_detached(char *const argv[]) {
    pid_t pid = fork();
    if (pid == 0) {
        sigset_t empty;
        sigemptyset(&empty);
        sigprocmask(SIG_SETMASK, &empty, NULL);
        int devnull = open("/dev/null", O_RDWR);
        if (devnull >= 0) {
            dup2(devnull, STDIN_FILENO);
            dup2(devnull, STDOUT_FILENO);
            dup2(devnull, STDERR_FILENO);
            if (devnull > 2) close(devnull);
        }
        execvp(argv[0], argv);
        _exit(127);
    }
}

static void read_boot_id(char *out, size_t sz) {
    char p[512];
    snprintf(p, sizeof(p), "%s/sys/kernel/random/boot_id", g_proc_root);
    if (!read_str_file(p, out, sz) || out[0] == '\0') {
        snprintf(out, sz, "boot_default");
    }
}

/* ---------- Config Lock & Atomic Config Update (v3.6.4 Compatible) ---------- */

static bool acquire_conf_lock(void) {
    char lock_dir[512], pid_file[560];
    snprintf(lock_dir, sizeof(lock_dir), "%s/.conf.lock", g_conf_dir);
    snprintf(pid_file, sizeof(pid_file), "%s/pid", lock_dir);

    for (int i = 0; i < 20; i++) {
        if (mkdir(lock_dir, 0755) == 0) {
            char pbuf[32];
            snprintf(pbuf, sizeof(pbuf), "%d\n", (int)getpid());
            int fd = open(pid_file, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
            if (fd >= 0) {
                ssize_t _w = write(fd, pbuf, strlen(pbuf));
                (void)_w;
                close(fd);
            }
            return true;
        }
        if (i >= 5) {
            int64_t lpid = read_num_file(pid_file);
            if (lpid <= 0 || kill((pid_t)lpid, 0) != 0) {
                (void)unlink(pid_file);
                (void)rmdir(lock_dir);
                continue;
            }
        }
        struct timespec req = { 0, 100000000L }; /* 100ms */
        nanosleep(&req, NULL);
    }
    return false;
}

static void release_conf_lock(void) {
    char lock_dir[512], pid_file[560];
    snprintf(lock_dir, sizeof(lock_dir), "%s/.conf.lock", g_conf_dir);
    snprintf(pid_file, sizeof(pid_file), "%s/pid", lock_dir);
    int64_t lpid = read_num_file(pid_file);
    if (lpid <= 0 || lpid == (int64_t)getpid()) {
        (void)unlink(pid_file);
        (void)rmdir(lock_dir);
    }
}

static void atomic_set_conf_key(const char *key, const char *val) {
    char cpath[512], tpath[560];
    snprintf(cpath, sizeof(cpath), "%s/config.conf", g_conf_dir);
    snprintf(tpath, sizeof(tpath), "%s/config.conf.tmp.%d", g_conf_dir, (int)getpid());

    bool locked = acquire_conf_lock();
    FILE *in = fopen(cpath, "r");
    if (!in) {
        if (locked) release_conf_lock();
        return;
    }
    FILE *out = fopen(tpath, "w");
    if (!out) {
        fclose(in);
        if (locked) release_conf_lock();
        return;
    }

    char line[512];
    size_t klen = strlen(key);
    bool replaced = false;
    while (fgets(line, sizeof(line), in)) {
        if (strncmp(line, key, klen) == 0 && line[klen] == '=') {
            fprintf(out, "%s=%s\n", key, val);
            replaced = true;
        } else {
            fputs(line, out);
        }
    }
    if (!replaced) {
        fprintf(out, "%s=%s\n", key, val);
    }
    fclose(in);
    fflush(out);
    fclose(out);
    (void)rename(tpath, cpath);
    if (locked) release_conf_lock();
}

/* ---------- Config & Game List Loading ---------- */

static void set_config_defaults(Config *c) {
    memset(c, 0, sizeof(*c));
    snprintf(c->charge_backend, sizeof(c->charge_backend), "auto");
    snprintf(c->refresh_mode, sizeof(c->refresh_mode), "keep");
    snprintf(c->sleep_charge_win, sizeof(c->sleep_charge_win), "off");
}

static void load_config(void) {
    Config nc;
    set_config_defaults(&nc);

    char cpath[512];
    snprintf(cpath, sizeof(cpath), "%s/config.conf", g_conf_dir);
    FILE *fp = fopen(cpath, "r");
    bool has_target_key = false;

    if (fp) {
        char line[512];
        while (fgets(line, sizeof(line), fp)) {
            char *p = line;
            while (*p && isspace((unsigned char)*p)) p++;
            if (*p == '\0' || *p == '#') continue;
            char *eq = strchr(p, '=');
            if (!eq) continue;
            *eq = '\0';
            char *val = eq + 1;
            size_t vl = strlen(val);
            while (vl > 0 && (val[vl - 1] == '\n' || val[vl - 1] == '\r' || isspace((unsigned char)val[vl - 1]))) {
                val[--vl] = '\0';
            }
            if (strcmp(p, "CHARGE_LIMIT") == 0) nc.charge_limit = atoi(val);
            else if (strcmp(p, "CHARGE_BACKEND") == 0) snprintf(nc.charge_backend, sizeof(nc.charge_backend), "%s", val);
            else if (strcmp(p, "THERMAL_GUARD") == 0) nc.thermal_guard = atoi(val);
            else if (strcmp(p, "THERMAL_BYPASS_TEMP") == 0) nc.thermal_bypass_temp = atoi(val);
            else if (strcmp(p, "THERMAL_TARGET_TEMP") == 0) { nc.thermal_target_temp = atoi(val); has_target_key = true; }
            else if (strcmp(p, "STEP_THERMAL_LIMIT") == 0) nc.step_thermal_limit = atoi(val);
            else if (strcmp(p, "GAME_BYPASS") == 0) nc.game_bypass = atoi(val);
            else if (strcmp(p, "BYPASS_FORCE") == 0) nc.bypass_force = atoi(val);
            else if (strcmp(p, "BYPASS_NOTIFY") == 0) nc.bypass_notify = atoi(val);
            else if (strcmp(p, "SLOW_CHARGE_MA") == 0) nc.slow_charge_ma = atoi(val);
            else if (strcmp(p, "OVERRIDE_FULL") == 0) nc.override_full = atoi(val);
            else if (strcmp(p, "LOW_BAT_GUARD") == 0) nc.low_bat_guard = atoi(val);
            else if (strcmp(p, "REFRESH_MODE") == 0) snprintf(nc.refresh_mode, sizeof(nc.refresh_mode), "%s", val);
            else if (strcmp(p, "SLEEP_CHARGE_WIN") == 0) snprintf(nc.sleep_charge_win, sizeof(nc.sleep_charge_win), "%s", val);
        }
        fclose(fp);
    }

    if (!has_target_key && nc.step_thermal_limit == 1) {
        nc.thermal_target_temp = 38;
    }
    if (nc.thermal_target_temp != 0 &&
        nc.thermal_target_temp != 36 && nc.thermal_target_temp != 37 &&
        nc.thermal_target_temp != 38 && nc.thermal_target_temp != 39) {
        nc.thermal_target_temp = 0;
    }

    if (nc.thermal_target_temp != g_cfg.thermal_target_temp) {
        if (nc.thermal_target_temp == 0) {
            memset(&g_pi, 0, sizeof(g_pi));
        } else {
            g_pi.last_step_ms = 0;
        }
    }
    g_cfg = nc;
}

static void load_game_pkgs(void) {
    g_game_cnt = 0;
    char gpath[512];
    snprintf(gpath, sizeof(gpath), "%s/game_pkgs.list", g_conf_dir);
    FILE *fp = fopen(gpath, "r");
    if (!fp) return;
    char line[256];
    while (g_game_cnt < MAX_GAMES && fgets(line, sizeof(line), fp)) {
        char *p = line;
        while (*p && isspace((unsigned char)*p)) p++;
        if (*p == '\0' || *p == '#') continue;
        size_t l = strlen(p);
        while (l > 0 && isspace((unsigned char)p[l - 1])) p[--l] = '\0';
        if (l > 0) {
            snprintf(g_games[g_game_cnt++], MAX_PKG_LEN, "%.*s", MAX_PKG_LEN - 1, p);
        }
    }
    fclose(fp);
}

/* ---------- Hardware Probes & Sensors ---------- */

static bool is_charge_test_locked(void) {
    char lpath[512];
    snprintf(lpath, sizeof(lpath), "%s/.charge_test.lock", g_conf_dir);
    if (!file_exists(lpath)) return false;

    int64_t lpid = read_num_file(lpath);
    if (lpid > 0 && kill((pid_t)lpid, 0) == 0) {
        char cpath[512], cmd[512];
        snprintf(cpath, sizeof(cpath), "%s/%" PRId64 "/cmdline", g_proc_root, lpid);
        int fd = open(cpath, O_RDONLY | O_CLOEXEC);
        if (fd >= 0) {
            ssize_t n = read(fd, cmd, sizeof(cmd) - 1);
            close(fd);
            if (n > 0) {
                for (ssize_t i = 0; i < n; i++) {
                    if (cmd[i] == '\0') cmd[i] = ' ';
                }
                cmd[n] = '\0';
                if (strstr(cmd, "toolbox.sh") != NULL) {
                    return true;
                }
            }
        }
    }
    unlink_if_exists(lpath);
    return false;
}

static bool is_cable_attached(void) {
    char p[512], s[128];
    const char *pres[] = {
        "class/power_supply/usb/present",
        "class/power_supply/wireless/present",
        "class/power_supply/dc/present"
    };
    for (size_t i = 0; i < 3; i++) {
        snprintf(p, sizeof(p), "%s/%s", g_sysfs_root, pres[i]);
        if (read_num_file(p) == 1) return true;
    }

    const char *tmodes[] = {
        "class/qcom-battery/typec_mode",
        "class/power_supply/usb/typec_mode"
    };
    for (size_t i = 0; i < 2; i++) {
        snprintf(p, sizeof(p), "%s/%s", g_sysfs_root, tmodes[i]);
        if (read_str_file(p, s, sizeof(s)) && s[0] != '\0') {
            if (strcmp(s, "Nothing") != 0 && strcmp(s, "0") != 0 &&
                strcmp(s, "Nothing attached") != 0 &&
                strcmp(s, "none") != 0 && strcmp(s, "NONE") != 0) {
                return true;
            }
        }
    }

    const char *volts[] = {
        "class/power_supply/usb/voltage_now",
        "class/power_supply/usb/voltage_avg"
    };
    for (size_t i = 0; i < 2; i++) {
        snprintf(p, sizeof(p), "%s/%s", g_sysfs_root, volts[i]);
        if (read_num_file(p) > 2500000) return true;
    }

    const char *rtypes[] = {
        "class/qcom-battery/real_type",
        "class/qcom-battery/usb_real_type",
        "class/power_supply/usb/real_type"
    };
    for (size_t i = 0; i < 3; i++) {
        snprintf(p, sizeof(p), "%s/%s", g_sysfs_root, rtypes[i]);
        if (read_str_file(p, s, sizeof(s)) && s[0] != '\0') {
            if (strcmp(s, "Unknown") != 0 && strcmp(s, "0") != 0 &&
                strcmp(s, "None") != 0 && strcmp(s, "none") != 0) {
                return true;
            }
        }
    }

    const char *onlines[] = {
        "class/power_supply/usb/online",
        "class/power_supply/ac/online",
        "class/power_supply/wireless/online"
    };
    for (size_t i = 0; i < 3; i++) {
        snprintf(p, sizeof(p), "%s/%s", g_sysfs_root, onlines[i]);
        if (read_num_file(p) == 1) return true;
    }
    return false;
}

static bool is_screen_on(void) {
    char dirp[512], fpath[1024];
    bool found = false;

    snprintf(dirp, sizeof(dirp), "%s/class/backlight", g_sysfs_root);
    DIR *d = opendir(dirp);
    if (d) {
        struct dirent *ent;
        while ((ent = readdir(d)) != NULL) {
            if (ent->d_name[0] == '.') continue;
            snprintf(fpath, sizeof(fpath), "%s/%s/brightness", dirp, ent->d_name);
            if (access(fpath, R_OK) == 0) {
                found = true;
                if (read_num_file(fpath) > 0) {
                    closedir(d);
                    return true;
                }
            }
        }
        closedir(d);
    }

    snprintf(fpath, sizeof(fpath), "%s/class/leds/lcd-backlight/brightness", g_sysfs_root);
    if (access(fpath, R_OK) == 0) {
        found = true;
        if (read_num_file(fpath) > 0) return true;
    }
    if (found) return false;

    if (g_test_mode) {
        char mpath[512];
        snprintf(mpath, sizeof(mpath), "%s/.mock_screen", g_conf_dir);
        return read_num_file(mpath) > 0;
    }

    int64_t now_ms = now_mono_ms();
    if (g_last_scr_chk_ms > 0 && now_ms - g_last_scr_chk_ms < 2000) {
        return g_last_scr_on;
    }

    int pfd[2];
    if (pipe2(pfd, O_NONBLOCK | O_CLOEXEC) != 0) return false;
    pid_t pid = fork();
    if (pid < 0) {
        close(pfd[0]); close(pfd[1]);
        return false;
    }
    if (pid == 0) {
        sigset_t empty;
        sigemptyset(&empty);
        sigprocmask(SIG_SETMASK, &empty, NULL);
        dup2(pfd[1], STDOUT_FILENO);
        int devnull = open("/dev/null", O_RDWR);
        if (devnull >= 0) {
            dup2(devnull, STDIN_FILENO);
            dup2(devnull, STDERR_FILENO);
            if (devnull > 2) close(devnull);
        }
        close(pfd[0]); close(pfd[1]);
        execlp("dumpsys", "dumpsys", "display", (char *)NULL);
        _exit(127);
    }
    close(pfd[1]);

    char buf[4096];
    char line[512];
    size_t lpos = 0;
    bool on = false;
    int64_t deadline = now_mono_ms() + 800;

    while (!on) {
        int rem = (int)(deadline - now_mono_ms());
        if (rem <= 0) break;
        struct pollfd p = { .fd = pfd[0], .events = POLLIN };
        int rc = poll(&p, 1, rem);
        if (rc <= 0) break;
        ssize_t n = read(pfd[0], buf, sizeof(buf));
        if (n <= 0) break;
        for (ssize_t i = 0; i < n && !on; i++) {
            char ch = buf[i];
            if (ch == '\n' || lpos >= sizeof(line) - 1) {
                line[lpos] = '\0';
                lpos = 0;
                if (strstr(line, "mScreenState=ON") != NULL) {
                    on = true;
                    break;
                }
            } else {
                line[lpos++] = ch;
            }
        }
    }
    close(pfd[0]);
    if (waitpid(pid, NULL, WNOHANG) == 0) {
        kill(pid, SIGKILL);
        (void)waitpid(pid, NULL, 0);
    }
    g_last_scr_chk_ms = now_mono_ms();
    g_last_scr_on = on;
    return on;
}

static bool is_game_foreground(void) {
    if (g_game_cnt <= 0) return false;

    if (g_test_mode) {
        char mpath[512], focus[256];
        snprintf(mpath, sizeof(mpath), "%s/.mock_focus", g_conf_dir);
        if (!read_str_file(mpath, focus, sizeof(focus)) || focus[0] == '\0') return false;
        for (int i = 0; i < g_game_cnt; i++) {
            if (strstr(focus, g_games[i]) != NULL) return true;
        }
        return false;
    }

    int pfd[2];
    if (pipe2(pfd, O_NONBLOCK | O_CLOEXEC) != 0) return false;
    pid_t pid = fork();
    if (pid < 0) {
        close(pfd[0]); close(pfd[1]);
        return false;
    }
    if (pid == 0) {
        sigset_t empty;
        sigemptyset(&empty);
        sigprocmask(SIG_SETMASK, &empty, NULL);
        dup2(pfd[1], STDOUT_FILENO);
        int devnull = open("/dev/null", O_RDWR);
        if (devnull >= 0) {
            dup2(devnull, STDIN_FILENO);
            dup2(devnull, STDERR_FILENO);
            if (devnull > 2) close(devnull);
        }
        close(pfd[0]); close(pfd[1]);
        execlp("dumpsys", "dumpsys", "window", (char *)NULL);
        _exit(127);
    }
    close(pfd[1]);

    char buf[4096];
    char line[512];
    size_t lpos = 0;
    bool matched = false;
    int64_t deadline = now_mono_ms() + 800;

    while (!matched) {
        int rem = (int)(deadline - now_mono_ms());
        if (rem <= 0) break;
        struct pollfd p = { .fd = pfd[0], .events = POLLIN };
        int rc = poll(&p, 1, rem);
        if (rc <= 0) break;
        ssize_t n = read(pfd[0], buf, sizeof(buf));
        if (n <= 0) break;
        for (ssize_t i = 0; i < n && !matched; i++) {
            char ch = buf[i];
            if (ch == '\n' || lpos >= sizeof(line) - 1) {
                line[lpos] = '\0';
                lpos = 0;
                if (strstr(line, "mCurrentFocus") || strstr(line, "mFocusedApp")) {
                    for (int g = 0; g < g_game_cnt; g++) {
                        if (strstr(line, g_games[g]) != NULL) {
                            matched = true;
                            break;
                        }
                    }
                }
            } else {
                line[lpos++] = ch;
            }
        }
    }
    close(pfd[0]);
    if (waitpid(pid, NULL, WNOHANG) == 0) {
        kill(pid, SIGKILL);
        (void)waitpid(pid, NULL, 0);
    }
    return matched;
}

/* ---------- Charging Pause / Resume Backends ---------- */

static void night_owned_path(char *out, size_t sz) {
    snprintf(out, sz, "%s/.night_chg_owned", g_conf_dir);
}

static bool is_night_owned(void) {
    char p[512];
    night_owned_path(p, sizeof(p));
    return file_exists(p);
}

static const char *resolve_charge_backend(const char *pref, const char *purpose) {
    char p[512];
    struct { const char *name; const char *rel; } map[] = {
        { "bypass",          "class/qcom-battery/bypass_charging_enable" },
        { "night_charging",  "class/qcom-battery/night_charging" },
        { "input_suspend",   "class/qcom-battery/input_suspend" },
        { "bat_suspend",     "class/power_supply/battery/input_suspend" },
        { "charging_enabled","class/power_supply/battery/charging_enabled" },
        { "bat_chg_enabled", "class/power_supply/battery/battery_charging_enabled" }
    };

    for (size_t i = 0; i < 6; i++) {
        if (strcmp(pref, map[i].name) == 0) {
            snprintf(p, sizeof(p), "%s/%s", g_sysfs_root, map[i].rel);
            if (file_exists(p)) return map[i].name;
        }
    }
    if (strcmp(purpose, "bypass") == 0) {
        const int order[] = { 0, 2, 1 };
        for (size_t i = 0; i < 3; i++) {
            snprintf(p, sizeof(p), "%s/%s", g_sysfs_root, map[order[i]].rel);
            if (file_exists(p)) return map[order[i]].name;
        }
    }
    const int def_order[] = { 2, 3, 1, 4, 5 };
    for (size_t i = 0; i < 5; i++) {
        snprintf(p, sizeof(p), "%s/%s", g_sysfs_root, map[def_order[i]].rel);
        if (file_exists(p)) return map[def_order[i]].name;
    }
    return "none";
}

static void resume_all_charging(void) {
    char p[512], np[512];
    const char *z_nodes[] = {
        "class/qcom-battery/bypass_charging_enable",
        "class/qcom-battery/input_suspend",
        "class/power_supply/battery/input_suspend"
    };
    for (size_t i = 0; i < 3; i++) {
        snprintf(p, sizeof(p), "%s/%s", g_sysfs_root, z_nodes[i]);
        if (file_exists(p)) (void)write_node_idempotent(p, "0");
    }
    night_owned_path(np, sizeof(np));
    if (file_exists(np)) {
        snprintf(p, sizeof(p), "%s/class/qcom-battery/night_charging", g_sysfs_root);
        if (file_exists(p)) (void)write_node_idempotent(p, "0");
        unlink_if_exists(np);
    }
    const char *o_nodes[] = {
        "class/power_supply/battery/charging_enabled",
        "class/power_supply/battery/battery_charging_enabled"
    };
    for (size_t i = 0; i < 2; i++) {
        snprintf(p, sizeof(p), "%s/%s", g_sysfs_root, o_nodes[i]);
        if (file_exists(p)) (void)write_node_idempotent(p, "1");
    }
}

static bool pause_charging_with(const char *be) {
    char p[512], p2[512], np[512];
    night_owned_path(np, sizeof(np));

    if (strcmp(be, "bypass") == 0) {
        snprintf(p2, sizeof(p2), "%s/class/qcom-battery/input_suspend", g_sysfs_root);
        if (file_exists(p2)) (void)write_node_idempotent(p2, "0");
        if (file_exists(np)) {
            snprintf(p2, sizeof(p2), "%s/class/qcom-battery/night_charging", g_sysfs_root);
            if (file_exists(p2)) (void)write_node_idempotent(p2, "0");
            unlink_if_exists(np);
        }
        snprintf(p, sizeof(p), "%s/class/qcom-battery/bypass_charging_enable", g_sysfs_root);
        return write_node_idempotent(p, "1");
    } else if (strcmp(be, "night_charging") == 0) {
        snprintf(p2, sizeof(p2), "%s/class/qcom-battery/input_suspend", g_sysfs_root);
        if (file_exists(p2)) (void)write_node_idempotent(p2, "0");
        snprintf(p, sizeof(p), "%s/class/qcom-battery/night_charging", g_sysfs_root);
        if (write_node_idempotent(p, "1")) {
            if (!file_exists(np)) {
                int fd = open(np, O_WRONLY | O_CREAT | O_CLOEXEC, 0644);
                if (fd >= 0) close(fd);
            }
            return true;
        }
        return false;
    } else if (strcmp(be, "input_suspend") == 0) {
        if (file_exists(np)) {
            snprintf(p2, sizeof(p2), "%s/class/qcom-battery/night_charging", g_sysfs_root);
            if (file_exists(p2)) (void)write_node_idempotent(p2, "0");
            unlink_if_exists(np);
        }
        snprintf(p, sizeof(p), "%s/class/qcom-battery/input_suspend", g_sysfs_root);
        return write_node_idempotent(p, "1");
    } else if (strcmp(be, "bat_suspend") == 0) {
        snprintf(p, sizeof(p), "%s/class/power_supply/battery/input_suspend", g_sysfs_root);
        return write_node_idempotent(p, "1");
    } else if (strcmp(be, "charging_enabled") == 0) {
        snprintf(p, sizeof(p), "%s/class/power_supply/battery/charging_enabled", g_sysfs_root);
        return write_node_idempotent(p, "0");
    } else if (strcmp(be, "bat_chg_enabled") == 0) {
        snprintf(p, sizeof(p), "%s/class/power_supply/battery/battery_charging_enabled", g_sysfs_root);
        return write_node_idempotent(p, "0");
    }
    return false;
}

static bool is_charge_paused_owned(void) {
    char p[512], s[64];
    const char *z_nodes[] = {
        "class/qcom-battery/bypass_charging_enable",
        "class/qcom-battery/input_suspend",
        "class/power_supply/battery/input_suspend"
    };
    for (size_t i = 0; i < 3; i++) {
        snprintf(p, sizeof(p), "%s/%s", g_sysfs_root, z_nodes[i]);
        if (read_str_file(p, s, sizeof(s)) && strcmp(s, "1") == 0) return true;
    }
    if (is_night_owned()) {
        snprintf(p, sizeof(p), "%s/class/qcom-battery/night_charging", g_sysfs_root);
        if (read_str_file(p, s, sizeof(s)) && strcmp(s, "1") == 0) return true;
    }
    const char *o_nodes[] = {
        "class/power_supply/battery/charging_enabled",
        "class/power_supply/battery/battery_charging_enabled"
    };
    for (size_t i = 0; i < 2; i++) {
        snprintf(p, sizeof(p), "%s/%s", g_sysfs_root, o_nodes[i]);
        if (read_str_file(p, s, sizeof(s)) && strcmp(s, "0") == 0) return true;
    }
    return false;
}

/* ---------- Slow-Charge Node, .slow_node_max & mi_thermald Yield ---------- */

static bool is_sysfs_node_writable(const char *path) {
    struct stat st;
    if (stat(path, &st) != 0 || !S_ISREG(st.st_mode)) return false;
    if ((st.st_mode & S_IWUSR) == 0) return false;
    char cur[64], rb[64];
    if (!read_str_file(path, cur, sizeof(cur)) || cur[0] == '\0') return false;
    if (!write_str_raw(path, cur, false)) return false;
    if (!read_str_file(path, rb, sizeof(rb))) return false;
    return strcmp(cur, rb) == 0;
}

static void load_slow_boot_max(const char *node) {
    char mpath[512], line[640], bid[128];
    snprintf(mpath, sizeof(mpath), "%s/.slow_node_max", g_conf_dir);
    read_boot_id(bid, sizeof(bid));
    if (!read_str_file(mpath, line, sizeof(line)) || line[0] == '\0') return;
    char *p1 = strchr(line, '|');
    if (!p1) return;
    *p1++ = '\0';
    char *p2 = strchr(p1, '|');
    if (!p2) return;
    *p2++ = '\0';
    char *p3 = strchr(p2, '|');
    if (!p3) return;
    *p3++ = '\0';
    if (strcmp(line, bid) == 0 && strcmp(p1, node) == 0) {
        int64_t v = strtoll(p2, NULL, 10);
        if (v > g_slow_boot_max) g_slow_boot_max = v;
        if (strcmp(p3, "mA") == 0) g_slow_is_ua = false;
        else if (strcmp(p3, "uA") == 0) g_slow_is_ua = true;
    }
}

static void record_slow_boot_max(const char *node, int64_t val) {
    if (!node || node[0] == '\0' || val <= 0) return;
    load_slow_boot_max(node);
    if (val <= g_slow_boot_max) return;
    g_slow_boot_max = val;
    g_slow_is_ua = (val > 20000);

    char bid[128], mpath[512], buf[768];
    read_boot_id(bid, sizeof(bid));
    snprintf(mpath, sizeof(mpath), "%s/.slow_node_max", g_conf_dir);
    snprintf(buf, sizeof(buf), "%s|%s|%" PRId64 "|%s\n",
             bid, node, g_slow_boot_max, g_slow_is_ua ? "uA" : "mA");
    (void)write_file_atomic_idempotent(mpath, buf);
}

static void load_orig_charge_limit(void) {
    char opath[512], line[640];
    snprintf(opath, sizeof(opath), "%s/.orig_charge_limit", g_conf_dir);
    if (!read_str_file(opath, line, sizeof(line)) || line[0] == '\0') {
        g_slow_owned = false;
        g_slow_orig_val = 0;
        return;
    }
    char *p1 = strchr(line, '|');
    if (!p1) return;
    *p1++ = '\0';
    char *p2 = strchr(p1, '|');
    if (p2) *p2++ = '\0';
    int64_t v = strtoll(p1, NULL, 10);
    if (v > 0 && file_exists(line)) {
        g_slow_owned = true;
        g_slow_orig_val = v;
        if (p2 && strcmp(p2, "mA") == 0) g_slow_is_ua = false;
        else if (p2 && strcmp(p2, "uA") == 0) g_slow_is_ua = true;
        else g_slow_is_ua = (v > 20000);
        if (g_slow_node[0] == '\0') {
            snprintf(g_slow_node, sizeof(g_slow_node), "%.*s", (int)(sizeof(g_slow_node) - 1), line);
            g_slow_probed = true;
        }
        if (g_last_written_raw == 0) {
            char apath[512];
            snprintf(apath, sizeof(apath), "%s/.active_slow_ma", g_conf_dir);
            int64_t prev_ma = read_num_file(apath);
            if (prev_ma > 0) {
                g_last_written_raw = g_slow_is_ua ? (prev_ma * 1000LL) : prev_ma;
            }
        }
    }
}

static const char *probe_slow_charge_node(void) {
    if (g_slow_probed) return g_slow_node;

    char cpath[512], line[640], bid[128];
    snprintf(cpath, sizeof(cpath), "%s/.slow_node_cache", g_conf_dir);
    read_boot_id(bid, sizeof(bid));

    if (read_str_file(cpath, line, sizeof(line)) && line[0] != '\0') {
        char *sep = strchr(line, '|');
        if (sep) {
            *sep++ = '\0';
            if (strcmp(line, bid) == 0) {
                g_slow_probed = true;
                if (strcmp(sep, "NONE") != 0 && file_exists(sep)) {
                    snprintf(g_slow_node, sizeof(g_slow_node), "%.*s", (int)(sizeof(g_slow_node) - 1), sep);
                    load_slow_boot_max(g_slow_node);
                    record_slow_boot_max(g_slow_node, read_num_file(g_slow_node));
                }
                return g_slow_node;
            }
        }
    }

    const char *cands[] = {
        "class/qcom-battery/constant_charge_current_max",
        "class/power_supply/battery/constant_charge_current_max",
        "class/power_supply/battery/constant_charge_current",
        "class/qcom-battery/input_current_limit",
        "class/power_supply/usb/current_max"
    };
    g_slow_node[0] = '\0';
    for (size_t i = 0; i < 5; i++) {
        char p[512];
        snprintf(p, sizeof(p), "%s/%s", g_sysfs_root, cands[i]);
        if (is_sysfs_node_writable(p)) {
            snprintf(g_slow_node, sizeof(g_slow_node), "%s", p);
            break;
        }
    }
    g_slow_probed = true;

    char cbuf[768];
    snprintf(cbuf, sizeof(cbuf), "%s|%s\n", bid, g_slow_node[0] ? g_slow_node : "NONE");
    (void)write_file_atomic_idempotent(cpath, cbuf);

    if (g_slow_node[0]) {
        int64_t cur = read_num_file(g_slow_node);
        record_slow_boot_max(g_slow_node, cur);
    }
    return g_slow_node;
}

static int64_t get_max_charge_ma(void) {
    const char *node = probe_slow_charge_node();
    if (!node || !node[0]) return PI_FALLBACK_MAX_MA;
    int64_t cur = read_num_file(node);
    record_slow_boot_max(node, cur);
    int64_t ref = g_slow_boot_max;
    if (g_slow_orig_val > ref) ref = g_slow_orig_val;
    if (cur > ref) ref = cur;
    if (ref <= 0) return PI_FALLBACK_MAX_MA;
    int64_t ma = g_slow_is_ua ? (ref / 1000) : ref;
    return (ma >= PI_MIN_MA) ? ma : PI_FALLBACK_MAX_MA;
}

static SlowRc apply_slow_charge_ma(int64_t ma, bool cable_attached) {
    char opath[512];
    snprintf(opath, sizeof(opath), "%s/.orig_charge_limit", g_conf_dir);

    if (ma > 0) {
        const char *node = probe_slow_charge_node();
        if (!node || !node[0]) return SLOW_ERR;

        int64_t cur = read_num_file(node);
        record_slow_boot_max(node, cur);
        if (!g_slow_owned) load_orig_charge_limit();

        int64_t ref = cur;
        if (g_slow_boot_max > ref) ref = g_slow_boot_max;
        if (g_slow_orig_val > ref) ref = g_slow_orig_val;
        if (ref > 100000) g_slow_is_ua = true;
        else if (ref > 0 && ref <= 20000) g_slow_is_ua = false;

        int64_t target = g_slow_is_ua ? (ma * 1000LL) : ma;
        int64_t tol    = g_slow_is_ua ? 50000LL : 50LL;
        bool created_orig = false;

        if (!g_slow_owned) {
            if (cur > 0 && target >= cur) {
                return SLOW_YIELD;
            }
            int64_t save_base = (g_slow_boot_max > cur) ? g_slow_boot_max : cur;
            char obuf[768];
            snprintf(obuf, sizeof(obuf), "%s|%" PRId64 "|%s\n",
                     node, save_base, g_slow_is_ua ? "uA" : "mA");
            if (write_file_atomic_idempotent(opath, obuf)) {
                g_slow_owned = true;
                g_slow_orig_val = save_base;
                created_orig = true;
            }
        } else {
            if (g_last_written_raw > 0 && cur > 0 && cur + tol < g_last_written_raw) {
                if (target >= cur) {
                    return SLOW_YIELD;
                }
            }
            if (g_slow_orig_val > 0 && target > g_slow_orig_val) {
                target = g_slow_orig_val;
            }
        }

        int64_t actual_raw = target;
        if (write_num_node_idempotent(node, target, tol, &actual_raw)) {
            g_last_written_raw = actual_raw;
            return SLOW_OK;
        }
        if (created_orig) {
            unlink_if_exists(opath);
            g_slow_owned = false;
            g_slow_orig_val = 0;
        }
        return SLOW_ERR;
    }

    if (!g_slow_owned && file_exists(opath)) load_orig_charge_limit();
    if (g_slow_owned) {
        int64_t tol = g_slow_is_ua ? 50000LL : 50LL;
        int64_t cur = (g_slow_node[0] ? read_num_file(g_slow_node) : 0);
        if (cable_attached && g_last_written_raw > 0 && cur > 0 && cur + tol < g_last_written_raw) {
            unlink_if_exists(opath);
            g_slow_owned = false;
            g_slow_orig_val = 0;
            g_last_written_raw = 0;
            return SLOW_OK;
        }
        bool ok = true;
        if (g_slow_node[0] && g_slow_orig_val > 0) {
            ok = write_num_node_idempotent(g_slow_node, g_slow_orig_val, tol, NULL);
        }
        if (ok) {
            unlink_if_exists(opath);
            g_slow_owned = false;
            g_slow_orig_val = 0;
            g_last_written_raw = 0;
            return SLOW_OK;
        }
        return SLOW_ERR;
    }
    return SLOW_OK;
}

/* ---------- Sleep Window Helper ---------- */

static int get_current_hhmm(void) {
    if (g_test_mode) {
        char tp[512];
        snprintf(tp, sizeof(tp), "%s/.test_hhmm", g_conf_dir);
        if (file_exists(tp)) {
            return (int)read_num_file(tp);
        }
    }
    if (g_test_hhmm >= 0) return g_test_hhmm;
    time_t now = time(NULL);
    struct tm tm_now;
    localtime_r(&now, &tm_now);
    return tm_now.tm_hour * 100 + tm_now.tm_min;
}

static bool parse_sleep_win(const char *win, int *s_min, int *e_min) {
    if (strcmp(win, "2300_0630") == 0)      { *s_min = 23 * 60;      *e_min = 6 * 60 + 30; return true; }
    else if (strcmp(win, "2230_0700") == 0) { *s_min = 22 * 60 + 30; *e_min = 7 * 60;      return true; }
    else if (strcmp(win, "0000_0600") == 0) { *s_min = 0;            *e_min = 6 * 60;      return true; }
    return false;
}

static bool is_in_sleep_window(const char *win) {
    int s_min = 0, e_min = 0;
    if (!parse_sleep_win(win, &s_min, &e_min)) return false;
    int hhmm = get_current_hhmm();
    int cur = (hhmm / 100) * 60 + (hhmm % 100);
    if (s_min <= e_min) return (cur >= s_min && cur < e_min);
    return (cur >= s_min || cur < e_min);
}

static int ms_until_sleep_boundary(const char *win) {
    int s_min = 0, e_min = 0;
    if (!parse_sleep_win(win, &s_min, &e_min)) return -1;
    int hhmm = get_current_hhmm();
    int cur = (hhmm / 100) * 60 + (hhmm % 100);
    int d1 = (s_min - cur + 1440) % 1440;
    int d2 = (e_min - cur + 1440) % 1440;
    if (d1 == 0) d1 = 1;
    if (d2 == 0) d2 = 1;
    int dm = (d1 < d2) ? d1 : d2;
    int ms = dm * 60000;
    if (ms > 60000) ms = 60000;
    if (ms < 2000) ms = 2000;
    return ms;
}

/* ---------- Fixed-Point Integer PI + Slope Feedforward Controller ---------- */

static void pi_reset(void) {
    memset(&g_pi, 0, sizeof(g_pi));
}

static void pi_push_hist(int temp_deci, int64_t now_ms) {
    if (g_pi.hist_cnt < PI_HIST_LEN) {
        g_pi.hist_t[g_pi.hist_cnt] = temp_deci;
        g_pi.hist_ms[g_pi.hist_cnt] = now_ms;
        g_pi.hist_cnt++;
    } else {
        memmove(&g_pi.hist_t[0], &g_pi.hist_t[1], (PI_HIST_LEN - 1) * sizeof(int));
        memmove(&g_pi.hist_ms[0], &g_pi.hist_ms[1], (PI_HIST_LEN - 1) * sizeof(int64_t));
        g_pi.hist_t[PI_HIST_LEN - 1] = temp_deci;
        g_pi.hist_ms[PI_HIST_LEN - 1] = now_ms;
    }
}

static int64_t pi_calc_slope_dpm(void) {
    if (g_pi.hist_cnt < 2) return 0;
    int64_t dt_ms = g_pi.hist_ms[g_pi.hist_cnt - 1] - g_pi.hist_ms[0];
    if (dt_ms < 50) return 0;
    int64_t dt_temp = (int64_t)g_pi.hist_t[g_pi.hist_cnt - 1] - (int64_t)g_pi.hist_t[0];
    return (dt_temp * 60000LL) / dt_ms;
}

static int64_t pi_compute_ma(int temp_deci, int target_c, int64_t now_ms, int64_t *out_prev_i_acc) {
    int target_deci = target_c * 10;
    int64_t max_ma = get_max_charge_ma();
    int64_t min_ma = PI_MIN_MA;
    if (max_ma < min_ma) max_ma = min_ma;

    *out_prev_i_acc = g_pi.i_acc_ua;

    /* v3.7.1：先把节点真实值读出来，后面两处积分重同步都要用 */
    const char *cur_node = probe_slow_charge_node();
    int64_t cur_raw = (cur_node && cur_node[0]) ? read_num_file(cur_node) : 0;
    int64_t cur_ma = (cur_raw > 0) ? (g_slow_is_ua ? cur_raw / 1000 : cur_raw) : max_ma;
    if (cur_ma > max_ma || cur_ma < min_ma) cur_ma = max_ma;

    if (!g_pi.active) {
        if (temp_deci < target_deci - 15) {
            return 0;
        }

        g_pi.active = true;
        g_pi.has_written = false;
        g_pi.yielded = false;
        g_pi.last_target_c = target_c;
        g_pi.i_acc_ua = cur_ma * 1000LL;
        g_pi.last_out_ma = cur_ma;
        g_pi.last_written_ma = cur_ma;
        g_pi.last_step_ms = now_ms - g_pi_period_ms;
        g_pi.hist_cnt = 0;
        pi_push_hist(temp_deci, now_ms);
        *out_prev_i_acc = g_pi.i_acc_ua;
    } else if (g_pi.last_target_c != target_c) {
        /* v3.7.1 修复①：目标温度一变就用当前节点值重播种积分。
           v3.7.0 沿用旧目标下可能已饱和到 max 的积分，换目标后第一脚指令
           高于节点现值 -> apply_slow_charge_ma() 判 yield 并把积分冻结，
           于是永远降不到现值以下，PI 全程不接管（真机 36℃ 不限流即此因）。 */
        g_pi.last_target_c = target_c;
        g_pi.i_acc_ua = cur_ma * 1000LL;
        g_pi.last_out_ma = cur_ma;
        g_pi.last_written_ma = cur_ma;
        g_pi.has_written = false;
        g_pi.yielded = false;
        g_pi.last_step_ms = now_ms - g_pi_period_ms;
        g_pi.hist_cnt = 0;
        pi_push_hist(temp_deci, now_ms);
        *out_prev_i_acc = g_pi.i_acc_ua;
    } else if (!g_slow_owned && cur_ma > 0 && cur_ma * 1000LL < g_pi.i_acc_ua) {
        /* v3.7.1 修复②：还没真正写成功过、节点却被驱动/系统压低了
           （常见于插线瞬间 6A 预协商值回落到 2A）——此时积分只是估算，
           直接与真实值重同步，否则又会踩进 yield 冻结。 */
        g_pi.i_acc_ua = cur_ma * 1000LL;
        if (g_pi.last_out_ma > cur_ma) g_pi.last_out_ma = cur_ma;
        g_pi.last_written_ma = cur_ma;
        *out_prev_i_acc = g_pi.i_acc_ua;
    }

    int64_t dt_ms = now_ms - g_pi.last_step_ms;
    if (g_pi.last_step_ms > 0 && dt_ms < g_pi_period_ms) {
        return g_pi.has_written ? g_pi.last_written_ma : g_pi.last_out_ma;
    }
    if (dt_ms <= 0 || dt_ms > g_pi_period_ms * 4) dt_ms = g_pi_period_ms;
    g_pi.last_step_ms = now_ms;
    pi_push_hist(temp_deci, now_ms);

    int64_t err = (int64_t)target_deci - (int64_t)temp_deci;
    int64_t slope_dpm = pi_calc_slope_dpm();

    if (temp_deci <= target_deci - 20 && slope_dpm <= 0 && g_pi.last_out_ma >= max_ma - PI_DEADBAND_MA) {
        pi_reset();
        return 0;
    }

    int64_t p_ma = err * PI_KP_MA_PER_DECI;

    int64_t ff_ma = 0;
    if (slope_dpm > 0) {
        ff_ma = -(slope_dpm * PI_KFF_MA_PER_DPM);
        if (ff_ma < -PI_FF_MAX_CUT_MA) ff_ma = -PI_FF_MAX_CUT_MA;
    }

    int64_t prov_ma = (g_pi.i_acc_ua / 1000LL) + p_ma + ff_ma;
    bool sat_low  = (prov_ma <= min_ma && err < 0);
    bool sat_high = (prov_ma >= max_ma && err > 0);
    bool in_dead  = (err >= -1 && err <= 1 && slope_dpm >= -2 && slope_dpm <= 2);

    *out_prev_i_acc = g_pi.i_acc_ua;
    if (!sat_low && !sat_high && !in_dead && !g_pi.yielded) {
        int64_t di_ua = (PI_KI_UA_PER_DECI_S * err * dt_ms) / 1000LL;
        g_pi.i_acc_ua += di_ua;
        if (g_pi.i_acc_ua < min_ma * 1000LL) g_pi.i_acc_ua = min_ma * 1000LL;
        if (g_pi.i_acc_ua > max_ma * 1000LL) g_pi.i_acc_ua = max_ma * 1000LL;
    }

    int64_t u_raw = (g_pi.i_acc_ua / 1000LL) + p_ma + ff_ma;
    if (u_raw < min_ma) u_raw = min_ma;
    if (u_raw > max_ma) u_raw = max_ma;

    int64_t max_drop = (err <= -15) ? PI_SLEW_EMERG_MA : PI_SLEW_DOWN_MA;
    int64_t u_slew = u_raw;
    if (u_slew < g_pi.last_out_ma - max_drop) u_slew = g_pi.last_out_ma - max_drop;
    if (u_slew > g_pi.last_out_ma + PI_SLEW_UP_MA) u_slew = g_pi.last_out_ma + PI_SLEW_UP_MA;
    if (u_slew < min_ma) u_slew = min_ma;
    if (u_slew > max_ma) u_slew = max_ma;
    if (u_slew != min_ma && u_slew != max_ma) {
        u_slew = ((u_slew + 25) / 50) * 50;
        if (u_slew < min_ma) u_slew = min_ma;
        if (u_slew > max_ma) u_slew = max_ma;
    }
    g_pi.last_out_ma = u_slew;

    int64_t diff = u_slew - g_pi.last_written_ma;
    if (diff < 0) diff = -diff;
    if (g_pi.has_written && diff < PI_DEADBAND_MA && u_slew != min_ma && u_slew != max_ma) {
        return g_pi.last_written_ma;
    }

    g_pi.last_written_ma = u_slew;
    g_pi.has_written = true;
    return u_slew;
}

/* ---------- Runtime Telemetry State Files (Idempotent) ---------- */

static void write_active_slow_ma_file(int64_t ma) {
    char p[512];
    snprintf(p, sizeof(p), "%s/.active_slow_ma", g_conf_dir);
    if (ma <= 0) {
        unlink_if_exists(p);
    } else {
        char buf[32];
        snprintf(buf, sizeof(buf), "%" PRId64 "\n", ma);
        (void)write_file_atomic_idempotent(p, buf);
    }
}

static void write_daemon_state_file(const char *pi_st, int64_t pi_ma, bool yielded) {
    char p[512], buf[128];
    snprintf(p, sizeof(p), "%s/.daemon_state", g_conf_dir);
    snprintf(buf, sizeof(buf), "%s|%" PRId64 "|%s|%d\n",
             pi_st, pi_ma, g_paused ? g_pause_cause : "", yielded ? 1 : 0);
    (void)write_file_atomic_idempotent(p, buf);
}

/* ---------- Smart Slow-Charge Arbitration ---------- */

static void apply_smart_slow_charge(int cap, int temp, int64_t now_ms) {
    char slp_owned[512];
    snprintf(slp_owned, sizeof(slp_owned), "%s/.sleep_slow_owned", g_conf_dir);

    if (g_cfg.override_full == 1 || g_paused) {
        if (g_cfg.override_full == 1) {
            (void)apply_slow_charge_ma(0, true);
            unlink_if_exists(slp_owned);
        }
        write_active_slow_ma_file(0);
        pi_reset();
        write_daemon_state_file(g_paused ? "paused" : "idle", 0, false);
        return;
    }

    bool low_exempt = (cap > 0 && cap <= 15);
    int64_t desired_ma = 0;
    bool need_sleep_own = false;

    if (!low_exempt && g_cfg.slow_charge_ma > 0) {
        desired_ma = g_cfg.slow_charge_ma;
    }

    if (!low_exempt && strcmp(g_cfg.sleep_charge_win, "off") != 0 && is_in_sleep_window(g_cfg.sleep_charge_win)) {
        int64_t slp_ma = (cap >= 80) ? 1000 : 1500;
        if (desired_ma == 0 || slp_ma < desired_ma) {
            desired_ma = slp_ma;
            if (g_cfg.slow_charge_ma <= 0) need_sleep_own = true;
        }
    } else {
        unlink_if_exists(slp_owned);
    }

    int64_t pi_ma = 0;
    int64_t prev_i_acc = g_pi.i_acc_ua;
    bool pi_ran = false;
    bool pi_binding = false;
    const char *pi_st = "idle";

    if (g_cfg.thermal_target_temp > 0) {
        if (low_exempt && temp < 400) {
            pi_reset();
            pi_st = "exempt";
        } else {
            int64_t max_ma = get_max_charge_ma();
            pi_ma = pi_compute_ma(temp, g_cfg.thermal_target_temp, now_ms, &prev_i_acc);
            pi_ran = true;
            if (pi_ma > 0 && pi_ma < max_ma) {
                pi_st = "active";
                if (desired_ma == 0 || pi_ma < desired_ma) {
                    desired_ma = pi_ma;
                    pi_binding = true;
                } else {
                    g_pi.i_acc_ua = prev_i_acc;
                }
            } else {
                pi_ma = 0;
                pi_st = "idle";
            }
        }
    } else {
        pi_reset();
    }

    if (desired_ma > 0) {
        SlowRc rc = apply_slow_charge_ma(desired_ma, true);
        if (rc == SLOW_OK) {
            g_pi.yielded = false;
            if (need_sleep_own) {
                if (!file_exists(slp_owned)) {
                    int fd = open(slp_owned, O_WRONLY | O_CREAT | O_CLOEXEC, 0644);
                    if (fd >= 0) close(fd);
                }
            } else {
                unlink_if_exists(slp_owned);
            }
            write_active_slow_ma_file(desired_ma);
            write_daemon_state_file(pi_st, pi_ma, false);
        } else if (rc == SLOW_YIELD) {
            if (pi_ran && pi_binding) {
                g_pi.i_acc_ua = prev_i_acc;
                g_pi.yielded = true;
                pi_st = "yield";
            }
            unlink_if_exists(slp_owned);
            write_active_slow_ma_file(0);
            write_daemon_state_file(pi_st, pi_ma, true);
        }
    } else {
        g_pi.yielded = false;
        (void)apply_slow_charge_ma(0, true);
        unlink_if_exists(slp_owned);
        write_active_slow_ma_file(0);
        write_daemon_state_file(pi_st, 0, false);
    }
}

/* ---------- Notifications & Refresh Guard ---------- */

static void post_bypass_notify(bool entering, const char *msg) {
    if (g_cfg.bypass_notify != 1) return;
    if (g_test_mode) {
        log_test_cmd("NOTIFY %d %s", entering ? 1 : 0, msg);
        return;
    }
    const char *title = entering ? "K50U 控充保护已介入" : "K50U 已恢复正常充电";
    char *argv[] = {
        "cmd", "notification", "post", "-t", (char *)title,
        "k50u_bypass_tag", (char *)msg, NULL
    };
    spawn_detached(argv);
}

static void apply_refresh_raw(const char *mode) {
    if (g_test_mode) {
        log_test_cmd("REFRESH %s", mode);
        return;
    }
    char *argv[] = { "sh", g_toolbox_path, "_apply_refresh_raw", (char *)mode, NULL };
    spawn_detached(argv);
}

static void format_pause_desc(const char *be, const char *ctx, char *out, size_t sz) {
    if (strcmp(be, "bypass") == 0) {
        snprintf(out, sz, "%s：硬件旁路直供 (%s)", ctx, be);
    } else if (strcmp(be, "night_charging") == 0) {
        snprintf(out, sz, "%s：夜间停充保护 (%s)", ctx, be);
    } else {
        snprintf(out, sz, "%s：暂停充电（%s 输入断充，改用电池供电，电量会下降）", ctx, be);
    }
}

/* ---------- Core Policy Evaluation ---------- */

static void evaluate_policy(void) {
    if (is_charge_test_locked()) return;

    int64_t now_ms = now_mono_ms();
    char p_cap[512], p_temp[512];
    snprintf(p_cap, sizeof(p_cap), "%s/class/power_supply/battery/capacity", g_sysfs_root);
    snprintf(p_temp, sizeof(p_temp), "%s/class/power_supply/battery/temp", g_sysfs_root);

    bool cable = is_cable_attached();
    int cap = (int)read_num_file(p_cap);
    int temp = (int)read_num_file(p_temp);

    if (!cable) {
        if (!g_unplug_pending) {
            char slp_p[512], act_p[512], orig_p[512];
            snprintf(slp_p, sizeof(slp_p), "%s/.sleep_slow_owned", g_conf_dir);
            snprintf(act_p, sizeof(act_p), "%s/.active_slow_ma", g_conf_dir);
            snprintf(orig_p, sizeof(orig_p), "%s/.orig_charge_limit", g_conf_dir);
            bool has_state = g_paused || g_slow_owned || g_pi.active ||
                             g_cfg.override_full == 1 || g_cfg.bypass_force == 1 ||
                             is_charge_paused_owned() || file_exists(slp_p) ||
                             file_exists(act_p) || file_exists(orig_p);
            if (has_state && g_unplug_deb_ms > 0) {
                g_unplug_pending = true;
                g_unplug_start_ms = now_ms;
                return;
            }
        } else {
            if (now_ms - g_unplug_start_ms < g_unplug_deb_ms) {
                return;
            }
            g_unplug_pending = false;
        }

        bool changed = false;
        if (g_cfg.override_full == 1) {
            atomic_set_conf_key("OVERRIDE_FULL", "0");
            g_cfg.override_full = 0;
            changed = true;
        }
        if (g_cfg.bypass_force == 1) {
            atomic_set_conf_key("BYPASS_FORCE", "0");
            g_cfg.bypass_force = 0;
            changed = true;
        }

        char slp_p[512], step_p[512];
        snprintf(slp_p, sizeof(slp_p), "%s/.sleep_slow_owned", g_conf_dir);
        snprintf(step_p, sizeof(step_p), "%s/.step_therm_level", g_conf_dir);
        unlink_if_exists(slp_p);
        unlink_if_exists(step_p);
        write_active_slow_ma_file(0);
        pi_reset();
        (void)apply_slow_charge_ma(0, false);

        if (g_paused || changed || is_charge_paused_owned()) {
            resume_all_charging();
            if (g_paused) post_bypass_notify(false, "已物理拔线，恢复默认充电策略");
            g_paused = false;
            g_pause_cause[0] = '\0';
        }
        write_daemon_state_file("idle", 0, false);

        if (g_cfg.low_bat_guard == 1) {
            if (cap > 0 && cap <= 20 && !g_low_bat_active) {
                snprintf(g_saved_refresh, sizeof(g_saved_refresh), "%s", g_cfg.refresh_mode);
                apply_refresh_raw("60");
                g_low_bat_active = true;
            } else if (cap >= 25 && g_low_bat_active) {
                const char *restore = (g_saved_refresh[0] && strcmp(g_saved_refresh, "keep") != 0)
                                      ? g_saved_refresh : "auto";
                apply_refresh_raw(restore);
                g_low_bat_active = false;
            }
        } else if (g_low_bat_active) {
            const char *restore = (g_saved_refresh[0] && strcmp(g_saved_refresh, "keep") != 0)
                                  ? g_saved_refresh : "auto";
            apply_refresh_raw(restore);
            g_low_bat_active = false;
        }
        return;
    }

    g_unplug_pending = false;
    if (g_low_bat_active) {
        const char *restore = (g_saved_refresh[0] && strcmp(g_saved_refresh, "keep") != 0)
                              ? g_saved_refresh : "auto";
        apply_refresh_raw(restore);
        g_low_bat_active = false;
    }

    if (cap > 0 && cap <= 15) {
        if (g_cfg.thermal_guard == 1 && temp >= 430) {
            const char *be = resolve_charge_backend(g_cfg.charge_backend, "limit");
            (void)pause_charging_with(be);
            if (!g_paused) post_bypass_notify(true, "电池达到 43℃ 紧急温控暂停");
            g_paused = true;
            snprintf(g_pause_cause, sizeof(g_pause_cause), "thermal");
        } else {
            if (g_cfg.bypass_force == 1) {
                atomic_set_conf_key("BYPASS_FORCE", "0");
                g_cfg.bypass_force = 0;
            }
            if (g_paused || is_charge_paused_owned()) {
                resume_all_charging();
                char msg[96];
                snprintf(msg, sizeof(msg), "电量仅 %d%%，触发防关机红线已放行充电", cap);
                post_bypass_notify(false, msg);
                g_paused = false;
                g_pause_cause[0] = '\0';
            }
        }
        apply_smart_slow_charge(cap, temp, now_ms);
        return;
    }

    if (g_cfg.bypass_force == 1) {
        const char *be = resolve_charge_backend(g_cfg.charge_backend, "bypass");
        (void)pause_charging_with(be);
        if (!g_paused) {
            char msg[160];
            format_pause_desc(be, "手动停充", msg, sizeof(msg));
            post_bypass_notify(true, msg);
        }
        g_paused = true;
        snprintf(g_pause_cause, sizeof(g_pause_cause), "force");
        apply_smart_slow_charge(cap, temp, now_ms);
        return;
    }

    if (g_cfg.override_full == 1) {
        if (g_cfg.thermal_guard == 1 && temp >= 430) {
            const char *be = resolve_charge_backend(g_cfg.charge_backend, "limit");
            (void)pause_charging_with(be);
            if (!g_paused) post_bypass_notify(true, "电池达到 43℃ 紧急温控暂停");
            g_paused = true;
            snprintf(g_pause_cause, sizeof(g_pause_cause), "thermal");
        } else if (g_paused || is_charge_paused_owned()) {
            resume_all_charging();
            if (g_paused) post_bypass_notify(false, "临时充满放行中");
            g_paused = false;
            g_pause_cause[0] = '\0';
        }
        apply_smart_slow_charge(cap, temp, now_ms);
        return;
    }

    bool has_policy = (g_cfg.charge_limit > 0) || (g_cfg.thermal_guard == 1) ||
                      (g_cfg.thermal_bypass_temp > 0) || (g_cfg.game_bypass == 1);

    if (has_policy) {
        bool scr_on = is_screen_on();
        bool game_fg = false;
        if (g_cfg.game_bypass == 1 && scr_on) {
            if (g_test_mode || now_ms - g_last_game_chk_ms >= 4000) {
                g_last_game_fg = is_game_foreground();
                g_last_game_chk_ms = now_ms;
            }
            game_fg = g_last_game_fg;
        } else {
            g_last_game_fg = false;
        }

        bool need_pause = false;
        char reason[96] = "";
        const char *purpose = "limit";
        const char *new_cause = "";

        if (game_fg) {
            need_pause = true;
            snprintf(reason, sizeof(reason), "前台游戏 (%d%%)", cap);
            purpose = "bypass";
            new_cause = "game";
        } else if (g_cfg.thermal_bypass_temp > 0 && temp >= g_cfg.thermal_bypass_temp * 10) {
            need_pause = true;
            snprintf(reason, sizeof(reason), "电池达到 %d℃ 高温保护", g_cfg.thermal_bypass_temp);
            purpose = "bypass";
            new_cause = "tb";
        } else if (g_cfg.thermal_guard == 1 && temp >= 420) {
            need_pause = true;
            snprintf(reason, sizeof(reason), "电池 >= 42℃ 紧急高温");
            new_cause = "thermal";
        } else if (g_cfg.charge_limit > 0 && cap >= g_cfg.charge_limit) {
            need_pause = true;
            snprintf(reason, sizeof(reason), "已达 %d%% 充电上限", g_cfg.charge_limit);
            new_cause = "limit";
        }

        if (need_pause) {
            const char *be = resolve_charge_backend(g_cfg.charge_backend, purpose);
            (void)pause_charging_with(be);
            if (!g_paused) {
                char msg[192];
                format_pause_desc(be, reason, msg, sizeof(msg));
                post_bypass_notify(true, msg);
            }
            g_paused = true;
            snprintf(g_pause_cause, sizeof(g_pause_cause), "%s", new_cause);
        } else if (g_paused || is_charge_paused_owned()) {
            bool was_paused = g_paused;
            bool can_resume = true;
            if (was_paused) {
                if (strcmp(g_pause_cause, "limit") == 0) {
                    if (g_cfg.charge_limit > 0 && cap > g_cfg.charge_limit - 3) can_resume = false;
                } else if (strcmp(g_pause_cause, "thermal") == 0) {
                    if (g_cfg.thermal_guard == 1 && temp > 390) can_resume = false;
                } else if (strcmp(g_pause_cause, "tb") == 0) {
                    if (g_cfg.thermal_bypass_temp > 0 && temp > (g_cfg.thermal_bypass_temp - 2) * 10) can_resume = false;
                }
            }
            if (can_resume) {
                resume_all_charging();
                if (was_paused) post_bypass_notify(false, "保护条件已解除，恢复正常充电");
                g_paused = false;
                g_pause_cause[0] = '\0';
            } else {
                const char *kp = (strcmp(g_pause_cause, "tb") == 0) ? "bypass" : "limit";
                (void)pause_charging_with(resolve_charge_backend(g_cfg.charge_backend, kp));
            }
        }
    } else if (g_paused || is_charge_paused_owned()) {
        resume_all_charging();
        g_paused = false;
        g_pause_cause[0] = '\0';
    }

    apply_smart_slow_charge(cap, temp, now_ms);
}

/* ---------- Dynamic Poll Timeout Calculation (0 Wakeups/Day Unplugged) ---------- */

static int compute_poll_timeout_ms(int nl_fd) {
    if (is_charge_test_locked()) return 1000;

    if (!is_cable_attached()) {
        if (g_unplug_pending) {
            int64_t elapsed = now_mono_ms() - g_unplug_start_ms;
            int rem = g_unplug_deb_ms - (int)elapsed;
            return (rem > 20) ? rem : 20;
        }
        if (nl_fd >= 0) return -1;
        return g_test_mode ? 200 : 15000;
    }

    int timeout = 30000;
    if (g_cfg.thermal_target_temp > 0 && !g_paused && g_cfg.override_full == 0) {
        if (g_pi.active) {
            int64_t elapsed = now_mono_ms() - g_pi.last_step_ms;
            int rem = g_pi_period_ms - (int)elapsed;
            int pi_to = (rem > 20) ? rem : g_pi_period_ms;
            if (pi_to < timeout) timeout = pi_to;
        } else {
            int t = g_pi_period_ms * 2;
            if (t < timeout) timeout = t;
        }
    }
    if (g_cfg.game_bypass == 1 && !g_cfg.override_full && !g_cfg.bypass_force && is_screen_on()) {
        if (5000 < timeout) timeout = 5000;
    }
    if (strcmp(g_cfg.sleep_charge_win, "off") != 0) {
        int s_ms = ms_until_sleep_boundary(g_cfg.sleep_charge_win);
        if (s_ms > 0 && s_ms < timeout) timeout = s_ms;
    }
    return timeout;
}

/* ---------- Netlink & Inotify Event Drainers ---------- */

static bool drain_netlink_power_supply(int nl_fd) {
    char buf[4096];
    bool relevant = false;
    for (;;) {
        ssize_t n = recv(nl_fd, buf, sizeof(buf) - 1, 0);
        if (n <= 0) break;
        buf[n] = '\0';
        size_t pos = 0;
        while (pos < (size_t)n) {
            const char *kv = buf + pos;
            if (strcmp(kv, "SUBSYSTEM=power_supply") == 0 ||
                strstr(kv, "/power_supply/") != NULL ||
                strstr(kv, "qcom-battery") != NULL) {
                relevant = true;
            }
            pos += strlen(kv) + 1;
        }
    }
    return relevant;
}

static bool drain_inotify(int in_fd, bool *reload_conf, bool *reload_games) {
    char buf[4096] __attribute__((aligned(__alignof__(struct inotify_event))));
    bool relevant = false;
    for (;;) {
        ssize_t n = read(in_fd, buf, sizeof(buf));
        if (n <= 0) break;
        for (char *ptr = buf; ptr < buf + n; ) {
            const struct inotify_event *ev = (const struct inotify_event *)ptr;
            if (ev->len > 0) {
                if (strcmp(ev->name, "config.conf") == 0) {
                    *reload_conf = true;
                    relevant = true;
                } else if (strcmp(ev->name, "game_pkgs.list") == 0) {
                    *reload_games = true;
                    relevant = true;
                } else if (strcmp(ev->name, ".charge_test.lock") == 0 ||
                           (g_test_mode && (strcmp(ev->name, ".mock_focus") == 0 ||
                                            strcmp(ev->name, ".test_hhmm") == 0))) {
                    relevant = true;
                }
            }
            ptr += sizeof(struct inotify_event) + ev->len;
        }
    }
    return relevant;
}

/* ---------- Main Entry ---------- */

static void write_pid_file(void) {
    char ppath[512], buf[32];
    snprintf(ppath, sizeof(ppath), "%s/daemon.pid", g_conf_dir);
    snprintf(buf, sizeof(buf), "%d\n", (int)getpid());
    (void)write_file_atomic_idempotent(ppath, buf);
}

static void cleanup_pid_file(void) {
    char ppath[512];
    snprintf(ppath, sizeof(ppath), "%s/daemon.pid", g_conf_dir);
    if (read_num_file(ppath) == (int64_t)getpid()) {
        unlink_if_exists(ppath);
    }
}

int main(int argc, char **argv) {
    const char *env;
    if ((env = getenv("K50U_SYSFS_ROOT")) && env[0]) snprintf(g_sysfs_root, sizeof(g_sysfs_root), "%s", env);
    if ((env = getenv("K50U_CONF_DIR")) && env[0])   snprintf(g_conf_dir, sizeof(g_conf_dir), "%s", env);
    if ((env = getenv("K50U_PROC_ROOT")) && env[0])  snprintf(g_proc_root, sizeof(g_proc_root), "%s", env);
    if ((env = getenv("K50U_TOOLBOX")) && env[0])    snprintf(g_toolbox_path, sizeof(g_toolbox_path), "%s", env);

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--sysfs-root") == 0 && i + 1 < argc) {
            snprintf(g_sysfs_root, sizeof(g_sysfs_root), "%s", argv[++i]);
        } else if (strcmp(argv[i], "--conf-dir") == 0 && i + 1 < argc) {
            snprintf(g_conf_dir, sizeof(g_conf_dir), "%s", argv[++i]);
        } else if (strcmp(argv[i], "--proc-root") == 0 && i + 1 < argc) {
            snprintf(g_proc_root, sizeof(g_proc_root), "%s", argv[++i]);
        } else if (strcmp(argv[i], "--toolbox") == 0 && i + 1 < argc) {
            snprintf(g_toolbox_path, sizeof(g_toolbox_path), "%s", argv[++i]);
        } else if (strcmp(argv[i], "--cmd-log") == 0 && i + 1 < argc) {
            snprintf(g_cmd_log_path, sizeof(g_cmd_log_path), "%s", argv[++i]);
        } else if (strcmp(argv[i], "--pi-period-ms") == 0 && i + 1 < argc) {
            g_pi_period_ms = atoi(argv[++i]);
            if (g_pi_period_ms < 50) g_pi_period_ms = 50;
        } else if (strcmp(argv[i], "--unplug-debounce-ms") == 0 && i + 1 < argc) {
            g_unplug_deb_ms = atoi(argv[++i]);
            if (g_unplug_deb_ms < 0) g_unplug_deb_ms = 0;
        } else if (strcmp(argv[i], "--test-hhmm") == 0 && i + 1 < argc) {
            g_test_hhmm = atoi(argv[++i]);
        } else if (strcmp(argv[i], "--test-mode") == 0) {
            g_test_mode = true;
        } else if (strcmp(argv[i], "--no-netlink") == 0) {
            g_no_netlink = true;
        } else if (strcmp(argv[i], "--version") == 0) {
            printf("k50u_chgd %s\n", DAEMON_VERSION);
            return 0;
        }
    }

    (void)mkdir(g_conf_dir, 0755);
    write_pid_file();

    sigset_t mask;
    sigemptyset(&mask);
    sigaddset(&mask, SIGTERM);
    sigaddset(&mask, SIGINT);
    sigaddset(&mask, SIGHUP);
    sigaddset(&mask, SIGUSR1);
    sigaddset(&mask, SIGCHLD);
    (void)sigprocmask(SIG_BLOCK, &mask, NULL);

    int sig_fd = signalfd(-1, &mask, SFD_NONBLOCK | SFD_CLOEXEC);

    int nl_fd = -1;
    if (!g_no_netlink) {
        nl_fd = socket(PF_NETLINK, SOCK_DGRAM | SOCK_NONBLOCK | SOCK_CLOEXEC, NETLINK_KOBJECT_UEVENT);
        if (nl_fd >= 0) {
            int rcvbuf = 256 * 1024;
            (void)setsockopt(nl_fd, SOL_SOCKET, SO_RCVBUF, &rcvbuf, sizeof(rcvbuf));
            struct sockaddr_nl sa;
            memset(&sa, 0, sizeof(sa));
            sa.nl_family = AF_NETLINK;
            sa.nl_pid = 0;
            sa.nl_groups = 1;
            if (bind(nl_fd, (struct sockaddr *)&sa, sizeof(sa)) != 0) {
                close(nl_fd);
                nl_fd = -1;
            }
        }
    }

    int in_fd = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
    if (in_fd >= 0) {
        (void)inotify_add_watch(in_fd, g_conf_dir,
                                IN_CLOSE_WRITE | IN_MOVED_TO | IN_DELETE | IN_CREATE);
    }

    set_config_defaults(&g_cfg);
    load_config();
    load_game_pkgs();
    load_orig_charge_limit();
    (void)probe_slow_charge_node();
    evaluate_policy();

    while (g_running) {
        struct pollfd fds[3];
        int nfds = 0;
        int idx_nl = -1, idx_in = -1, idx_sig = -1;

        if (nl_fd >= 0) {
            idx_nl = nfds;
            fds[nfds].fd = nl_fd;
            fds[nfds].events = POLLIN;
            nfds++;
        }
        if (in_fd >= 0) {
            idx_in = nfds;
            fds[nfds].fd = in_fd;
            fds[nfds].events = POLLIN;
            nfds++;
        }
        if (sig_fd >= 0) {
            idx_sig = nfds;
            fds[nfds].fd = sig_fd;
            fds[nfds].events = POLLIN;
            nfds++;
        }

        int timeout = compute_poll_timeout_ms(nl_fd);
        int rc = poll(fds, (nfds_t)nfds, timeout);
        if (rc < 0) {
            if (errno == EINTR) continue;
            struct timespec req = { 0, 200000000L };
            nanosleep(&req, NULL);
            continue;
        }

        bool need_eval = (rc == 0);
        bool reload_conf = false;
        bool reload_games = false;

        if (idx_nl >= 0 && (fds[idx_nl].revents & POLLIN)) {
            if (drain_netlink_power_supply(nl_fd)) need_eval = true;
        }
        if (idx_in >= 0 && (fds[idx_in].revents & POLLIN)) {
            if (drain_inotify(in_fd, &reload_conf, &reload_games)) need_eval = true;
        }
        if (idx_sig >= 0 && (fds[idx_sig].revents & POLLIN)) {
            struct signalfd_siginfo si;
            while (read(sig_fd, &si, sizeof(si)) == (ssize_t)sizeof(si)) {
                if (si.ssi_signo == SIGTERM || si.ssi_signo == SIGINT || si.ssi_signo == SIGHUP) {
                    g_running = false;
                } else if (si.ssi_signo == SIGUSR1) {
                    reload_conf = true;
                    reload_games = true;
                    need_eval = true;
                } else if (si.ssi_signo == SIGCHLD) {
                    while (waitpid(-1, NULL, WNOHANG) > 0) {}
                }
            }
        }

        if (!g_running) break;
        if (reload_conf) load_config();
        if (reload_games) load_game_pkgs();
        if (need_eval) evaluate_policy();
    }

    if (nl_fd >= 0) close(nl_fd);
    if (in_fd >= 0) close(in_fd);
    if (sig_fd >= 0) close(sig_fd);
    cleanup_pid_file();
    return 0;
}
