// Package fixtures configures test windows with the examples' palette.
package fixtures

import example_style "odgx:examples"
import "odgx:uitest"

// init uses the example palette unless the test supplies its own theme.
init :: proc(h: ^uitest.Harness, desc := uitest.Desc{}) {
	uitest.init(h, desc)
	if desc.theme == nil {h.theme = example_style.one_dark()}
}
