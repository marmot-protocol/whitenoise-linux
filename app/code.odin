// Source-code previews: one small tokenizer that colors comments,
// strings, numbers, and keywords, rendered as monospace lines with a
// line-number gutter.
//
//   code_view_make → per-line runs, tokenized once at open
//   code_lines     → the nendo rows, shared by the tile and the modal
package main

import "core:fmt"
import "core:strings"

import "nendo"
import rl "sdlrl"

// Colors come from the active theme's own tokens, so a light or retro
// pack stays readable without new pack fields.
Code_Kind :: enum u8 {
	Plain,
	Comment,
	Str,
	Number,
	Keyword,
}

CODE_MAX_LINES :: 4000 // parse cap; a generated file can be enormous
CODE_TILE_LINES :: 14 // rows on a timeline tile
@(private = "file")
CODE_FONT_SIZE :: u16(11)

// One colored span of a line; text borrows from the view's source.
Code_Run :: struct {
	text: string,
	kind: Code_Kind,
}

Code_Line :: struct {
	text: string,
	runs: []Code_Run,
}

@(private)
Code_Row :: struct {
	line, run, skip, length: i32,
}

@(private)
Mono_Plan :: struct {
	width, ui_scale, text_scale: f32,
	metrics:                     u32,
	limit:                       int,
}

Code_View :: struct {
	src:   string, // owned
	lines: []Code_Line,
	total: int,
	lang:  string, // label shown in the modal header
	rows:  [dynamic]Code_Row,
	plan:  Mono_Plan,
}

@(private = "file")
Code_Lang :: struct {
	label:     string,
	exts:      []string,
	line:      string, // line-comment token
	open:      string, // block-comment open, "" when the family has none
	close:     string,
	keywords:  string,
	fold_case: bool,
}

