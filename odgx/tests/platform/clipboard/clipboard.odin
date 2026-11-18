// A manual check of platform.clipboard_read and clipboard_write. Automated
// tests never touch the clipboard, because it holds the owner's data.
//
// Run from trellis/:
//   odin run tests/platform/clipboard -collection:trellis=. -out:build/clipboard.exe
//       prints the text on the clipboard; changes nothing
//   odin run tests/platform/clipboard -collection:trellis=. -out:build/clipboard.exe -- write
//       replaces the clipboard with two lines, reads them back, and says whether
//       they came back unchanged
package clipboard

import "core:fmt"
import "core:os"
import "trellis:platform"

SAMPLE :: "Trellis clipboard check\nsecond line: é 😀"

main :: proc() {
	p: platform.Platform
	if err := platform.init(&p, {app_name = "clipboard"}); err != .None {
		fmt.eprintln("platform.init:", err)
		os.exit(1)
	}
	defer platform.destroy(&p)

	if len(os.args) > 1 && os.args[1] == "write" {
		platform.clipboard_write(&p, SAMPLE)
		back, ok := platform.clipboard_read(&p)
		fmt.printfln("wrote %q\nread  %q (ok = %v)", SAMPLE, back, ok)
		fmt.println("match" if ok && back == SAMPLE else "MISMATCH")
		fmt.println("Paste into Notepad now: it shows two lines.")
		return
	}
	text, ok := platform.clipboard_read(&p)
	fmt.printfln("ok = %v, %d bytes: %q", ok, len(text), text)
}
