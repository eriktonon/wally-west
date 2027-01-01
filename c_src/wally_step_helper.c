#define _GNU_SOURCE

#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <limits.h>
#include <pwd.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

#define ENGINE_USER "wally"
#define STEP_USER "wally-step"

extern char **environ;

static int should_scrub_env_name(const char *name, size_t len) {
    if (len == 10 && strncmp(name, "PGPASSWORD", 10) == 0) {
        return 1;
    }

    if (len >= 6 && strncmp(name, "WALLY_", 6) == 0) {
        if (len == 15 && strncmp(name, "WALLY_ARTIFACTS", 15) == 0) {
            return 0;
        }
        if (len == 11 && strncmp(name, "WALLY_EVENT", 11) == 0) {
            return 0;
        }
        if (len > 18 && strncmp(name, "WALLY_SECRET_FILE_", 18) == 0) {
            return 0;
        }
        if (len > 12 && strncmp(name, "WALLY_INPUT_", 12) == 0) {
            return 0;
        }
        if (len > 13 && strncmp(name, "WALLY_MATRIX_", 13) == 0) {
            return 0;
        }
        if (len == 26 && strncmp(name, "WALLY_ID_TOKEN_REQUEST_URL", 26) == 0) {
            return 0;
        }
        if (len == 28 && strncmp(name, "WALLY_ID_TOKEN_REQUEST_TOKEN", 28) == 0) {
            return 0;
        }
        return 1;
    }

    if ((len >= 6 && strncmp(name, "AEGIS_", 6) == 0) ||
        (len >= 6 && strncmp(name, "SALUS_", 6) == 0) ||
        (len >= 12 && strncmp(name, "DATABASE_URL", 12) == 0) ||
        (len >= 4 && strncmp(name, "AWS_", 4) == 0) ||
        (len >= 6 && strncmp(name, "MINIO_", 6) == 0) ||
        (len >= 7 && strncmp(name, "DOCKER_", 7) == 0) ||
        (len >= 10 && strncmp(name, "CONTAINER_", 10) == 0) ||
        (len >= 11 && strncmp(name, "CONTAINERS_", 11) == 0) ||
        (len >= 7 && strncmp(name, "PODMAN_", 7) == 0) ||
        (len >= 11 && strncmp(name, "GIT_CONFIG_", 11) == 0)) {
        return 1;
    }

    return 0;
}

static int scrub_step_environ(void) {
    size_t i = 0;

    if (environ == NULL) {
        return 0;
    }

    while (environ[i] != NULL) {
        char *entry = environ[i];
        const char *eq = strchr(entry, '=');

        if (eq != NULL) {
            size_t len = (size_t)(eq - entry);
            if (len > 0 && should_scrub_env_name(entry, len)) {
                char *name = strndup(entry, len);
                if (name == NULL) {
                    return -1;
                }
                if (unsetenv(name) != 0) {
                    free(name);
                    return -1;
                }
                free(name);
                if (environ[i] != entry) {
                    continue;
                }
            }
        }

        i++;
    }

    return 0;
}

static int resolve_identities(uid_t *engine_uid_out, gid_t *engine_gid_out,
                              uid_t *step_uid_out, gid_t *step_gid_out) {
    struct passwd engine_pw;
    struct passwd step_pw;
    struct passwd *res = NULL;
    char engine_buf[1024];
    char step_buf[1024];

    if (getpwnam_r(ENGINE_USER, &engine_pw, engine_buf, sizeof(engine_buf), &res) != 0 ||
        res == NULL) {
        fprintf(stderr, "wally-step-helper: engine user '%s' not found\n", ENGINE_USER);
        return -1;
    }

    if (getpwnam_r(STEP_USER, &step_pw, step_buf, sizeof(step_buf), &res) != 0 ||
        res == NULL) {
        fprintf(stderr, "wally-step-helper: step user '%s' not found\n", STEP_USER);
        return -1;
    }

    if (engine_pw.pw_uid == 0 || step_pw.pw_uid == 0 || step_pw.pw_gid == 0) {
        fprintf(stderr, "wally-step-helper: root uid/gid forbidden\n");
        return -1;
    }

    if (step_pw.pw_uid == engine_pw.pw_uid || step_pw.pw_gid == engine_pw.pw_gid) {
        fprintf(stderr, "wally-step-helper: step user must not share uid/gid with engine\n");
        return -1;
    }

    *engine_uid_out = engine_pw.pw_uid;
    *engine_gid_out = engine_pw.pw_gid;
    *step_uid_out = step_pw.pw_uid;
    *step_gid_out = step_pw.pw_gid;
    return 0;
}