@(private = "file")
CODE_LANGS := []Code_Lang {
	{label = N_("Text"), exts = {".txt", ".log"}},
	{label = "JSON", exts = {".json", ".jsonl", ".ndjson"}},
	{
		label = "Odin",
		exts = {".odin"},
		line = "//",
		open = "/*",
		close = "*/",
		keywords = "asm auto_cast bit_field bit_set bool break case cast context continue cstring defer distinct do dynamic else enum f16 f32 f64 fallthrough false for foreign i128 i16 i32 i64 i8 if import in int map matrix nil not_in or_break or_continue or_else or_return package proc rawptr return rune string struct switch transmute true typeid u128 u16 u32 u64 u8 uint uintptr union using when where",
	},
	{
		label = "C",
		exts = {".c", ".h"},
		line = "//",
		open = "/*",
		close = "*/",
		keywords = "_Alignas _Alignof _Atomic _Bool _Generic _Noreturn _Static_assert _Thread_local alignas alignof auto bool break case char const constexpr continue default do double else enum extern false float for goto if inline int long nullptr register restrict return short signed sizeof static static_assert struct switch thread_local true typedef typeof union unsigned void volatile while",
	},
	{
		label = "C++",
		exts = {".cc", ".cpp", ".hpp"},
		line = "//",
		open = "/*",
		close = "*/",
		keywords = "alignas alignof and asm auto bool break case catch char char16_t char32_t char8_t class co_await co_return co_yield concept const const_cast consteval constexpr constinit continue decltype default delete do double dynamic_cast else enum explicit export extern false final float for friend goto if inline int long mutable namespace new noexcept not nullptr operator or override private protected public register reinterpret_cast requires return short signed sizeof static static_assert static_cast struct switch template this thread_local throw true try typedef typeid typename union unsigned using virtual void volatile wchar_t while",
	},
	{
		label = "C#",
		exts = {".cs"},
		line = "//",
		open = "/*",
		close = "*/",
		keywords = "abstract as async await base bool break byte case catch char checked class const continue decimal default delegate do double dynamic else enum event explicit extern false finally fixed float for foreach goto if implicit in init int interface internal is lock long namespace new null object operator out override params private protected public readonly record ref required return sbyte sealed short sizeof stackalloc static string struct switch this throw true try typeof uint ulong unchecked unsafe ushort using var virtual void volatile when where while with yield",
	},
	{
		label = "Java",
		exts = {".java"},
		line = "//",
		open = "/*",
		close = "*/",
		keywords = "abstract assert boolean break byte case catch char class continue default do double else enum extends false final finally float for if implements import instanceof int interface long native new null package permits private protected public record return sealed short static strictfp super switch synchronized this throw throws transient true try var void volatile while yield",
	},
	{
		label = "Go",
		exts = {".go"},
		line = "//",
		open = "/*",
		close = "*/",
		keywords = "any bool break byte case chan complex128 complex64 const continue default defer else error fallthrough false float32 float64 for func go goto if import int int16 int32 int64 int8 interface iota map nil package range return rune select string struct switch true type uint uint16 uint32 uint64 uint8 uintptr var",
	},
	{
		label = "Rust",
		exts = {".rs"},
		line = "//",
		open = "/*",
		close = "*/",
		keywords = "Self as async await bool break char const continue crate dyn else enum extern f32 f64 false fn for i128 i16 i32 i64 i8 if impl in isize let loop match mod move mut pub ref return self static str struct super trait true type u128 u16 u32 u64 u8 union unsafe use usize where while",
	},
	{
		label = "JavaScript",
		exts = {".js", ".mjs", ".jsx"},
		line = "//",
		open = "/*",
		close = "*/",
		keywords = "as async await break case catch class const continue debugger default delete do else export extends false finally for from function get if import in instanceof let new null of return set static super switch this throw true try typeof undefined var void while with yield",
	},
	{
		label = "TypeScript",
		exts = {".ts", ".tsx"},
		line = "//",
		open = "/*",
		close = "*/",
		keywords = "abstract any as asserts async await bigint boolean break case catch class const continue debugger declare default delete do else enum export extends false finally for from function get if implements import in infer instanceof interface is keyof let namespace never new null number object of override private protected public readonly return satisfies set static string super switch symbol this throw true try type typeof undefined unique unknown var void while with yield",
	},
	{
		label = "Swift",
		exts = {".swift"},
		line = "//",
		open = "/*",
		close = "*/",
		keywords = "Any Self actor as associatedtype async await break case catch class continue default defer deinit do else enum extension fallthrough false fileprivate final for func guard if import in indirect init inout internal is lazy let mutating nil nonmutating open operator override private protocol public repeat required rethrows return self some static struct subscript super switch throw throws true try typealias unowned var weak where while",
	},
	{
		label = "Kotlin",
		exts = {".kt"},
		line = "//",
		open = "/*",
		close = "*/",
		keywords = "abstract actual annotation as break by catch class companion const constructor continue crossinline data do else enum expect external false final finally for fun if import in infix init inline inner interface internal is lateinit noinline null object open operator out override package private protected public reified return sealed super suspend tailrec this throw true try typealias val var vararg when where while",
	},
	{
		label = "Zig",
		exts = {".zig"},
		line = "//",
		keywords = "align allowzero and anyframe anytype asm async await bool break callconv catch comptime const continue defer else enum errdefer error export extern f16 f32 f64 false fn for i128 i16 i32 i64 i8 if inline isize noalias noinline noreturn nosuspend null opaque or orelse packed pub resume return struct suspend switch test threadlocal true try type u128 u16 u32 u64 u8 undefined union unreachable usize var void volatile while",
	},
	{
		label = "GLSL",
		exts = {".glsl"},
		line = "//",
		open = "/*",
		close = "*/",
		keywords = "attribute bool break buffer bvec2 bvec3 bvec4 case centroid const continue coherent default discard do double else false flat float for highp if image2D in inout int invariant ivec2 ivec3 ivec4 layout lowp mat2 mat3 mat4 mediump out precision readonly return sampler2D sampler3D samplerCube shared smooth struct switch true uint uniform uvec2 uvec3 uvec4 varying vec2 vec3 vec4 void volatile while writeonly",
	},
	{
		label = "PHP",
		exts = {".php"},
		line = "//",
		open = "/*",
		close = "*/",
		keywords = "abstract and array as bool break callable case catch class clone const continue declare default do echo else elseif empty enddeclare endfor endforeach endif endswitch endwhile enum extends false final finally float fn for foreach function global goto if implements include include_once instanceof insteadof int interface isset list match mixed namespace new null or print private protected public readonly require require_once return self static string switch throw trait true try unset use var void while xor yield",
	},
	{
		label = "Scala",
		exts = {".scala"},
		line = "//",
		open = "/*",
		close = "*/",
		keywords = "abstract case catch class def derives do else enum export extends extension false final finally for forSome given if implicit import inline lazy match new null object opaque override package private protected return sealed super then this throw trait transparent true try type using val var while with yield",
	},
	{
		label = "Dart",
		exts = {".dart"},
		line = "//",
		open = "/*",
		close = "*/",
		keywords = "abstract as assert async await base bool break case catch class const continue covariant default deferred do double dynamic else enum export extends extension external factory false final finally for get hide if implements import in int interface is late library mixin new null num on operator part required rethrow return sealed set show static super switch sync this throw true try typedef var void when while with yield",
	},
	{
		label = "Python",
		exts = {".py", ".pyw"},
		line = "#",
		open = `"""`,
		close = `"""`,
		keywords = "False None True and as assert async await break case class continue def del elif else except finally for from global if import in is lambda match nonlocal not or pass raise return self try while with yield",
	},
	{
		label = N_("Shell"),
		exts = {".sh", ".bash", ".zsh", ".fish", ".nu"},
		line = "#",
		keywords = "alias and begin break builtin case command continue coproc declare def do done elif else end esac eval exec exit export false fi for function if in let local mut not or read readonly return select set shift source switch then time trap true typeset unset until while",
	},
	{
		label = N_("Config"),
		exts = {".toml", ".ini", ".conf", ".cfg", ".yaml", ".yml"},
		line = "#",
		keywords = "false inf nan no null off on true yes",
		fold_case = true,
	},
	{
		label = "Ruby",
		exts = {".rb"},
		line = "#",
		open = "=begin",
		close = "=end",
		keywords = "BEGIN END alias and begin break case class def do else elsif end ensure extend false for if in include loop module next nil not or private protected public raise redo require require_relative rescue retry return self super then true undef unless until when while yield",
	},
	{
		label = "Lua",
		exts = {".lua"},
		line = "--",
		open = "--[[",
		close = "]]",
		keywords = "and break do else elseif end false for function goto if in local nil not or repeat return then true until while",
	},
	{
		label = "SQL",
		exts = {".sql"},
		line = "--",
		open = "/*",
		close = "*/",
		keywords = "add all alter and as asc begin between bigint blob boolean by cascade case check column commit constraint create cross database date default delete desc distinct drop else end except exists false foreign from full function group having if in index inner insert int integer intersect into is join key left like limit not null numeric offset on or order outer over partition primary real recursive references replace returning right rollback select set table text then timestamp transaction trigger true union unique update using values varchar view when where window with",
		fold_case = true,
	},
	{
		label = "Lisp",
		exts = {".el", ".lisp", ".clj", ".scm"},
		line = ";",
		keywords = "and begin case catch cond declare def defclass defgeneric define defmacro defmethod defn defparameter defstruct defun defvar delay do dolist dotimes else flet fn if in interactive labels lambda let letrec loop macrolet nil not ns or progn quote recur require return setf setq t throw try unless unquote when while",
	},
}

