#include "sentence.h"
#include <stdint.h>
#include <string.h>

enum { KEY_BYTES = 32, ORDINAL_DIGITS = 2, YEAR_DIGITS = 4 };

typedef enum { BEFORE_WORD, BEFORE_NUMBER, MAY_END } AbbreviationKind;

typedef struct {
    AbbreviationKind kind;
    const char *const *words;
} AbbreviationGroup;

static const char *const before_word[] = {
    "mr",     "mrs",    "Ms",       "dr",    "prof", "St",   "Gen",   "Col",  "Capt", "Lt",
    "Sgt",    "Rep",    "Sen",      "Gov",   "Rev",  "Hon",  "vs",    "e.g",  "eg",   "i.e",
    "cf",     "approx", "Hr",       "Fr",    "Frl",  "Dipl", "z.b",   "d.h",  "z.t",  "bzw",
    "evtl",   "ggf",    "inkl",     "exkl",  "zzgl", "vgl",  "sog",   "MM",   "Mgr",  "p.ex",
    "sr",     "sra",    "srta",     "dra",   "Exmo", "Exma", "profa", "p.ej", "Sig",  "Sigg",
    "sig.ra", "dott",   "dott.ssa", "avv",   "Ing",  "p.es", "dhr",   "mevr", "mw",   "drs",
    "bijv",   "bv",     "d.w.z",    "f.eks", "t.ex", "bl.a", "dvs",   "esim", "nt",   "pvz",
    "piem",   "t.y",    "tzw",      "tzv",   "tj",   "m.in", "inż",   "mgr",  "ul",   "např",
    "napr",   "npr",    "mj",       "resp",  "Bc",   "MUDr", "JUDr",  "dl",   "örn",  "Doç",
    "Sn",     "Av",     "yth",      "Bpk",   "TP",   "TS",   "ThS",   "PGS",  "GS",   "т",
    "т.е",    "т.н",    "напр",     "проф",  "ул",   "вул",  "бул",   "π.χ",  "δηλ",  "βλ",
    "См",     "κ",      "डॉ",       "د",     NULL};
static const char *const before_number[] = {
    "no",  "nos", "nr",  "n",   "núm",  "nro", "num", "p",   "pp",  "pg",  "pág", "pag",
    "s",   "str", "стр", "σελ", "lk",   "vol", "fig", "abb", "abs", "art", "ch",  "sec",
    "tel", "тел", "ca",  "est", "env",  "kb",  "č",   "čl",  "jan", "feb", "mar", "apr",
    "jun", "jul", "aug", "sep", "sept", "oct", "okt", "nov", "dec", "dez", NULL};
static const char *const may_end[] = {
    "etc", "al",  "jr",    "inc",  "ltd", "corp", "co",   "bros", "dept", "a.m", "p.m",
    "u.s", "u.k", "u.s.a", "e.u",  "u.n", "d.c",  "ph.d", "usw",  "u.a",  "o.ä", "u.s.w",
    "geb", "Ud",  "Uds",   "Vd",   "ecc", "enz",  "osv",  "m.m",  "jne",  "yms", "jms",
    "kt",  "utt", "u.c",   "itd",  "itp", "itn",  "np",   "atd",  "apod", "ş.a", "stb",
    "vb",  "dll", "dsb",   "dst",  "v.v", "см",   "г",    "гг",   "др",   "т.д", "т.п",
    "руб", "тыс", "млн",   "млрд", "ін",  "κ.λπ", "κ.ά",  NULL};
static const AbbreviationGroup abbreviations[] = {
    {BEFORE_WORD, before_word}, {BEFORE_NUMBER, before_number}, {MAY_END, may_end}};
static const char *const months_and_centuries[] = {
    "Januar", "Februar",   "März",    "April",    "Mai",      "Juni",        "Juli",
    "August", "September", "Oktober", "November", "Dezember", "Jahrhundert", NULL};

static uint32_t rune_at(const char *text, size_t length, size_t at, size_t *size) {
    const unsigned char *s = (const unsigned char *)text + at;
    size_t n = s[0] < 0x80 ? 1 : s[0] < 0xe0 ? 2 : s[0] < 0xf0 ? 3 : 4;
    if (n > length - at) {
        *size = 1;
        return s[0];
    }
    *size = n;
    uint32_t rune = n == 1 ? s[0] : s[0] & (0xffu >> (n + 1));
    for (size_t i = 1; i < n; ++i) {
        rune = rune << 6 | (s[i] & 0x3f);
    }
    return rune;
}

