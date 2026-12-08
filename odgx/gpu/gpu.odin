// Package gpu turns a draw.List into pixels. One backend per OS, chosen by
// build tags: Direct3D 11 on Windows, Metal on macOS, OpenGL 3.3 core on Linux.
// It knows nothing of windows beyond the Target the platform hands over, and
// nothing of the UI beyond draw.List and draw.Retained_Store. The interface is
// whole frames, not buffers and pipelines, so each backend hides its API
// entirely and the shell stays a few calls long.
//
// Shader contract. One hand-written file per backend, with the same structure
// and function names, kept small by a small primitive set (about 300 lines each):
//   vertex   instance = instances[instance_id] (structured buffer in D3D11 and Metal;
//            four per-instance vec4 attributes in GL). corner = vertex_id of a
//            4-vertex triangle strip. Rect, Shadow, Glyph, Glyph_Sdf, Image: the rect
//            through xforms[xform]; with Pixel_Snap, each edge rounded to the nearest
//            target pixel, a half to the even one (HLSL round); then grown, and
//            clamped to clips[clip] with uv adjusted, so clipping axis-aligned quads
//            costs no discard. Rect grows by its edge softness + 1 px for analytic
//            anti-aliasing, Shadow by 3 sigma + 1 px. Glyph, Glyph_Sdf, and Image keep
//            their exact rectangle and do not grow: their coverage is in the texture.
//            Line: an oriented quad around the segment, width + 1 px.
//   pixel    Rect      rounded-box distance (per-corner radii), border by an inner
//                      distance, Border_* flags choose sides. Each radius is clamped
//                      on its own to half the rectangle's shorter side, the rule of
//                      GPUI's Corners::clamp_radii_for_quad_size: a 24 px corner on a
//                      32 px square is drawn as 16 px, and its neighbors keep theirs
//            Shadow    Levien's closed-form blurred rounded box
//            Glyph     R8 coverage times tint alpha, with the DirectWrite-style
//                      contrast and gamma curve (as in Windows Terminal and Zed)
//            Glyph_Sdf smoothstep around the edge, width from fwidth: crisp at any scale.
//                      The field is 128 on the outline and changes by 128 every
//                      param.x texels (text.SDF_RANGE_TEXELS); fwidth(uv) turns
//                      that distance into target pixels, and the edge spans one pixel
//            Image     RGBA sample times tint
//            Line      capsule distance; discards outside clips[clip] (not axis-aligned)
//   output   premultiplied alpha; blend ONE, INV_SRC_ALPHA; target B8G8R8A8_UNORM with no
//            sRGB view, so blending happens in sRGB space, as in browsers and Zed, and
//            theme colors and translucent overlays look the way their hex values were picked
//   retained a Cmd_Retained draws from its layer's buffer in place of the frame's
//            instances, and the command's clip and xform replace each instance's own
//            indices (an instance's xform in a layer is 0, as retained_write asserts).
//            The vertex stage fades each instance by the command's opacity with the
//            rule of draw.fade, so the buffer is never rewritten for a fade
//   tables   clips and xforms in structured buffers (D3D11, Metal) or buffer textures
//            read with texelFetch (GL 3.3). Not a uniform block: GL 3.3 only guarantees
//            16 KiB per block, which 4,096 clip rectangles alone would overflow.
//   order    atlas uploads and retained-layer uploads are issued on the same command
//            stream as the draws, before them. D3D11 and GL order them implicitly; the
//            Metal backend writes them in place after the command buffer it committed
//            last has completed. So a draw already issued never sees pixels uploaded
//            after it, and no per-glyph GPU pin is needed.
//   atlases  two texture arrays: Mono (R8) and Color (RGBA8); Instance.page is the slice
//
// Files that implement this interface:
//   gpu.odin             this API and its contract checks
//   reference.odin       the shader contract above in plain Odin: draws a list on the CPU, as the
//                        one result every backend's capture is compared with
//   d3d11_windows.odin   device at feature level 11_0 (hardware, else WARP); DXGI flip-sequential
//                        swap chains with FRAME_LATENCY_WAITABLE_OBJECT and maximum latency 1;
//                        Present(1, 0); atlas arrays; dynamic instance and table buffers
//                        (WRITE_DISCARD); one buffer per retained layer; a failed call turned
//                        into an Error or a Status by the rules on those types; offscreen
//                        render targets; capture reads the presented buffer of a swap chain
//   dcomp_windows.odin   DirectComposition bindings (IDCompositionDevice, Target, Visual), for
//                        the composition swap chains of d3d11_windows.odin: premultiplied alpha,
//                        and a stretch of the last frame during a resize, so no edge goes stale
//   shaders/ui.hlsl      compiled offline into shaders/ui_vs.dxbc and ui_ps.dxbc and embedded
//                        with #load: no compiler runs at startup
//   metal_darwin.odin    MTLDevice and queue, CAMetalLayer drawables, shared-storage buffers
//   shaders/ui.metal     compiled into ui.metallib on macOS builds and embedded
//   gl_linux.odin        OpenGL 3.3 core through the platform's function pointers
//   shaders/ui.glsl      GLSL 330, compiled by the driver at startup (drivers cache it)
package gpu

