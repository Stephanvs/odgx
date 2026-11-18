package text

// Segoe UI covers Latin, Greek, Cyrillic, Arabic, and Hebrew; the rest cover
// symbols, Chinese, Japanese, Korean, Indic scripts, and emoji outlines.
@(private = "file", rodata)
FALLBACK_PATHS := [?]string {
	`C:\Windows\Fonts\segoeui.ttf`,
	`C:\Windows\Fonts\seguisym.ttf`,
	`C:\Windows\Fonts\msyh.ttc`,
	`C:\Windows\Fonts\YuGothR.ttc`,
	`C:\Windows\Fonts\malgun.ttf`,
	`C:\Windows\Fonts\Nirmala.ttc`,
	`C:\Windows\Fonts\seguiemj.ttf`,
}

// The system faces that back up the embedded ones, in fallback order.
@(private)
system_fallback_paths :: proc() -> []string {
	return FALLBACK_PATHS[:]
}