static int handle_exec(uid_t step_uid, gid_t step_gid, const char *step_user,
                       const char *command) {
    uid_t ruid = 0, euid = 0, suid = 0;
    gid_t rgid = 0, egid = 0, sgid = 0;

    if (step_user == NULL || strcmp(step_user, STEP_USER) != 0) {
        fprintf(stderr, "wally-step-helper: unauthorized target step user\n");
        return 126;
    }

    if (command == NULL) {
        fprintf(stderr, "wally-step-helper: missing command\n");
        return 2;
    }

    if (setgroups(0, NULL) != 0) {
        perror("wally-step-helper: setgroups");
        return 111;
    }

    if (setresgid(step_gid, step_gid, step_gid) != 0) {
        perror("wally-step-helper: setresgid");
        return 111;
    }

    if (setresuid(step_uid, step_uid, step_uid) != 0) {
        perror("wally-step-helper: setresuid");
        return 111;
    }

    if (getresuid(&ruid, &euid, &suid) != 0 ||
        ruid != step_uid || euid != step_uid || suid != step_uid) {
        fprintf(stderr, "wally-step-helper: uid drop verification failed\n");
        return 111;
    }

    if (getresgid(&rgid, &egid, &sgid) != 0 ||
        rgid != step_gid || egid != step_gid || sgid != step_gid) {
        fprintf(stderr, "wally-step-helper: gid drop verification failed\n");
        return 111;
    }

    if (setuid(0) != -1 || getuid() != step_uid || geteuid() != step_uid ||
        getgid() != step_gid || getegid() != step_gid) {
        fprintf(stderr, "wally-step-helper: privilege drop is not irreversible\n");
        return 111;
    }

    if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) != 0) {
        perror("wally-step-helper: prctl(PR_SET_NO_NEW_PRIVS)");
        return 111;
    }

    if (scrub_step_environ() != 0) {
        fprintf(stderr, "wally-step-helper: failed to scrub environment\n");
        return 111;
    }

    execl("/bin/sh", "sh", "-c", command, (char *)NULL);
    perror("wally-step-helper: execl /bin/sh");
    return 127;
}

static int parse_positive_pid(const char *s, pid_t *out) {
    char *end = NULL;
    long val;

    if (s == NULL || s[0] < '1' || s[0] > '9') {
        return -1;
    }

    for (const char *p = s; *p != '\0'; ++p) {
        if (*p < '0' || *p > '9') {
            return -1;
        }
    }

    errno = 0;
    val = strtol(s, &end, 10);
    if (errno != 0 || end == s || *end != '\0' || val <= 0 || val > INT_MAX) {
        return -1;
    }

    *out = (pid_t)val;
    return 0;
}

/* Returns 1 on success, 0 if process vanished (ENOENT/ESRCH), -1 on error. */
static int read_proc_file(const char *path, char *buf, size_t cap) {
    int fd;
    size_t total = 0;

    if (cap < 2) {
        return -1;
    }

    fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) {
        if (errno == ENOENT || errno == ESRCH) {
            return 0;
        }
        return -1;
    }

    while (total < cap - 1) {
        ssize_t n = read(fd, buf + total, cap - 1 - total);
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            int saved = errno;
            close(fd);
            if (saved == ENOENT || saved == ESRCH) {
                return 0;
            }
            return -1;
        }
        if (n == 0) {
            break;
        }
        total += (size_t)n;
    }

    close(fd);
    buf[total] = '\0';
    return 1;
}