import "core:image"
import "core:sync"
import "core:thread"
import "core:time"
import "odgx:draw"

Adapter :: enum u8 {
	Hardware,
	Software, // WARP on Windows, llvmpipe on Linux: deterministic captures for tests and CI
}

Device_Desc :: struct {
	adapter:         Adapter,
	debug:           bool, // the API's validation layer
	mono_page_size:  i32, // must match text.System_Desc; 0 = 2048
	mono_pages:      int, // 0 = 8
	color_page_size: i32, // 0 = 1024
	color_pages:     int, // 0 = 2
	max_instances:   int, // per frame, across windows; 0 = 262_144; at most MAX_INSTANCES
}

// The largest Device_Desc.max_instances: as many instances as fit in 128 MiB,
// which is 2,097,152 of 64 bytes. 128 MiB is the largest buffer Direct3D 11
// guarantees on every device (D3D11_REQ_RESOURCE_SIZE_IN_MEGABYTES_EXPRESSION_A_TERM).
MAX_INSTANCES :: 128 * 1024 * 1024 / size_of(draw.Instance)

// The device and everything created on it. Shared by every window of a host.
Device :: struct {
	desc:       Device_Desc,
	surfaces:   [MAX_SURFACES]Surface_State,
	layers:     [draw.RETAINED_MAX_LAYERS]Layer_State,
	adapter:    Adapter, // what the device runs on: desc.adapter, or Software where Hardware fell back to it
	created_in: [Device_Step]time.Duration, // what device_create spent on each step, for startup traces
	backend:    rawptr, // the OS file's state: ID3D11Device and context; MTLDevice; GL function table
}

// The steps of device_create, in the order it takes them.
Device_Step :: enum u8 {
	Device, // the API's device and context
	Pipeline, // shaders, blend, rasterizer, and sampler state
	Buffers, // the per-frame instance and table buffers
	Atlases, // the atlas texture arrays
}

MAX_SURFACES :: 8

Surface :: distinct u32 // 0 = invalid

Surface_State :: struct {
	alive:        bool,
	target:       Target,
	size_px:      [2]i32,
	presentation: Presentation,
	rendered:     bool, // render drew a frame at size_px: capture has one to read
	backend:      rawptr, // swap chain, CAMetalLayer, GL drawable
}

// How a surface reaches the screen.
Presentation :: enum u8 {
	Offscreen, // a texture that only capture reads
	Window, // a swap chain bound to the window: a resize shows what the compositor fills in until the next frame
	// A swap chain that the compositor shows through a visual of its own
	// (DirectComposition on Windows). After a resize the last frame is
	// stretched to the new size until the next frame arrives.
	Composition,
}

