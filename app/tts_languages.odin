package main

import "core:unicode/utf8"

// Native language names and spoken previews intentionally keep their language.
@(private)
TTS_LANGUAGES := [?]struct {
	code, label, preview: string,
} {
	{"en", "English", "Hello. This is how your messages will sound."},
	{"ja", "日本語", "こんにちは。メッセージをこの声で読み上げます。"},
	{"it", "Italiano", "Ciao. Questa è la voce che leggerà i tuoi messaggi."},
	{"de", "Deutsch", "Hallo. So werden deine Nachrichten klingen."},
	{"fr", "Français", "Bonjour. Voici la voix qui lira vos messages."},
	{"es", "Español", "Hola. Así sonarán tus mensajes."},
	{"pt", "Português", "Olá. Esta é a voz que vai ler suas mensagens."},
	{"ko", "한국어", "안녕하세요. 이 목소리로 메시지를 읽어 드립니다."},
	{
		"ar",
		"العربية",
		"مرحباً. هذا هو الصوت الذي سيقرأ رسائلك.",
	},
	{
		"bg",
		"Български",
		"Здравей. Така ще звучат твоите съобщения.",
	},
	{"cs", "Čeština", "Ahoj. Takto budou znít tvoje zprávy."},
	{"da", "Dansk", "Hej. Sådan vil dine beskeder lyde."},
	{
		"el",
		"Ελληνικά",
		"Γεια σου. Έτσι θα ακούγονται τα μηνύματά σου.",
	},
	{"et", "Eesti", "Tere. Nii kõlavad sinu sõnumid."},
	{"fi", "Suomi", "Hei. Tältä viestisi kuulostavat."},
	{
		"hi",
		"हिन्दी",
		"नमस्ते। आपके संदेश इस आवाज़ में सुनाई देंगे।",
	},
	{"hr", "Hrvatski", "Bok. Ovako će zvučati tvoje poruke."},
	{"hu", "Magyar", "Szia. Így fognak hangzani az üzeneteid."},
	{"id", "Bahasa Indonesia", "Halo. Seperti inilah suara pesanmu."},
	{"lt", "Lietuvių", "Sveiki. Taip skambės jūsų žinutės."},
	{"lv", "Latviešu", "Sveiki. Tā skanēs tavas ziņas."},
	{"nl", "Nederlands", "Hallo. Zo zullen je berichten klinken."},
	{"pl", "Polski", "Cześć. Tak będą brzmiały twoje wiadomości."},
	{"ro", "Română", "Bună. Așa vor suna mesajele tale."},
	{
		"ru",
		"Русский",
		"Привет. Так будут звучать твои сообщения.",
	},
	{"sk", "Slovenčina", "Ahoj. Takto budú znieť tvoje správy."},
	{"sl", "Slovenščina", "Živijo. Tako bodo zvenela tvoja sporočila."},
	{"sv", "Svenska", "Hej. Så här kommer dina meddelanden att låta."},
	{"tr", "Türkçe", "Merhaba. Mesajların bu sesle okunacak."},
	{
		"uk",
		"Українська",
		"Привіт. Так звучатимуть твої повідомлення.",
	},
	{"vi", "Tiếng Việt", "Xin chào. Đây là giọng đọc tin nhắn của bạn."},
}

@(private = "file")
Tts_Script :: enum {
	None,
	Latin,
	Cyrillic,
	Greek,
	Han,
	Hangul,
	Arabic,
	Devanagari,
}

@(private = "file")
tts_rune_script :: proc(r: rune) -> Tts_Script {
	switch r {
	case 'A' ..= 'Z', 'a' ..= 'z', '\u00c0' ..= '\u024f', '\u1e00' ..= '\u1eff':
		return .Latin
	case '\u0400' ..= '\u052f':
		return .Cyrillic
	case '\u0370' ..= '\u03ff', '\u1f00' ..= '\u1fff':
		return .Greek
	case '\u3400' ..= '\u4dbf', '\u4e00' ..= '\u9fff':
		return .Han
	case '\u1100' ..= '\u11ff', '\u3130' ..= '\u318f', '\uac00' ..= '\ud7a3':
		return .Hangul
	case '\u0600' ..= '\u06ff', '\u0750' ..= '\u077f':
		return .Arabic
	case '\u0900' ..= '\u097f':
		return .Devanagari
	}
	return .None
}

@(private = "file")
tts_language_index :: proc(code: string) -> int {
	for language, i in TTS_LANGUAGES {
		if language.code == code ||
		   (len(code) > 2 && code[:2] == language.code && (code[2] == '-' || code[2] == '_')) {
			return i
		}
	}
	return 0
}

@(private = "file")
tts_label_script :: proc(language: int) -> Tts_Script {
	first, _ := utf8.decode_rune_in_string(TTS_LANGUAGES[language].label)
	return tts_rune_script(first)
}

@(private)
tts_language :: proc(ui: ^Ui_State, text: string) -> (language: int, certain: bool) #optional_ok {
	counts: [Tts_Script]int
	cyrillic_hint := ""
	for i := 0; i < len(text); {
		if end, _, is_url := url_at(text, i); is_url {i = end; continue}
		r, size := utf8.decode_rune_in_string(text[i:])
		i += size
		switch r {
		case '\u3040' ..= '\u30ff', '\uff66' ..= '\uff9f':
			return tts_language_index("ja"), true
		case 'і', 'І', 'ї', 'Ї', 'є', 'Є', 'ґ', 'Ґ':
			cyrillic_hint = "uk"
		case 'ы', 'Ы', 'э', 'Э', 'ё', 'Ё':
			if cyrillic_hint == "" {cyrillic_hint = "ru"}
		}
		counts[tts_rune_script(r)] += 1
	}
	counts[.None] = 0
	script := Tts_Script.None
	for count, candidate in counts {
		if count > counts[script] {script = candidate}
	}
	language = tts_language_index(ui.prefs.locale)
	switch script {
	case .None:
		return language, true
	case .Latin:
		if tts_label_script(language) != .Latin {language = tts_language_index("en")}
		return language, false
	case .Cyrillic:
		if cyrillic_hint != "" {
			language = tts_language_index(cyrillic_hint)
		} else if tts_label_script(language) != .Cyrillic {
			language = tts_language_index("ru")
		}
		return language, false
	case .Greek, .Han, .Hangul, .Arabic, .Devanagari:
		for _, i in TTS_LANGUAGES {
			if tts_label_script(i) == script {return i, true}
		}
	}
	return language, true
}