// Line-oriented previews. Only Markdown uses the block renderer.
is_code_name :: proc(lower: string) -> bool {
	return code_lang_for(lower) != nil
}

@(private = "file")
code_lang_for :: proc(lower: string) -> ^Code_Lang {
	for &lang in CODE_LANGS {
		for ext in lang.exts {
			if strings.has_suffix(lower, ext) {
				return &lang
			}
		}
	}
	return nil
}

// Tokenize once at open. The source is copied, so callers keep
// ownership of the bytes they passed in.
code_view_make :: proc(name: string, text: string) -> ^Code_View {
	lower := strings.to_lower(name, context.temp_allocator)
	lang := code_lang_for(lower)
	if lang == nil {
		return nil
	}

	view := new(Code_View)
	// The mono faces have no tab glyph (it draws as tofu), so tabs
	// become spaces up front; runs then borrow from the expanded copy.
	expanded, allocated := strings.replace_all(text, "\t", "    ")
	view^ = {
		src  = allocated ? expanded : strings.clone(text),
		lang = lang.label,
	}

	lines := make([dynamic]Code_Line)
	rest := view.src
	in_block := false
	for line in strings.split_lines_iterator(&rest) {
		append(&lines, Code_Line{text = line, runs = code_runs(line, lang, &in_block)})
		if len(lines) >= CODE_MAX_LINES {
			break
		}
	}
	view.lines = lines[:]
	view.total = len(lines) + strings.count(rest, "\n")
	if len(rest) > 0 && !strings.has_suffix(rest, "\n") {view.total += 1}
	return view
}

