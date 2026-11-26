// Run from odgx/:  odin test examples/hello_test -collection:odgx=. -out:build/test-hello_test.exe
//
// Drives the build procedure of hello.odin with synthetic input: no window, no
// GPU, no OS. It is the same `build` the host calls, so a click here counts the
// way a click on the real window does.
package hello_test

import "core:fmt"
import "core:image"
import "core:image/png"
import "core:os"
import "core:strings"
import "core:testing"
import "odgx:gpu"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"
import hello "../hello"

// The size hello opens its window at.
SIZE :: ui.Logical{420, 260}

CAPTURE_DIR :: "build/captures"

step :: proc(h: ^uitest.Harness, state: ^hello.Hello) -> ui.Frame_Result {
	return uitest.run(h, state, hello.build)
}

// Runs frames until no fade is moving and every glyph is drawn.
settle :: proc(h: ^uitest.Harness, state: ^hello.Hello) -> ui.Frame_Result {
	r := step(h, state)
	for i := 0; r.next.asap && i < 100; i += 1 {r = step(h, state)}
	return r
}

center :: proc(n: uitest.Node) -> ui.Logical {
	return (n.rect.min + n.rect.max) / 2
}

// The color of pixel (x, y) of an RGBA8 capture.
pixel_at :: proc(img: image.Image, x, y: int) -> [4]u8 {
	i := (y * img.width + x) * 4
	return {img.pixels[i], img.pixels[i + 1], img.pixels[i + 2], img.pixels[i + 3]}
}

@(test)
the_hello_outline_matches_the_checked_in_one :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = SIZE})
	defer uitest.destroy(&h)
	state: hello.Hello
	step(&h, &state)
	got := uitest.dump_tree(&h, context.temp_allocator)
	want, _ := strings.replace_all(#load("hello.txt", string), "\r\n", "\n", context.temp_allocator)
	if got != want {
		os.make_directory_all("build")
		path := "build/hello-outline.txt"
		_ = os.write_entire_file(path, transmute([]u8)got)
		testing.expectf(t, false, "the outline differs from examples/hello_test/hello.txt; this frame's is in %s", path)
	}
}

@(test)
a_click_on_the_button_counts_it_and_the_same_frame_shows_the_count :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = SIZE})
	defer uitest.destroy(&h)
	state: hello.Hello
	step(&h, &state)
	button, found := uitest.find(&h, {role = .Button})
	if !testing.expect(t, found) {return}
	testing.expect_value(t, button.text, "Clicked 0 times")

	uitest.click(&h, button)
	step(&h, &state)
	testing.expect_value(t, state.clicks, 1)
	button, _ = uitest.find(&h, {role = .Button})
	testing.expect_value(t, button.text, "Clicked 1 times")
	testing.expect_value(t, button.name, "Clicked 1 times")
}

// Writes build/captures/hello-idle.png, hello-hover.png, and hello-pressed.png
// at 100% for a person to look at.
@(test)
hello_renders_idle_hovered_and_pressed :: proc(t: ^testing.T) {
	os.make_directory_all(CAPTURE_DIR)
	h: uitest.Harness
	fixtures.init(&h, {size = SIZE})
	defer uitest.destroy(&h)
	state: hello.Hello

	// Also probes the window's background, the button's fill in its left
	// padding, and the heading's text color.
	capture :: proc(t: ^testing.T, h: ^uitest.Harness, r: ui.Frame_Result, name: string, fill: [4]u8) {
		testing.expectf(t, !r.next.asap, "%s: the frame settles", name)
		img, err := gpu.capture_list(uitest.last_draw(h), nil)
		if !testing.expect_value(t, err, gpu.Error.None) {return}
		defer delete(img.pixels)
		testing.expect_value(t, [2]int{img.width, img.height}, [2]int{420, 260})
		path := fmt.tprintf("%s/hello-%s.png", CAPTURE_DIR, name)
		testing.expectf(t, png.save_to_file(path, &img) == nil, "cannot write %s", path)

		testing.expectf(t, pixel_at(img, 5, 5) == {0x3b, 0x41, 0x4d, 0xff}, "%s: the background is %v", name, pixel_at(img, 5, 5))
		testing.expectf(t, pixel_at(img, 157, 146) == fill, "%s: the button's fill is %v, want %v", name, pixel_at(img, 157, 146), fill)
		heading, _ := uitest.find(h, {role = .Label, name = "Hello from Odgx"})
		text_pixels := 0
		for y in int(heading.rect.min.y) ..< int(heading.rect.max.y) {
			for x in int(heading.rect.min.x) ..< int(heading.rect.max.x) {
				if pixel_at(img, x, y) == {0xdc, 0xe0, 0xe5, 0xff} {text_pixels += 1}
			}
		}
		testing.expectf(t, text_pixels > 0, "%s: the heading has a pixel in the text color", name)
	}

	capture(t, &h, settle(&h, &state), "idle", {0x2e, 0x34, 0x3e, 0xff})
	button, _ := uitest.find(&h, {role = .Button})

	uitest.pointer_move(&h, center(button))
	r := settle(&h, &state)
	button, _ = uitest.find(&h, {role = .Button})
	testing.expect(t, button.hovered)
	capture(t, &h, r, "hover", {0x36, 0x3c, 0x46, 0xff})

	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = center(button)})
	capture(t, &h, settle(&h, &state), "pressed", {0x45, 0x4a, 0x56, 0xff})
	testing.expect_value(t, state.clicks, 0) // a press alone is no click

	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = center(button)})
	step(&h, &state)
	testing.expect_value(t, state.clicks, 1)
}
