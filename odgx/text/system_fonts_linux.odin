package text

// Paths differ between distributions, so this lists the Debian and Fedora
// locations of DejaVu and Noto. Whatever is absent lands in Font_Set.missing.
@(private = "file", rodata)
FALLBACK_PATHS := [?]string {
	"/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
	"/usr/share/fonts/dejavu-sans-fonts/DejaVuSans.ttf",
	"/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc",
	"/usr/share/fonts/google-noto-cjk/NotoSansCJK-Regular.ttc",
	"/usr/share/fonts/truetype/noto/NotoSansSymbols2-Regular.ttf",
	"/usr/share/fonts/google-noto/NotoSansSymbols2-Regular.ttf",
}

// The system faces that back up the embedded ones, in fallback order.
@(private)
system_fallback_paths :: proc() -> []string {
	return FALLBACK_PATHS[:]
}