// One line to colored runs. `in_block` carries block-comment state
// across lines, which is why lines are tokenized in file order.
@(private = "file")
code_runs :: proc(line: string, lang: ^Code_Lang, in_block: ^bool) -> []Code_Run {
	runs := make([dynamic]Code_Run)
	if lang.line == "" {
		append(&runs, Code_Run{line, .Plain})
		return runs[:]
	}
	i := 0
	plain_start := 0

	flush :: proc(runs: ^[dynamic]Code_Run, line: string, from, to: int) {
		if to > from {
			append(runs, Code_Run{line[from:to], .Plain})
		}
	}
	emit :: proc(runs: ^[dynamic]Code_Run, text: string, kind: Code_Kind) {
		if len(text) > 0 {
			append(runs, Code_Run{text, kind})
		}
	}

	for i < len(line) {
		if in_block^ {
			// Inside a block comment: everything up to the closer.
			if end := strings.index(line[i:], lang.close); end >= 0 {
				emit(&runs, line[i:i + end + len(lang.close)], .Comment)
				i += end + len(lang.close)
				in_block^ = false
				plain_start = i
				continue
			}
			emit(&runs, line[i:], .Comment)
			return runs[:]
		}

		rest := line[i:]
		switch {
		case len(lang.open) > 0 && strings.has_prefix(rest, lang.open):
			flush(&runs, line, plain_start, i)
			length := len(rest)
			end := strings.index(rest[len(lang.open):], lang.close)
			in_block^ = end < 0
			if end >= 0 {length = len(lang.open) + end + len(lang.close)}
			emit(&runs, rest[:length], .Comment)
			i += length
			plain_start = i

		case len(lang.line) > 0 && strings.has_prefix(rest, lang.line):
			flush(&runs, line, plain_start, i)
			emit(&runs, rest, .Comment)
			return runs[:]

		case rest[0] == '"' || rest[0] == '\'' || rest[0] == '`':
			flush(&runs, line, plain_start, i)
			length := string_len(rest)
			emit(&runs, rest[:length], .Str)
			i += length
			plain_start = i

		case is_digit(rest[0]) && (i == 0 || !is_word(line[i - 1])):
			flush(&runs, line, plain_start, i)
			length := 0
			for length < len(rest) && (is_word(rest[length]) || rest[length] == '.') {
				length += 1
			}
			emit(&runs, rest[:length], .Number)
			i += length
			plain_start = i

		case is_word(rest[0]) && (i == 0 || !is_word(line[i - 1])):
			length := 0
			for length < len(rest) && is_word(rest[length]) {
				length += 1
			}
			word := rest[:length]
			if is_keyword(word, lang) {
				flush(&runs, line, plain_start, i)
				emit(&runs, word, .Keyword)
				plain_start = i + length
			}
			i += length

		case:
			i += 1
		}
	}

	flush(&runs, line, plain_start, len(line))
	return runs[:]
}

