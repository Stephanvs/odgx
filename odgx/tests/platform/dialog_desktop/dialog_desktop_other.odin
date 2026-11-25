#+build !windows
package dialog_desktop

import "core:fmt"
import "core:os"

main :: proc() {
	fmt.eprintln("dialog_desktop: the file dialog it checks is the Windows one")
	os.exit(2)
}