// The GPU side of one retained layer: a cache of the store's CPU copy.
Layer_State :: struct {
	generation: u16, // the store generation this buffer was made for
	capacity:   int,
	backend:    rawptr, // ID3D11Buffer, MTLBuffer, GL buffer name
}

Hwnd_Target :: struct {
	hwnd: rawptr,
}

Metal_Layer_Target :: struct {
	layer: rawptr, // CAMetalLayer owned by the platform's view
}

// SDL owns the context; the backend draws through these. A procedure of the
// backend makes the context current and releases it before it returns.
Gl_Target :: struct {
	window:           rawptr,
	get_proc_address: proc "c" (name: cstring) -> rawptr,
	make_current:     proc "c" (window: rawptr) -> bool, // nil: the platform's own drawable
	release:          proc "c" (), // leaves no context current on this thread
	swap:             proc "c" (window: rawptr) -> bool, // false: the present failed
}

Offscreen_Target :: struct {
	size_px: [2]i32,
}

Target :: union {
	Hwnd_Target,
	Metal_Layer_Target,
	Gl_Target,
	Offscreen_Target,
}

// What a per-frame procedure reports. Every failure of the API underneath is
// Device_Lost, whatever its code, because the host answers each the same way.
Status :: enum u8 {
	Ok,
	Occluded, // nothing visible to draw into (minimized); not an error
	Device_Lost, // the host recreates the device and re-uploads from CPU copies
}

// Why creating or reading something failed. A lost device (DXGI_ERROR_DEVICE_REMOVED
// or DXGI_ERROR_DEVICE_RESET on Direct3D) is Device_Lost and exhausted memory is
// Out_Of_Memory, in every procedure. Any other failure is the procedure's own
// value: No_Adapter, Device_Failed, Shader_Failed, Surface_Failed, or No_Frame.
Error :: enum u8 {
	None,
	No_Adapter,
	Device_Failed,
	Surface_Failed,
	Shader_Failed,
	Out_Of_Memory,
	Device_Lost, // the device was lost and could not be recreated: the host gives up
	No_Frame, // capture: the surface has rendered no frame since it was created or resized
}

// Direct3D 11 has no call that removes a device, so a host's recovery is tested
// with simulated losses. -define:ODGX_SIMULATE_DEVICE_LOSS=true adds
// simulate_device_loss; without it, the procedure and its checks do not exist.
SIMULATE_DEVICE_LOSS :: #config(ODGX_SIMULATE_DEVICE_LOSS, false)

when SIMULATE_DEVICE_LOSS {
	// The next `times` calls of device_create, device_create_finish,
	// surface_create, surface_move, surface_resize, upload, retained_sync, and
	// render, in whatever order they come, report a lost device and do nothing
	// else. Call it from the thread that renders. A creation that
	// device_create_start runs on its own thread takes none of them; its
	// device_create_finish does.
	simulate_device_loss :: proc(times: int) {
		simulated_losses = max(times, 0)
	}

	@(private)
	simulated_losses: int

	// Takes one of the losses simulate_device_loss asked for, if one is left.
	@(private)
	simulated_loss :: proc() -> bool {
		if simulated_losses == 0 {return false}
		simulated_losses -= 1
		return true
	}
}

// What a zero field of Device_Desc means.
@(private)
DEVICE_DEFAULTS :: Device_Desc {
	mono_page_size  = 2048,
	mono_pages      = 8,
	color_page_size = 1024,
	color_pages     = 2,
	max_instances   = 262_144,
}

// Hardware first; if that fails, the software adapter. Creates the atlas arrays.
// A max_instances outside 0 ..= MAX_INSTANCES is a programmer error and stops
// the program, because the desc is the host's own code, not run-time input.
device_create :: proc(desc: Device_Desc) -> (^Device, Error) {
	when SIMULATE_DEVICE_LOSS {if simulated_loss() {return nil, .Device_Lost}}
	return create(desc)
}