static size_t rune_before(const char *text, size_t at) {
    size_t start = at - 1;
    while (start > 0 && at - start < 4 && ((unsigned char)text[start] & 0xc0) == 0x80) {
        --start;
    }
    return start;
}

static uint32_t lower(uint32_t c) {
    if ((c >= 'A' && c <= 'Z') || (c >= 0xc0 && c <= 0xde && c != 0xd7) ||
        (c >= 0x391 && c <= 0x3ab) || (c >= 0x410 && c <= 0x42f)) {
        return c + 32;
    }
    if ((c >= 0x139 && c <= 0x148) || (c >= 0x179 && c <= 0x17e)) {
        return c + (c & 1);
    }
    if (c == 0x130 || c == 0x131 || c == 0x138 || c == 0x149 || c == 0x17f) {
        return c;
    }
    if (c == 0x178) {
        return 0xff;
    }
    if ((c >= 0x100 && c <= 0x17f) || (c >= 0x1ea0 && c <= 0x1eff) || c == 0x1a0 || c == 0x490) {
        return c | 1;
    }
    if (c == 0x1af) {
        return 0x1b0;
    }
    if (c == 0x386) {
        return 0x3ac;
    }
    if (c >= 0x388 && c <= 0x38a) {
        return c + 37;
    }
    if (c == 0x38c) {
        return 0x3cc;
    }
    if (c == 0x38e || c == 0x38f) {
        return c + 63;
    }
    return c >= 0x400 && c <= 0x40f ? c + 80 : c;
}

static int is_upper(uint32_t c) {
    return lower(c) != c || c == 0x130;
}

static int is_lower(uint32_t c) {
    return (c >= 'a' && c <= 'z') ||
           (!is_upper(c) && ((c >= 0xdf && c <= 0x17f && c != 0xf7) || c == 0x1a1 || c == 0x1b0 ||
                             (c >= 0x3ac && c <= 0x3ce) || (c >= 0x430 && c <= 0x45f) ||
                             c == 0x491 || (c >= 0x1ea0 && c <= 0x1eff)));
}

static int is_digit(uint32_t c) {
    return c >= '0' && c <= '9';
}

static int is_letter(uint32_t c) {
    return is_upper(c) || is_lower(c);
}

static int is_space(uint32_t c) {
    return c == ' ' || (c >= '\t' && c <= '\r') || c == 0xa0 || c == 0x202f;
}

static int is_quote(uint32_t c) {
    return c == '"' || c == '\'' || c == 0xab || c == 0xbb || (c >= 0x2018 && c <= 0x201f);
}

static int starts_word(uint32_t c) {
    return is_space(c) || is_quote(c) || c == '(' || c == '[' || c == '{' || c == '/' || c == '-' ||
           c == ',' || c == ';' || c == ':' || c == 0xa1 || c == 0xbf;
}

static size_t word_start(const char *text, size_t end) {
    size_t start = end;
    while (start > 0 && end - start < KEY_BYTES) {
        size_t size, previous = rune_before(text, start);
        if (starts_word(rune_at(text, end, previous, &size))) {
            break;
        }
        start = previous;
    }
    return start;
}

static int single_letter(const char *text, size_t start, size_t end) {
    size_t size;
    return start < end && is_letter(rune_at(text, end, start, &size)) && start + size == end;
}

static size_t spaced_initials_start(const char *text, size_t start, size_t period) {
    size_t end = period;
    while (period - start < KEY_BYTES && single_letter(text, start, end) && start >= 3 &&
           text[start - 1] == ' ' && text[start - 2] == '.') {
        size_t previous_end = start - 2, previous = word_start(text, previous_end);
        if (!single_letter(text, previous, previous_end)) {
            break;
        }
        start = previous;
        end = previous_end;
    }
    return start;
}