static int parse_proc_stat_state_pgrp(const char *buf, char *state_out, pid_t *pgrp_out) {
    const char *rparen = strrchr(buf, ')');
    char *end = NULL;
    long ppid_val;
    long pgrp_val;

    if (rparen == NULL || rparen[1] != ' ' || rparen[2] == '\0' || rparen[3] != ' ') {
        return -1;
    }

    *state_out = rparen[2];

    errno = 0;
    ppid_val = strtol(rparen + 4, &end, 10);
    if (errno != 0 || end == rparen + 4 || *end != ' ' || ppid_val < 0) {
        return -1;
    }

    errno = 0;
    pgrp_val = strtol(end + 1, &end, 10);
    if (errno != 0 || (*end != ' ' && *end != '\0' && *end != '\n') ||
        pgrp_val < 0 || pgrp_val > INT_MAX) {
        return -1;
    }

    *pgrp_out = (pid_t)pgrp_val;
    return 0;
}

static int verify_proc_status_uid(const char *buf, uid_t step_uid, uid_t engine_uid) {
    const char *line = buf;
    int uid_lines = 0;

    while (*line != '\0') {
        const char *nl = strchr(line, '\n');
        if (strncmp(line, "Uid:\t", 5) == 0) {
            unsigned int ruid = 0, euid = 0, suid = 0, fsuid = 0;
            if (sscanf(line + 5, "%u %u %u %u", &ruid, &euid, &suid, &fsuid) != 4) {
                return -1;
            }
            if (ruid == 0 || euid == 0 || suid == 0 || fsuid == 0) {
                return -1;
            }
            if ((uid_t)ruid == engine_uid || (uid_t)euid == engine_uid ||
                (uid_t)suid == engine_uid || (uid_t)fsuid == engine_uid) {
                return -1;
            }
            if ((uid_t)ruid != step_uid || (uid_t)euid != step_uid ||
                (uid_t)suid != step_uid || (uid_t)fsuid != step_uid) {
                return -1;
            }
            uid_lines++;
        }
        if (nl == NULL) {
            break;
        }
        line = nl + 1;
    }

    return (uid_lines == 1) ? 0 : -1;
}

static int handle_kill(uid_t step_uid, uid_t engine_uid, const char *sig_arg,
                       const char *target_arg) {
    int sig = 0;
    pid_t target_id = 0;
    DIR *proc_dir = NULL;
    struct dirent *de = NULL;
    int group_total = 0;
    int group_live = 0;
    int single_pid_live = 0;

    if (sig_arg == NULL) {
        return 2;
    }
    if (strcmp(sig_arg, "-TERM") == 0) {
        sig = SIGTERM;
    } else if (strcmp(sig_arg, "-KILL") == 0) {
        sig = SIGKILL;
    } else {
        fprintf(stderr, "wally-step-helper: unsupported signal\n");
        return 2;
    }

    if (parse_positive_pid(target_arg, &target_id) != 0 || target_id <= 1) {
        fprintf(stderr, "wally-step-helper: invalid target_id\n");
        return 2;
    }

    if (target_id == getpid() || target_id == getppid() || target_id == getpgrp()) {
        fprintf(stderr, "wally-step-helper: refusing to signal caller hierarchy\n");
        return 1;
    }

    proc_dir = opendir("/proc");
    if (proc_dir == NULL) {
        perror("wally-step-helper: opendir /proc");
        return 1;
    }

    while ((de = readdir(proc_dir)) != NULL) {
        pid_t pid = 0;
        char stat_path[64];
        char status_path[64];
        char stat_buf[4096];
        char status_buf[8192];
        char state = '\0';
        pid_t pgrp = 0;
        int rc;
        int in_group;
        int is_target;
        int is_live;

        if (parse_positive_pid(de->d_name, &pid) != 0) {
            continue;
        }

        snprintf(stat_path, sizeof(stat_path), "/proc/%d/stat", (int)pid);
        rc = read_proc_file(stat_path, stat_buf, sizeof(stat_buf));
        if (rc == 0) {
            continue;
        }
        if (rc < 0 || parse_proc_stat_state_pgrp(stat_buf, &state, &pgrp) != 0) {
            closedir(proc_dir);
            fprintf(stderr, "wally-step-helper: failed reading /proc/%d/stat\n", (int)pid);
            return 1;
        }

        in_group = (pgrp == target_id);
        is_target = (pid == target_id);
        if (!in_group && !is_target) {
            continue;
        }

        snprintf(status_path, sizeof(status_path), "/proc/%d/status", (int)pid);
        rc = read_proc_file(status_path, status_buf, sizeof(status_buf));
        if (rc == 0) {
            continue;
        }
        if (rc < 0 || verify_proc_status_uid(status_buf, step_uid, engine_uid) != 0) {
            closedir(proc_dir);
            fprintf(stderr, "wally-step-helper: target pid/pgrp %d has non-step uid\n",
                    (int)target_id);
            return 1;
        }

        is_live = (state != 'Z' && state != 'X' && state != 'x');
        if (in_group) {
            group_total++;
            if (is_live) {
                group_live++;
            }
        }
        if (is_target && is_live) {
            single_pid_live = 1;
        }
    }

    closedir(proc_dir);

    if (group_live > 0) {
        if (kill(-target_id, sig) == 0 || errno == ESRCH) {
            return 0;
        }
        perror("wally-step-helper: kill -pgid");
        return 1;
    }

    if (group_total == 0 && single_pid_live) {
        if (kill(target_id, sig) == 0 || errno == ESRCH) {
            return 0;
        }
        perror("wally-step-helper: kill pid");
        return 1;
    }

    fprintf(stderr, "wally-step-helper: no live '%s' process matched target %d\n",
            STEP_USER, (int)target_id);
    return 1;
}