@(private)
create :: proc(desc: Device_Desc) -> (^Device, Error) {
	ensure(desc.max_instances >= 0 && desc.max_instances <= MAX_INSTANCES, "gpu.device_create: max_instances must lie in 0 ..= gpu.MAX_INSTANCES")
	d := new(Device)
	if d == nil {return nil, .Out_Of_Memory}
	d.desc = desc
	if d.desc.mono_page_size == 0 {d.desc.mono_page_size = DEVICE_DEFAULTS.mono_page_size}
	if d.desc.mono_pages == 0 {d.desc.mono_pages = DEVICE_DEFAULTS.mono_pages}
	if d.desc.color_page_size == 0 {d.desc.color_page_size = DEVICE_DEFAULTS.color_page_size}
	if d.desc.color_pages == 0 {d.desc.color_pages = DEVICE_DEFAULTS.color_pages}
	if d.desc.max_instances == 0 {d.desc.max_instances = DEVICE_DEFAULTS.max_instances}
	if err := _device_create_impl(d); err != .None {
		free(d)
		return nil, err
	}
	return d, .None
}

// A device being created on a thread of its own. On the development machine
// the hardware driver takes about 200 ms to create a device, many times what
// opening a window takes, so a host opens its windows meanwhile.
Device_Creation :: struct {
	desc:   Device_Desc,
	thread: ^thread.Thread, // nil when no thread could start: device_create already ran
	device: ^Device,
	err:    Error,
	// Atomic. Set by the creating thread once `device` and `err` are there,
	// before notify: the thread itself may still be running.
	ready:  bool,
	notify: proc "contextless" (data: rawptr), // called on the creating thread once the device or its error is there; nil = none
	data:   rawptr,
}

// Starts device_create(desc) on a new thread and returns at once. The device
// may be used on any one thread at a time, so it can be created on one and
// rendered with on another. When the device or its error is there, the thread
// calls `notify(data)`, which must be safe to call from any thread; by then
// device_create_ready is true. Pass the result to device_create_finish once.
device_create_start :: proc(desc: Device_Desc, notify: proc "contextless" (data: rawptr) = nil, data: rawptr = nil) -> ^Device_Creation {
	creation := new(Device_Creation)
	if creation == nil {return nil}
	creation^ = {desc = desc, notify = notify, data = data}
	creation.thread = thread.create_and_start_with_poly_data(creation, proc(c: ^Device_Creation) {
		c.device, c.err = create(c.desc)
		sync.atomic_store(&c.ready, true)
		if c.notify != nil {c.notify(c.data)}
	}, context)
	if creation.thread == nil {creation.device, creation.err = create(desc)}
	return creation
}

// Whether the device or its error is there, so that device_create_finish
// returns after no more than the end of the creating thread.
device_create_ready :: proc(creation: ^Device_Creation) -> bool {
	return creation == nil || creation.thread == nil || sync.atomic_load(&creation.ready)
}

// Waits for the creation device_create_start began, frees it, and returns what
// device_create returned.
device_create_finish :: proc(creation: ^Device_Creation) -> (^Device, Error) {
	if creation == nil {return nil, .Out_Of_Memory}
	if creation.thread != nil {
		thread.join(creation.thread)
		thread.destroy(creation.thread)
	}
	device, err := creation.device, creation.err
	free(creation)
	when SIMULATE_DEVICE_LOSS {
		if simulated_loss() {
			if device != nil {device_destroy(device)}
			return nil, .Device_Lost
		}
	}
	return device, err
}

// Destroys every surface still alive and every layer buffer, then the device.
device_destroy :: proc(d: ^Device) {
	for &state in d.surfaces {
		if state.alive {_surface_destroy_impl(d, &state)}
		state = {}
	}
	for &state in d.layers {
		if state.backend != nil {_layer_destroy_impl(d, &state)}
		state = {}
	}
	_device_destroy_impl(d)
	free(d)
}

