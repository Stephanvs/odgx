package text

// SF covers Latin, Greek, and Cyrillic; the rest cover symbols, Chinese,
// Japanese, Korean, and Indic scripts. Apple Color Emoji has bitmaps only, so
// it is not listed.
@(private = "file", rodata)
FALLBACK_PATHS := [?]string {
	"/System/Library/Fonts/SFNS.ttf",
	"/System/Library/Fonts/Apple Symbols.ttf",
	"/System/Library/Fonts/PingFang.ttc",
	"/System/Library/Fonts/Hiragino Sans GB.ttc",
	"/System/Library/Fonts/AppleSDGothicNeo.ttc",
	"/System/Library/Fonts/Kohinoor.ttc",
}

// The system faces that back up the embedded ones, in fallback order.
@(private)
system_fallback_paths :: proc() -> []string {
	return FALLBACK_PATHS[:]
}
