package main

import "core:strings"

@(private)
youtube_id :: proc(url: string) -> string {
	scheme, sep, rest := strings.partition(url, "://")
	if sep == "" || (scheme != "https" && scheme != "http") {return ""}
	host, slash, tail := strings.partition(rest, "/")
	if slash == "" {return ""}
	tail, _, _ = strings.partition(tail, "#")
	path, _, query := strings.partition(tail, "?")

	video: string
	switch host {
	case "youtu.be", "www.youtu.be":
		video = path
	case "youtube.com", "www.youtube.com", "m.youtube.com":
		if path == "watch" {
			for part in strings.split_iterator(&query, "&") {
				if strings.has_prefix(part, "v=") {video = part[2:]; break}
			}
		} else {
			kind, _, id := strings.partition(path, "/")
			if kind == "shorts" || kind == "live" || kind == "embed" {video = id}
		}
	case "youtube-nocookie.com", "www.youtube-nocookie.com":
		kind, _, id := strings.partition(path, "/")
		if kind == "embed" {video = id}
	}
	if len(video) != 11 {return ""}
	for c in transmute([]u8)video {
		switch c {
		case 'A' ..= 'Z', 'a' ..= 'z', '0' ..= '9', '-', '_':
		case:
			return ""
		}
	}
	return video
}