// Length of the quoted literal starting at text[0], including both
// quotes; an unterminated literal runs to the end of the line.
@(private = "file")
string_len :: proc(text: string) -> int {
	quote := text[0]
	i := 1
	for i < len(text) {
		if text[i] == '\\' {
			i += 2
			continue
		}
		if text[i] == quote {
			return i + 1
		}
		i += 1
	}
	return len(text)
}

@(private = "file")
is_word :: proc(c: u8) -> bool {
	return c == '_' || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || is_digit(c)
}

@(private = "file")
is_digit :: proc(c: u8) -> bool {
	return c >= '0' && c <= '9'
}

@(private = "file")
is_keyword :: proc(word: string, lang: ^Code_Lang) -> bool {
	rest := lang.keywords
	for keyword in strings.split_by_byte_iterator(&rest, ' ') {
		if len(word) != len(keyword) {continue}
		if word == keyword || lang.fold_case && strings.equal_fold(word, keyword) {return true}
	}
	return false
}

code_view_free :: proc(view: ^Code_View) {
	for line in view.lines {
		delete(line.runs)
	}
	delete(view.rows)
	delete(view.lines)
	delete(view.src)
	free(view)
}

// Reuse the attachment tokenizer without retaining another copy of the source.
@(private)
md_code_kinds :: proc(info, text: string) -> string {
	name := strings.to_lower(strings.trim_space(info), context.temp_allocator)
	if end := strings.index_any(name, " \t"); end >= 0 {name = name[:end]}
	for alias in ([][2]string{{"python", "py"}, {"javascript", "js"}, {"typescript", "ts"}, {"rust", "rs"}, {"shell", "sh"}, {"bash", "sh"}, {"json", "js"}, {"c++", "cpp"}}) {
		if name == alias[0] {name = alias[1]; break}
	}
	lang := code_lang_for(fmt.tprintf(".%s", name))
	if lang == nil {return ""}
	kinds := make([]u8, len(text))
	in_block := false
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		runs := code_runs(line, lang, &in_block)
		for run in runs {
			start := int(uintptr(raw_data(run.text)) - uintptr(raw_data(text)))
			for &kind in kinds[start:start + len(run.text)] {kind = u8(run.kind)}
		}
		delete(runs)
	}
	return string(kinds)
}

@(private)
md_code_text :: proc(text, kinds: string, size: u16, fonts: string = "") {
	for at := 0; at < len(text); {
		kind := len(kinds) > 0 ? Code_Kind(kinds[at]) : Code_Kind.Plain
		end := at + 1
		for end < len(text) &&
		    (len(kinds) == 0 || kinds[end] == kinds[at]) &&
		    (len(fonts) == 0 || fonts[end] == fonts[at]) {end += 1}
		nendo.text(
			text[at:end],
			{
				font = FONT_MONO,
				size = size,
				color = code_color(kind),
				wrap = .None,
				user_data = rawptr(
					uintptr(len(fonts) > 0 ? fonts[at] & (TEXT_ADDED | TEXT_REMOVED) : 0),
				),
			},
		)
		at = end
	}
}

// ── Render ──────────────────────────────────────────────────────────

@(private = "file")
code_color :: proc(kind: Code_Kind) -> nendo.Color {
	switch kind {
	case .Comment:
		return TEXT_LO
	case .Str:
		return ACCENT_DIM
	case .Number:
		return TEXT_DIM
	case .Keyword:
		return ACCENT
	case .Plain:
		return TEXT
	}
	return TEXT
}