static size_t put_rune(char *out, uint32_t c) {
    if (c < 0x80) {
        out[0] = (char)c;
        return 1;
    }
    if (c < 0x800) {
        out[0] = (char)(0xc0 | c >> 6);
        out[1] = (char)(0x80 | (c & 0x3f));
        return 2;
    }
    if (c < 0x10000) {
        out[0] = (char)(0xe0 | c >> 12);
        out[1] = (char)(0x80 | (c >> 6 & 0x3f));
        out[2] = (char)(0x80 | (c & 0x3f));
        return 3;
    }
    out[0] = (char)(0xf0 | c >> 18);
    out[1] = (char)(0x80 | (c >> 12 & 0x3f));
    out[2] = (char)(0x80 | (c >> 6 & 0x3f));
    out[3] = (char)(0x80 | (c & 0x3f));
    return 4;
}

static int find_abbreviation(const char *exact, const char *folded, AbbreviationKind *kind) {
    for (size_t group = 0; group < sizeof(abbreviations) / sizeof(abbreviations[0]); ++group) {
        for (const char *const *word = abbreviations[group].words; *word; ++word) {
            if (!strcmp(*word, exact) || !strcmp(*word, folded)) {
                *kind = abbreviations[group].kind;
                return 1;
            }
        }
    }
    return 0;
}

static int starts_with_month(const char *text, size_t length) {
    for (const char *const *word = months_and_centuries; *word; ++word) {
        size_t n = strlen(*word), size;
        if (length >= n && !memcmp(text, *word, n) &&
            (length == n || !is_letter(rune_at(text, length, n, &size)))) {
            return 1;
        }
    }
    return 0;
}

int wn_period_continues(const char *text, size_t length, size_t period) {
    size_t size, next = period + 1;
    if ((period > 0 && text[period - 1] == '.') || (next < length && text[next] == '.')) {
        return 0;
    }
    int closed = 0;
    for (; next < length; next += size) {
        uint32_t c = rune_at(text, length, next, &size);
        if (!is_quote(c) && c != ')' && c != ']' && c != '}') {
            break;
        }
        closed = 1;
    }
    size_t gap = next;
    for (; next < length; next += size) {
        uint32_t c = rune_at(text, length, next, &size);
        if (c == '\n' || c == '\r') {
            return 0;
        }
        if (!is_space(c) && (next == gap || (!is_quote(c) && c != '(' && c != '['))) {
            break;
        }
    }
    if (next == gap || next >= length) {
        return 0;
    }
    uint32_t following = rune_at(text, length, next, &size);
    size_t after = next + size;

    size_t word = word_start(text, period);
    size_t start = spaced_initials_start(text, word, period);
    if (start == period || period - start >= KEY_BYTES) {
        return 0;
    }
    char exact[KEY_BYTES], folded[KEY_BYTES * 2];
    size_t exact_size = 0, folded_size = 0;
    int digits = 1, initials = 1, letters_since_dot = 0, dots = 0;
    for (size_t i = start; i < period; i += size) {
        uint32_t c = rune_at(text, period, i, &size);
        if (c == ' ') {
            continue;
        }
        memcpy(exact + exact_size, text + i, size);
        exact_size += size;
        folded_size += put_rune(folded + folded_size, lower(c));
        digits &= is_digit(c);
        if (c == '.') {
            ++dots;
            letters_since_dot = 0;
        } else {
            initials &= is_upper(c) && ++letters_since_dot == 1;
        }
    }
    exact[exact_size] = 0;
    folded[folded_size] = 0;

    if (digits) {
        int line_start = start == 0 || text[start - 1] == '\n';
        if (exact_size <= ORDINAL_DIGITS &&
            (line_start || is_digit(following) || starts_with_month(text + next, length - next))) {
            return !closed;
        }
        return exact_size <= YEAR_DIGITS && !closed && is_lower(following);
    }
    if (!closed && after < length && text[after] == '.' && is_letter(following) &&
        single_letter(text, word, period)) {
        return 1;
    }
    AbbreviationKind kind;
    if (find_abbreviation(exact, folded, &kind)) {
        if (kind == BEFORE_WORD && !closed) {
            return 1;
        }
        if (kind == BEFORE_NUMBER) {
            return !closed && (is_digit(following) || following == '+');
        }
        return is_lower(following) || is_digit(following);
    }
    if (initials && strcmp(exact, "I")) {
        return !closed;
    }
    return dots > 0 && initials == 0 && letters_since_dot <= 1 && is_lower(following);
}
