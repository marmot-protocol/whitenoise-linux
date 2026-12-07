package main

import "core:slice"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"

@(private)
Search_Rank :: enum {None, Typo, Literal, Title}

@(private)
LOCAL_SEARCH_WORD_MAX :: 64

@(private)
Search_Term :: struct {
	text: string,
	runes: []rune,
}

@(private)
Local_Search :: struct {
	phrase: string,
	terms: []Search_Term,
}

@(private)
local_search_fold :: proc(text: string) -> string {
	ascii, lower := true, true
	for c in transmute([]u8)text {
		if c >= 128 {ascii = false; break}
		if c >= 'A' && c <= 'Z' {lower = false}
	}
	if ascii {return lower ? text : strings.to_lower(text, context.temp_allocator)}
	folded := gs_fold(text)
	bytes := transmute([]u8)folded
	out := 0
	for r, at in folded {
		if r >= '\u0300' && r <= '\u036f' {continue}
		n := utf8.rune_size(r)
		if out != at {copy(bytes[out:], bytes[at:at + n])}
		out += n
	}
	return string(bytes[:out])
}

@(private)
local_search :: proc(query: string) -> (search: Local_Search) {
	search.phrase = strings.trim_space(local_search_fold(query))
	if search.phrase == "" {return}
	terms := make([dynamic]Search_Term, context.temp_allocator)
	rest := search.phrase
	for word in strings.fields_iterator(&rest) {
		term := Search_Term{text = word}
		if count := utf8.rune_count(word); count >= 4 && count <= LOCAL_SEARCH_WORD_MAX {
			term.runes = utf8.string_to_runes(word, context.temp_allocator)
		}
		append(&terms, term)
	}
	search.terms = terms[:]
	return
}

@(private = "file")
search_prefix :: proc(word, prefix: []rune) -> bool {
	return len(word) >= len(prefix) && slice.equal(word[:len(prefix)], prefix)
}

@(private = "file")
search_one_edit :: proc(word, query: []rune) -> bool {
	i := 0
	for i < min(len(word), len(query)) && word[i] == query[i] {i += 1}
	w, q := word[i:], query[i:]
	if len(q) == 0 || search_prefix(w, q[1:]) {return true}
	if len(w) == 0 {return false}
	return search_prefix(w[1:], q[1:]) || search_prefix(w[1:], q) ||
	       (len(w) >= 2 && len(q) >= 2 && w[0] == q[1] && w[1] == q[0] && search_prefix(w[2:], q[2:]))
}

@(private = "file")
search_near_word :: proc(text: string, query: []rune) -> bool {
	word: [LOCAL_SEARCH_WORD_MAX + 1]rune
	n := 0
	for r in text {
		if unicode.is_letter(r) || unicode.is_digit(r) {
			if n < len(query) + 1 {word[n] = r; n += 1}
		} else if n > 0 {
			if search_one_edit(word[:n], query) {return true}
			n = 0
		}
	}
	return n > 0 && search_one_edit(word[:n], query)
}

@(private)
local_search_rank :: proc(text: string, search: Local_Search) -> Search_Rank {
	if strings.contains(text, search.phrase) {return .Literal}
	rank := Search_Rank.Literal
	for term in search.terms {
		if strings.contains(text, term.text) {continue}
		if rank == .Typo || len(term.runes) == 0 || !search_near_word(text, term.runes) {return .None}
		rank = .Typo
	}
	return rank
}