surface_create :: proc(d: ^Device, target: Target, size_px: [2]i32) -> (Surface, Error) {
	when SIMULATE_DEVICE_LOSS {if simulated_loss() {return 0, .Device_Lost}}
	for &state, i in d.surfaces {
		if state.alive {continue}
		state = {target = target, size_px = {max(size_px.x, 1), max(size_px.y, 1)}}
		if err := _surface_create_impl(d, &state); err != .None {
			state = {}
			return 0, err
		}
		state.alive = true
		return Surface(i + 1), .None
	}
	return 0, .Surface_Failed
}

// A surface on `to` for the window that `s` on `from` shows, at the size of
// `s`. The window goes on showing the last frame of `s` until the new surface
// presents its first frame, and shows the new surface's frames from that
// present on, so that nobody sees the change of device. Destroy `s` after that
// present. Only a .Composition surface can move this way; for any other the
// result is Surface_Failed, and `s` is left as it was.
surface_move :: proc(from: ^Device, s: Surface, to: ^Device) -> (Surface, Error) {
	old := surface_state(from, s)
	when SIMULATE_DEVICE_LOSS {if simulated_loss() {return 0, .Device_Lost}}
	if old.presentation != .Composition {return 0, .Surface_Failed}
	for &state, i in to.surfaces {
		if state.alive {continue}
		state = {target = old.target, size_px = old.size_px, presentation = .Composition}
		if err := _surface_move_impl(from, old, to, &state); err != .None {
			state = {}
			return 0, err
		}
		state.alive = true
		return Surface(i + 1), .None
	}
	return 0, .Surface_Failed
}

// How the surface reaches the screen. A window surface is .Composition where the
// OS offers it and .Window where it does not, so a host can report the fallback.
surface_presentation :: proc(d: ^Device, s: Surface) -> Presentation {
	return surface_state(d, s).presentation
}

surface_destroy :: proc(d: ^Device, s: Surface) {
	state := surface_state(d, s)
	_surface_destroy_impl(d, state)
	state^ = {}
}

// Idempotent: the same size twice does nothing. Resizing a swap chain is one of
// the places a lost device shows up, so it reports a Status like the draw calls:
// every failure is Device_Lost, because the host answers it by recreating the
// device. A zero size (a minimized window) keeps the old buffers and reports Occluded.
surface_resize :: proc(d: ^Device, s: Surface, size_px: [2]i32) -> Status {
	state := surface_state(d, s)
	when SIMULATE_DEVICE_LOSS {if simulated_loss() {return .Device_Lost}}
	if size_px.x <= 0 || size_px.y <= 0 {return .Occluded}
	if size_px == state.size_px {return .Ok}
	status := _surface_resize_impl(d, state, size_px)
	if status == .Ok {state.size_px, state.rendered = size_px, false}
	return status
}

// Applies list.uploads to the atlas arrays. Device-global and always applied,
// even for a frame that is not presented, because the atlas is shared by windows.
// An upload outside its atlas page is a programmer error. Every failure is
// Device_Lost, because the host answers it by recreating the device.
upload :: proc(d: ^Device, list: ^draw.List) -> Status {
	for u in list.uploads {check_upload(d.desc, u)}
	when SIMULATE_DEVICE_LOSS {if simulated_loss() {return .Device_Lost}}
	return _upload_impl(d, list)
}

// The rules every Texture_Upload keeps, on atlases of desc's shape. `upload`
// and `reference_render` both apply them.
@(private)
check_upload :: proc(desc: Device_Desc, u: draw.Texture_Upload) {
	page_size, pages := atlas_shape(desc, u.atlas)
	assert(int(u.page) < pages, "gpu: the upload names no such atlas page")
	assert(
		u.rect.x >= 0 && u.rect.y >= 0 && u.rect.z >= 0 && u.rect.w >= 0 && u.rect.x + u.rect.z <= page_size && u.rect.y + u.rect.w <= page_size,
		"gpu: the upload's rectangle leaves its atlas page",
	)
	assert(u.stride >= int(u.rect.z) * ATLAS_TEXEL_BYTES[u.atlas], "gpu: the upload's stride is shorter than a row")
	assert(u.rect.w == 0 || len(u.pixels) >= u.stride * int(u.rect.w - 1) + int(u.rect.z) * ATLAS_TEXEL_BYTES[u.atlas], "gpu: the upload holds too few pixels")
}

