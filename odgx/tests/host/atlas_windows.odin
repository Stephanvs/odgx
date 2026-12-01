package host_test

import "core:sync"
import "core:testing"
import "odgx:host"
import "odgx:text"
import "odgx:ui"

ATLAS_TITLE :: "odgx host atlas test"

Atlas_App :: struct {
	picture: text.Picture,
}

// The picture at its own size or larger at any scale, so it draws level 0.
build_atlas :: proc(cx: ^ui.Context, app: ^Atlas_App) {
	ui.picture(cx, app.picture, {w = ui.px(510), h = ui.px(510)}, .Fill)
}

// A host made with three Color pages of 512 gives the text system and the GPU
// device that shape. A picture of 510 texels, which a page of that size holds
// with its padding, is drawn by the window: afterwards it is resident at the
// corner of a page of 512.
@(test)
the_text_system_and_the_device_take_the_atlas_shape_of_the_host :: proc(t: ^testing.T) {
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	if !script_env(t, "atlas", "wait 100\nquit\n") {return}
	defer script_env_clear()

	h: host.Host
	init_err := host.init(&h, {app_name = "host test", color_atlas_pages = 3, color_atlas_page_size = 512})
	if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {return}
	defer host.destroy(&h)
	testing.expect_value(t, h.text_system.desc.color_pages_max, 3)
	testing.expect_value(t, h.text_system.desc.color_page_size, i32(512))

	rgba := make([]u8, 510 * 510 * 4)
	defer delete(rgba)
	pixels, pixels_err := text.picture_pixels_from_rgba8(rgba, {510, 510})
	testing.expect_value(t, pixels_err, text.Picture_Error.None)
	app: Atlas_App
	create_err: text.Picture_Error
	app.picture, create_err = text.picture_create(&h.text_system, &pixels)
	testing.expect_value(t, create_err, text.Picture_Error.None)

	_, open_err := host.open_window(&h, {title = ATLAS_TITLE, size = {240, 240}}, &app, build_atlas)
	if !testing.expectf(t, open_err == nil, "host.open_window: %v", open_err) {return}
	run_err := host.run(&h)
	testing.expectf(t, run_err == nil, "host.run: %v", run_err)
	if !testing.expect(t, h.device != nil, "the window had a device") {return}
	testing.expect_value(t, h.device.desc.color_pages, 3)
	testing.expect_value(t, h.device.desc.color_page_size, i32(512))
	sprite, status := text.picture_sprite(&h.text_system, app.picture, {target = {510, 510}})
	testing.expect_value(t, status, text.Glyph_Status.Ready)
	testing.expect_value(t, sprite.page, 0)
	testing.expect_value(t, sprite.uv * 512, [4]f32{1, 1, 511, 511})
}
