// Package gallery_test exercises the build procedure used by the native example.
package gallery_test

import "core:testing"
import "odgx:uitest"
import gallery "../gallery"

@(test)
apply_changes_the_print_proof_and_disables_until_the_next_edit :: proc(t: ^testing.T) {
	settings := gallery.theme()
	h: uitest.Harness
	uitest.init(&h, {size = {920, 620}, theme = &settings})
	defer uitest.destroy(&h)
	state: gallery.State
	gallery.init(&state)
	uitest.run(&h, &state, gallery.build)
	field, found := uitest.find(&h, {role = .Text_Field, name = "Specimen title"})
	if !testing.expect(t, found) {return}
	button, present := uitest.find(&h, {role = .Button, name = "Apply title"})
	if !testing.expect(t, present) {return}
	testing.expect(t, button.disabled)
	uitest.click(&h, field)
	uitest.key(&h, "mod-a")
	uitest.type_text(&h, "Night garden")
	uitest.run(&h, &state, gallery.build)
	_, previous := uitest.find(&h, {role = .Label, name = "Fern & Field"})
	testing.expect(t, previous)
	button, _ = uitest.find(&h, {role = .Button, name = "Apply title"})
	testing.expect(t, !button.disabled)
	uitest.click(&h, button)
	uitest.run(&h, &state, gallery.build)
	// One copy is inside the editor, the other is on the proof.
	testing.expect_value(t, len(uitest.find_all(&h, {role = .Label, name = "Night garden"})), 2)
	applied, _ := uitest.find(&h, {role = .Button, name = "Apply title"})
	testing.expect(t, applied.disabled)
	testing.expect_value(t, applied.id, button.id)
}