#define SECRETS_DIR_PREFIX "wally-secrets-"

static int valid_secrets_basename_char(char c) {
    return (c >= 'A' && c <= 'Z') ||
           (c >= 'a' && c <= 'z') ||
           (c >= '0' && c <= '9') ||
           c == '-' || c == '_';
}

static int validate_secrets_dir_path(const char *path, char *parent_out, size_t parent_cap,
                                     const char **base_out) {
    size_t len;
    const char *p;
    const char *last_slash = NULL;
    const char *base;
    size_t prefix_len = strlen(SECRETS_DIR_PREFIX);
    size_t parent_len;

    if (path == NULL || path[0] != '/') {
        return -1;
    }

    len = strlen(path);
    if (len < prefix_len + 2 || len >= PATH_MAX || path[len - 1] == '/') {
        return -1;
    }

    p = path + 1;
    while (*p != '\0') {
        const char *seg_start = p;
        size_t seg_len;

        while (*p != '\0' && *p != '/') {
            p++;
        }

        seg_len = (size_t)(p - seg_start);
        if (seg_len == 0) {
            return -1;
        }
        if ((seg_len == 1 && seg_start[0] == '.') ||
            (seg_len == 2 && seg_start[0] == '.' && seg_start[1] == '.')) {
            return -1;
        }

        if (*p == '/') {
            last_slash = p;
            p++;
        }
    }

    base = (last_slash != NULL) ? (last_slash + 1) : (path + 1);
    if (strncmp(base, SECRETS_DIR_PREFIX, prefix_len) != 0 ||
        base[prefix_len] == '\0') {
        return -1;
    }

    for (const char *c = base + prefix_len; *c != '\0'; ++c) {
        if (!valid_secrets_basename_char(*c)) {
            return -1;
        }
    }

    if (last_slash == NULL) {
        parent_len = 1;
    } else {
        parent_len = (size_t)(last_slash - path);
        if (parent_len == 0) {
            parent_len = 1;
        }
    }

    if (parent_len + 1 > parent_cap) {
        return -1;
    }

    memcpy(parent_out, path, parent_len);
    parent_out[parent_len] = '\0';
    *base_out = base;
    return 0;
}