// Brings every layer's GPU buffer up to date: uploads dirty ranges, creates
// buffers for new layers, frees buffers whose generation is gone. Idempotent.
// Every failure is Device_Lost, because the host answers it by recreating the device.
//
// A new buffer, for a new layer or on a new device, receives the layer's whole
// [0, count), whatever its dirty range, so a recreated device converges without
// help. A layer whose capacity exceeds MAX_INSTANCES is a programmer error.
//
// The store's dirty ranges belong to the device that owns its GPU copies: only
// this procedure empties them, and only after every layer is up to date.
retained_sync :: proc(d: ^Device, store: ^draw.Retained_Store) -> Status {
	when SIMULATE_DEVICE_LOSS {if simulated_loss() {return .Device_Lost}}
	if status := sync_layers(d, store^); status != .Ok {return status}
	for &layer in store.layers {
		if layer.dirty_lo < layer.dirty_hi {draw.retained_mark_synced(&layer)}
	}
	return .Ok
}

// Brings the device's layer buffers up to date with `store`, which it only
// reads, so a capture's device leaves the dirty ranges to the live one.
@(private)
sync_layers :: proc(d: ^Device, store: draw.Retained_Store) -> Status {
	for layer, slot in store.layers {
		state := &d.layers[slot]
		if state.backend != nil && (!layer.alive || state.generation != layer.generation) {
			_layer_destroy_impl(d, state)
			state^ = {}
		}
		if !layer.alive {continue}

		lo, hi := layer.dirty_lo, layer.dirty_hi
		if state.backend == nil {
			ensure(len(layer.instances) <= MAX_INSTANCES, "gpu.retained_sync: a retained layer holds at most gpu.MAX_INSTANCES instances")
			state^ = {generation = layer.generation, capacity = len(layer.instances)}
			if _layer_create_impl(d, state) != .Ok {
				_layer_destroy_impl(d, state)
				state^ = {}
				return .Device_Lost
			}
			lo, hi = 0, layer.count
		}
		if lo < hi {
			if _layer_write_impl(d, state, lo, layer.instances[lo:hi]) != .Ok {return .Device_Lost}
		}
	}
	return .Ok
}

// Draws the list's commands in order into the surface and presents. One
// instanced draw per Cmd_Instances run (instances, clips, and xforms uploaded
// with WRITE_DISCARD) and one per Cmd_Retained. Instances past the device's
// max_instances are not drawn. A Cmd_Retained draws its layer's buffer as the
// last retained_sync left it; a layer with no buffer of its generation (never
// synced, or destroyed since) draws nothing. Every failure is Device_Lost,
// because the host answers it by recreating the device.
render :: proc(d: ^Device, s: Surface, list: ^draw.List) -> Status {
	state := surface_state(d, s)
	when SIMULATE_DEVICE_LOSS {if simulated_loss() {return .Device_Lost}}
	status := _render_impl(d, state, list)
	if status == .Ok {state.rendered = true}
	return status
}

// Reads back the surface's last rendered frame as RGBA8. For a window surface
// that is the frame it presents, read where the compositor reads it, so render
// keeps no copy of its frames and only a capture pays for one. A surface that
// has rendered no frame since it was created or resized has none to read: a
// resize replaces its buffers, and the frame it stretches on screen is not one
// of them. That is No_Frame. Its own failure value, for any other failure that
// is neither a lost device nor exhausted memory, is Device_Failed.
capture :: proc(d: ^Device, s: Surface, allocator := context.allocator) -> (image.Image, Error) {
	state := surface_state(d, s)
	if !state.rendered {return {}, .No_Frame}
	return _capture_impl(d, state, allocator)
}

