#define main tts_helper_main
#include "../app/tts.c"
#undef main
#include <assert.h>
#include <sys/mman.h>
#include <sys/wait.h>

static void expect_chunk(const char *text, const char *chunk) {
    size_t n = chunk_length(text, strlen(text));
    if (n != strlen(chunk) || memcmp(text, chunk, n)) {
        fprintf(stderr, "\"%s\": got \"%.*s\", want \"%s\"\n", text, (int)n, text, chunk);
        abort();
    }
}

static void test_long_initials(void) {
    size_t page = (size_t)sysconf(_SC_PAGESIZE), length = 4 * page;
    char *text = mmap(NULL, length, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    assert(text != MAP_FAILED);
    for (size_t i = 0; i < length; ++i) {
        text[i] = "A. "[i % 3];
    }
    assert(!mprotect(text, 3 * page, PROT_NONE));
    size_t period = 3 * page + 128;
    while (text[period] != '.') {
        ++period;
    }
    wn_period_continues(text, length, period);
    assert(!munmap(text, length));
}

static int shared_memory_contains(const char *needle) {
    GDir *dir = g_dir_open("/dev/shm", 0, NULL);
    assert(dir);
    int found = 0;
    for (const char *name; (name = g_dir_read_name(dir));) {
        char *path = g_build_filename("/dev/shm", name, NULL);
        char *data = NULL;
        gsize size = 0;
        if (g_str_has_prefix(name, "wn-") && g_file_get_contents(path, &data, &size, NULL)) {
            found |= memmem(data, size, needle, strlen(needle)) != NULL;
        }
        g_free(data);
        g_free(path);
    }
    g_dir_close(dir);
    return found;
}

static void test_killed_during_detection(void) {
    char dir[] = "/tmp/wn-tts-test-XXXXXX";
    assert(mkdtemp(dir));
    char *program = g_build_filename(dir, "wn-tts", NULL);
    char *helper = g_build_filename(dir, "wn-translate", NULL);
    char *ready = g_build_filename(dir, "ready", NULL);
    char *hold = g_build_filename(dir, "hold", NULL);
    char *script =
        g_strdup_printf("#!/bin/sh\necho started >'%s'\nread -r line <'%s'\n", ready, hold);
    assert(g_file_set_contents(helper, script, -1, NULL) && !chmod(helper, 0700));
    assert(!mkfifo(ready, 0600) && !mkfifo(hold, 0600));
    char message[64];
    snprintf(message, sizeof(message), "private message %ld", (long)getpid());

    pid_t child = fork();
    assert(child >= 0);
    if (!child) {
        detect_language(program, dir, message, strlen(message));
        close(open(ready, O_WRONLY));
        _exit(1);
    }
    char *started = NULL;
    assert(g_file_get_contents(ready, &started, NULL, NULL) && !strcmp(started, "started\n"));
    assert(!kill(child, SIGKILL));
    int status;
    assert(waitpid(child, &status, 0) == child && WIFSIGNALED(status));
    int leaked = shared_memory_contains(message);
    int release = open(hold, O_WRONLY);
    assert(release >= 0 && !close(release));
    assert(!leaked);

    assert(!unlink(helper) && !unlink(ready) && !unlink(hold) && !rmdir(dir));
    g_free(started);
    g_free(script);
    g_free(hold);
    g_free(ready);
    g_free(helper);
    g_free(program);
}

int main(int argc, char **argv) {
    test_long_initials();
    test_killed_during_detection();
    expect_chunk("Hello there. Next one.", "Hello there.");
    expect_chunk("Really? Yes.", "Really?");
    expect_chunk("最初です。次です。", "最初です。");
    expect_chunk("Wait... Go on.", "Wait...");
    expect_chunk("I said no. Then I left.", "I said no.");
    expect_chunk("So do I. Then we left.", "So do I.");
    expect_chunk("It costs 3.14. Next.", "It costs 3.14.");
    expect_chunk("i am home. then slept", "i am home.");
    expect_chunk("Eggs, milk, etc. Then we left.", "Eggs, milk, etc.");
    expect_chunk("Seen by Mr. and Mrs. Jones. Next.", "Seen by Mr. and Mrs. Jones.");
    expect_chunk("By J. R. R. Tolkien. Next.", "By J. R. R. Tolkien.");
    expect_chunk("By J.R.R. Tolkien. Next.", "By J.R.R. Tolkien.");
    expect_chunk("Bread, e.g. rye. Next.", "Bread, e.g. rye.");
    expect_chunk("See No. 5 now. Next.", "See No. 5 now.");
    expect_chunk("Er kommt z. B. am 3. Oktober. Gut.", "Er kommt z. B. am 3. Oktober.");
    expect_chunk("La Sra. García llegó. Bien.", "La Sra. García llegó.");
    expect_chunk("Il dott. Rossi arriva. Bene.", "Il dott. Rossi arriva.");
    expect_chunk("Přijde 3. května. Dobře.", "Přijde 3. května.");
    expect_chunk("А. С. Пушкин писал. Да.", "А. С. Пушкин писал.");
    expect_chunk("Книги и т. д. Потом чай.", "Книги и т. д.");
    expect_chunk("डॉ. शर्मा आए. फिर गए.", "डॉ. शर्मा आए.");

    GString *text = g_string_new(NULL);
    while (text->len < 4 * CHUNK_BYTES) {
        g_string_append(text, "Dr. Żółć ");
    }
    for (size_t at = 0; at < text->len;) {
        size_t n = chunk_length(text->str + at, text->len - at);
        assert(n > 0 && n <= CHUNK_BYTES && g_utf8_validate(text->str + at, n, NULL));
        at += n;
    }
    g_string_free(text, TRUE);

    const char *message = argc == 4 ? argv[2] : "Hello";
    const char *program = argc == 4 ? argv[0] : "/nonexistent/wn-tts";
    const char *detected =
        detect_language(program, argc == 4 ? argv[1] : "/nonexistent", message, strlen(message));
    assert(argc == 4 ? detected && !strcmp(detected, argv[3]) : !detected);
    return 0;
}