@(private)
mono_plan :: proc(width: f32, limit: int) -> Mono_Plan {
	return {width, UI_SCALE, rl.TextScale, text_metrics_revision, limit}
}

@(private)
mono_break :: proc(text: string, at: int, width, cell: f32, size: u16, words: bool) -> int {
	if cell > 0 {
		limit := min(len(text), at + max(1, int(width / cell + 0.001)))
		fit := at
		for fit < limit && text[fit] >= ' ' && text[fit] < 0x7F {fit += 1}
		if fit == limit && (fit == len(text) || text[fit] < 0x80) {
			if !words || fit == len(text) || text[fit] == ' ' {return fit}
			cut := fit
			for cut > at && text[cut - 1] != ' ' {cut -= 1}
			for cut > at && text[cut - 1] == ' ' {cut -= 1}
			return cut > at ? cut : fit
		}
	}
	if words {
		return wrap_break(text, at, len(text), width, size, .Plain, plain_font = FONT_MONO)
	}
	return rune_fit(text, at, len(text), width, size, .Plain, plain_font = FONT_MONO)
}

@(private = "file")
code_plan_rows :: proc(view: ^Code_View, limit: int, width: f32) {
	plan := mono_plan(width, limit)
	if view.plan == plan {return}
	view.plan = plan
	clear(&view.rows)
	cell := rl.MeasureTextLine(FONT_MONO, CODE_FONT_SIZE, "0", 0).x
	room := max(f32(1), width - 5 * cell)
	for line, i in view.lines[:min(len(view.lines), limit)] {
		at, run, run_start := 0, 0, 0
		for {
			cut := mono_break(line.text, at, room, cell, CODE_FONT_SIZE, true)
			for run < len(line.runs) && run_start + len(line.runs[run].text) <= at {
				run_start += len(line.runs[run].text)
				run += 1
			}
			append(&view.rows, Code_Row{i32(i), i32(run), i32(at - run_start), i32(cut - at)})
			at = cut
			if at < len(line.text) && line.text[at] == ' ' {at += 1}
			if at == len(line.text) {break}
		}
	}
}

// Numbered monospace lines; continuation rows leave the gutter blank.
code_lines :: proc(view: ^Code_View, id: nendo.Id, limit: int, width: f32, gap: u16) {
	code_plan_rows(view, limit, width)
	hidden := view.total - min(len(view.lines), limit)
	count := len(view.rows) + (hidden > 0 ? 1 : 0)
	row_height := f32(CODE_FONT_SIZE) * rl.TextScale
	window := nendo.virtual_rows(id, count, row_height, gap)
	for i in window.first ..< window.end {
		if nendo.box(nendo.id_local("CodeRow", u32(i)))(
		{width = nendo.grow(), height = nendo.fixed(row_height)},
		) {
			if i == len(view.rows) {
				nendo.text(
					fmt.tprintf(tr("and %d more lines"), hidden),
					{font = FONT_BODY, size = CODE_FONT_SIZE, color = TEXT_DIM, wrap = .None},
				)
				continue
			}
			row := view.rows[i]
			nendo.text(
				row.run == 0 && row.skip == 0 ? fmt.tprintf("%4d ", row.line + 1) : "     ",
				{font = FONT_MONO, size = CODE_FONT_SIZE, color = TEXT_LO, wrap = .None},
			)
			skip, left := int(row.skip), int(row.length)
			for run in view.lines[row.line].runs[row.run:] {
				if left <= 0 {break}
				part := run.text[skip:min(len(run.text), skip + left)]
				nendo.text(
					part,
					{
						font = FONT_MONO,
						size = CODE_FONT_SIZE,
						color = code_color(run.kind),
						wrap = .None,
					},
				)
				left -= len(part)
				skip = 0
			}
		}
	}
}