static int handle_grant_secrets(uid_t engine_uid, gid_t engine_gid,
                                uid_t step_uid, gid_t step_gid,
                                const char *dir_arg) {
    char parent_path[PATH_MAX];
    const char *base_name = NULL;
    int dfd = -1;
    int dup_fd = -1;
    DIR *dirp = NULL;
    struct stat dst;
    struct dirent *de = NULL;

    if (validate_secrets_dir_path(dir_arg, parent_path, sizeof(parent_path), &base_name) != 0) {
        fprintf(stderr, "wally-step-helper: invalid secrets directory path\n");
        return 2;
    }

    /*
     * Keep saved gid=0 and saved uid=0 while temporarily running with
     * egid=engine_gid and euid=engine_uid (the directory and file owner).
     * This opens and fchmods 0700/0600 paths as their owner (requiring ZERO
     * CAP_DAC_OVERRIDE and ZERO CAP_FOWNER), elevating euid=0 solely around
     * fchown() (requiring only CAP_CHOWN).
     */
    if (setresgid(engine_gid, engine_gid, 0) != 0 || seteuid(engine_uid) != 0) {
        perror("wally-step-helper: seteuid/setegid engine");
        return 1;
    }

    dfd = open(dir_arg, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (dfd < 0) {
        perror("wally-step-helper: open secrets dir");
        return 1;
    }

    if (fstat(dfd, &dst) != 0 || !S_ISDIR(dst.st_mode) ||
        dst.st_uid != engine_uid || (dst.st_mode & 07777) != 0700) {
        fprintf(stderr, "wally-step-helper: secrets dir ownership or mode check failed\n");
        close(dfd);
        return 1;
    }

    dup_fd = fcntl(dfd, F_DUPFD_CLOEXEC, 0);
    if (dup_fd < 0) {
        perror("wally-step-helper: fcntl dup");
        close(dfd);
        return 1;
    }

    dirp = fdopendir(dup_fd);
    if (dirp == NULL) {
        perror("wally-step-helper: fdopendir");
        close(dup_fd);
        close(dfd);
        return 1;
    }

    while ((de = readdir(dirp)) != NULL) {
        struct stat est;
        struct stat fst;
        int ffd = -1;

        if (strcmp(de->d_name, ".") == 0 || strcmp(de->d_name, "..") == 0) {
            continue;
        }

        if (strchr(de->d_name, '/') != NULL) {
            closedir(dirp);
            close(dfd);
            return 1;
        }

        if (fstatat(dfd, de->d_name, &est, AT_SYMLINK_NOFOLLOW) != 0 ||
            !S_ISREG(est.st_mode) || est.st_nlink != 1 || est.st_uid != engine_uid) {
            fprintf(stderr, "wally-step-helper: invalid secret file entry\n");
            closedir(dirp);
            close(dfd);
            return 1;
        }

        ffd = openat(dfd, de->d_name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
        if (ffd < 0) {
            perror("wally-step-helper: openat secret file");
            closedir(dirp);
            close(dfd);
            return 1;
        }

        if (fstat(ffd, &fst) != 0 ||
            fst.st_dev != est.st_dev || fst.st_ino != est.st_ino ||
            !S_ISREG(fst.st_mode) || fst.st_nlink != 1 || fst.st_uid != engine_uid) {
            fprintf(stderr, "wally-step-helper: secret file verification failed\n");
            close(ffd);
            closedir(dirp);
            close(dfd);
            return 1;
        }

        if (fchmod(ffd, 0600) != 0) {
            perror("wally-step-helper: fchmod secret file");
            close(ffd);
            closedir(dirp);
            close(dfd);
            return 1;
        }

        if (seteuid(0) != 0 || setegid(0) != 0) {
            perror("wally-step-helper: elevate for fchown");
            close(ffd);
            closedir(dirp);
            close(dfd);
            return 1;
        }

        if (fchown(ffd, step_uid, step_gid) != 0) {
            perror("wally-step-helper: fchown secret file");
            close(ffd);
            closedir(dirp);
            close(dfd);
            return 1;
        }

        if (setegid(engine_gid) != 0 || seteuid(engine_uid) != 0) {
            perror("wally-step-helper: restore engine euid");
            close(ffd);
            closedir(dirp);
            close(dfd);
            return 1;
        }

        close(ffd);
    }

    closedir(dirp);

    if (fchmod(dfd, 0700) != 0) {
        perror("wally-step-helper: fchmod secrets dir");
        close(dfd);
        return 1;
    }

    if (seteuid(0) != 0 || setegid(0) != 0) {
        perror("wally-step-helper: elevate for dir fchown");
        close(dfd);
        return 1;
    }

    if (fchown(dfd, step_uid, step_gid) != 0) {
        perror("wally-step-helper: fchown secrets dir");
        close(dfd);
        return 1;
    }

    close(dfd);
    return 0;
}

static int open_owned_dir_no_follow(int parent_fd, const char *name, uid_t owner_uid) {
    int fd = openat(parent_fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);

    if (fd < 0 && errno == EACCES) {
        int path_fd = openat(parent_fd, name, O_PATH | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (path_fd >= 0) {
            struct stat st;
            char fd_link[64];
            if (fstat(path_fd, &st) == 0 && S_ISDIR(st.st_mode) && st.st_uid == owner_uid) {
                snprintf(fd_link, sizeof(fd_link), "/proc/self/fd/%d", path_fd);
                (void)chmod(fd_link, 0700);
            }
            close(path_fd);
            fd = openat(parent_fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        }
    }

    return fd;
}

static int purge_secrets_dir_fd(int dfd, uid_t owner_uid, int depth) {
    int dup_fd = -1;
    DIR *dirp = NULL;
    struct dirent *de = NULL;

    if (depth > 4) {
        return -1;
    }

    dup_fd = fcntl(dfd, F_DUPFD_CLOEXEC, 0);
    if (dup_fd < 0) {
        return -1;
    }

    dirp = fdopendir(dup_fd);
    if (dirp == NULL) {
        close(dup_fd);
        return -1;
    }

    while ((de = readdir(dirp)) != NULL) {
        struct stat est;

        if (strcmp(de->d_name, ".") == 0 || strcmp(de->d_name, "..") == 0) {
            continue;
        }

        if (fstatat(dfd, de->d_name, &est, AT_SYMLINK_NOFOLLOW) != 0) {
            closedir(dirp);
            return -1;
        }

        if (est.st_uid != owner_uid) {
            closedir(dirp);
            return -1;
        }

        if (S_ISDIR(est.st_mode)) {
            int sub_fd = open_owned_dir_no_follow(dfd, de->d_name, owner_uid);
            if (sub_fd < 0) {
                closedir(dirp);
                return -1;
            }
            if (purge_secrets_dir_fd(sub_fd, owner_uid, depth + 1) != 0) {
                close(sub_fd);
                closedir(dirp);
                return -1;
            }
            close(sub_fd);
            if (unlinkat(dfd, de->d_name, AT_REMOVEDIR) != 0) {
                closedir(dirp);
                return -1;
            }
        } else {
            if (unlinkat(dfd, de->d_name, 0) != 0) {
                closedir(dirp);
                return -1;
            }
        }
    }

    closedir(dirp);
    return 0;
}

static int handle_cleanup_secrets(uid_t engine_uid, gid_t engine_gid,
                                  uid_t step_uid, gid_t step_gid,
                                  const char *dir_arg) {
    char parent_path[PATH_MAX];
    const char *base_name = NULL;
    int pfd = -1;
    int dfd = -1;
    struct stat target_st;
    struct stat dst;
    struct stat pst;
    uid_t target_uid = 0;
    gid_t target_gid = 0;

    if (validate_secrets_dir_path(dir_arg, parent_path, sizeof(parent_path), &base_name) != 0) {
        fprintf(stderr, "wally-step-helper: invalid secrets directory path\n");
        return 2;
    }

    pfd = open(parent_path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (pfd < 0) {
        perror("wally-step-helper: open secrets parent");
        return 1;
    }

    if (fstatat(pfd, base_name, &target_st, AT_SYMLINK_NOFOLLOW) != 0) {
        if (errno == ENOENT) {
            close(pfd);
            return 0;
        }
        perror("wally-step-helper: fstatat secrets dir");
        close(pfd);
        return 1;
    }

    if (!S_ISDIR(target_st.st_mode)) {
        fprintf(stderr, "wally-step-helper: secrets target is not a directory\n");
        close(pfd);
        return 1;
    }

    if (target_st.st_uid == step_uid) {
        target_uid = step_uid;
        target_gid = step_gid;
    } else if (target_st.st_uid == engine_uid) {
        target_uid = engine_uid;
        target_gid = engine_gid;
    } else {
        fprintf(stderr, "wally-step-helper: secrets dir owner mismatch\n");
        close(pfd);
        return 1;
    }

    /*
     * Drop privileges irreversibly to the directory owner (wally-step or wally)
     * BEFORE opening or unlinking anything inside it. As the real owner, openat,
     * unlinkat and AT_REMOVEDIR under sticky /tmp require ZERO extra Linux
     * capabilities (no DAC_OVERRIDE, no FOWNER, no CHOWN).
     */
    if (setgroups(0, NULL) != 0 ||
        setresgid(target_gid, target_gid, target_gid) != 0 ||
        setresuid(target_uid, target_uid, target_uid) != 0 ||
        setuid(0) != -1 || getuid() != target_uid || geteuid() != target_uid) {
        perror("wally-step-helper: cleanup privilege drop");
        close(pfd);
        return 1;
    }

    dfd = open_owned_dir_no_follow(pfd, base_name, target_uid);
    if (dfd < 0) {
        if (errno == ENOENT) {
            close(pfd);
            return 0;
        }
        perror("wally-step-helper: open secrets dir");
        close(pfd);
        return 1;
    }

    if (fstat(dfd, &dst) != 0 || !S_ISDIR(dst.st_mode) ||
        dst.st_dev != target_st.st_dev || dst.st_ino != target_st.st_ino ||
        dst.st_uid != target_uid) {
        fprintf(stderr, "wally-step-helper: secrets dir verification failed\n");
        close(dfd);
        close(pfd);
        return 1;
    }

    if (purge_secrets_dir_fd(dfd, target_uid, 0) != 0) {
        fprintf(stderr, "wally-step-helper: failed purging secrets dir entries\n");
        close(dfd);
        close(pfd);
        return 1;
    }

    if (fstatat(pfd, base_name, &pst, AT_SYMLINK_NOFOLLOW) != 0 ||
        pst.st_dev != dst.st_dev || pst.st_ino != dst.st_ino) {
        fprintf(stderr, "wally-step-helper: secrets dir changed during cleanup\n");
        close(dfd);
        close(pfd);
        return 1;
    }

    close(dfd);

    if (unlinkat(pfd, base_name, AT_REMOVEDIR) != 0) {
        perror("wally-step-helper: rmdir secrets dir");
        close(pfd);
        return 1;
    }

    close(pfd);
    return 0;
}

int main(int argc, char **argv) {
    uid_t caller_uid = getuid();
    uid_t engine_uid = 0;
    gid_t engine_gid = 0;
    uid_t step_uid = 0;
    gid_t step_gid = 0;

    if (caller_uid == 0) {
        fprintf(stderr, "wally-step-helper: direct root invocation forbidden\n");
        return 126;
    }

    if (geteuid() != 0) {
        fprintf(stderr,
                "wally-step-helper: effective uid is %u (expected 0; ensure container allows setuid on /usr/local/bin/wally-step-helper)\n",
                (unsigned int)geteuid());
        return 111;
    }

    if (resolve_identities(&engine_uid, &engine_gid, &step_uid, &step_gid) != 0) {
        return 111;
    }

    if (caller_uid != engine_uid) {
        fprintf(stderr, "wally-step-helper: caller uid %u is not '%s'\n",
                (unsigned int)caller_uid, ENGINE_USER);
        return 126;
    }

    if (argc == 4 && strcmp(argv[1], "exec") == 0) {
        return handle_exec(step_uid, step_gid, argv[2], argv[3]);
    }

    if (argc == 4 && strcmp(argv[1], "kill") == 0) {
        return handle_kill(step_uid, engine_uid, argv[2], argv[3]);
    }

    if (argc == 3 && strcmp(argv[1], "grant-secrets") == 0) {
        return handle_grant_secrets(engine_uid, engine_gid, step_uid, step_gid, argv[2]);
    }

    if (argc == 3 && strcmp(argv[1], "cleanup-secrets") == 0) {
        return handle_cleanup_secrets(engine_uid, engine_gid, step_uid, step_gid, argv[2]);
    }

    fprintf(stderr,
            "usage:\n"
            "  wally-step-helper exec %s <command>\n"
            "  wally-step-helper kill <-TERM|-KILL> <target_id>\n"
            "  wally-step-helper grant-secrets <dir>\n"
            "  wally-step-helper cleanup-secrets <dir>\n",
            STEP_USER);
    return 2;
}