// For tests and agents: renders a self-contained list (every atlas page in its
// uploads, as uitest.last_draw provides) on a fresh offscreen device, by
// default the software adapter, and returns the pixels. Save with
// core:image/png's save procedure. Reads `store` without changing it: what the
// capture drew still reaches the live device at its next retained_sync.
capture_list :: proc(list: ^draw.List, store: ^draw.Retained_Store, adapter := Adapter.Software, allocator := context.allocator) -> (image.Image, Error) {
	if list.size_px.x <= 0 || list.size_px.y <= 0 {return {}, .Surface_Failed}
	d, device_err := device_create({adapter = adapter, max_instances = clamp(len(list.instances), 1, MAX_INSTANCES)})
	if device_err != .None {return {}, device_err}
	defer device_destroy(d)
	s, surface_err := surface_create(d, Offscreen_Target{list.size_px}, list.size_px)
	if surface_err != .None {return {}, surface_err}
	if upload(d, list) != .Ok {return {}, .Device_Lost}
	if store != nil && sync_layers(d, store^) != .Ok {return {}, .Device_Lost}
	if render(d, s, list) != .Ok {return {}, .Device_Lost}
	return capture(d, s, allocator)
}

// The buffer of the layer `handle` names, or nil when the device holds none of
// that layer's generation: it was never synced, or was destroyed since. A
// draw.Retained holds its slot in the low 16 bits and its generation in the high 16.
@(private)
synced_layer :: proc(d: ^Device, handle: draw.Retained) -> ^Layer_State {
	slot, generation := int(u32(handle) & 0xFFFF), u16(u32(handle) >> 16)
	if slot >= len(d.layers) {return nil}
	state := &d.layers[slot]
	if state.backend == nil || state.generation != generation {return nil}
	return state
}

// Bytes per texel of each atlas array.
@(private)
ATLAS_TEXEL_BYTES := [draw.Atlas_Kind]int {
	.Mono  = 1,
	.Color = 4,
}

@(private)
atlas_shape :: proc(desc: Device_Desc, kind: draw.Atlas_Kind) -> (page_size: i32, pages: int) {
	switch kind {
	case .Mono:
		return desc.mono_page_size, desc.mono_pages
	case .Color:
		return desc.color_page_size, desc.color_pages
	}
	return
}

@(private)
surface_state :: proc(d: ^Device, s: Surface) -> ^Surface_State {
	ensure(s > 0 && int(s) <= MAX_SURFACES && d.surfaces[s - 1].alive, "stale or invalid gpu.Surface")
	return &d.surfaces[s - 1]
}

// The per-frame tables the D3D11 and Metal vertex shaders read. The order is
// the binding order: registers t0, t1, and t2 of ui.hlsl, and buffer indices
// 0, 1, and 2 of ui.metal.
@(private)
Table :: enum {
	Instances,
	Clips,
	Xforms,
}

@(private, rodata)
TABLE_STRIDE := [Table]int {
	.Instances = size_of(draw.Instance),
	.Clips     = size_of(draw.Rect),
	.Xforms    = size_of(draw.Xform),
}

// draw.List holds at most this many clips and transforms.
@(private)
TABLE_ENTRY_LIMIT :: 65_535

// The cbuffer `Draw` of ui.hlsl and the struct `Draw` of ui.metal, rewritten
// before each instanced draw. Metal sets it with setVertexBytes.
@(private)
Draw_Constants :: struct {
	target_size:         [2]f32,
	first_instance:      u32,
	retained:            b32, // a Cmd_Retained: retained_clip_xform replaces each instance's indices
	retained_clip_xform: u32, // clip in bits 0..15, xform in bits 16..31
	retained_opacity:    f32, // a Cmd_Retained's opacity, applied to each instance as draw.fade does
	_:                   [2]u32,
}
#assert(size_of(Draw_Constants) == 32)

// A clear color as the targets hold it: premultiplied, each channel in 0 to 1.
@(private)
premultiplied_clear :: proc(c: draw.Color) -> [4]f32 {
	return [4]f32{f32(c.r), f32(c.g), f32(c.b), 255} * (f32(c.a) / (255 * 255))
}
