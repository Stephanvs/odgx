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
//            4-vertex triangle strip. Rect, Glyph, Glyph_Sdf, Image: the rect through
//            xforms[xform], grown 1 px for analytic anti-aliasing; with Pixel_Snap,
//            edges rounded to target pixels; then clamped to clips[clip] with uv
//            adjusted, so clipping axis-aligned quads costs no discard. Shadow: grown
//            by 3 sigma. Line: an oriented quad around the segment, width + 1 px.
//   pixel    Rect      rounded-box distance (per-corner radii), border by an inner
//                      distance, Border_* flags choose sides
//            Shadow    Levien's closed-form blurred rounded box
//            Glyph     R8 coverage times tint alpha, with the DirectWrite-style
//                      contrast and gamma curve (as in Windows Terminal and Zed)
//            Glyph_Sdf smoothstep around the edge, width from fwidth: crisp at any scale
//            Image     RGBA sample times tint
//            Line      capsule distance; discards outside clips[clip] (not axis-aligned)
//   output   premultiplied alpha; blend ONE, INV_SRC_ALPHA; target B8G8R8A8_UNORM with no
//            sRGB view, so blending happens in sRGB space, as in browsers and Zed, and
//            theme colors and translucent overlays look the way their hex values were picked
//   tables   clips and xforms in structured buffers (D3D11, Metal) or buffer textures
//            read with texelFetch (GL 3.3). Not a uniform block: GL 3.3 only guarantees
//            16 KiB per block, which 4,096 clip rectangles alone would overflow.
//   order    atlas uploads and retained-layer uploads are issued on the same command
//            stream as the draws, before them. D3D11 and GL order them implicitly; the
//            Metal backend puts them in a blit pass of the frame's command buffer. So a
//            draw already issued never sees pixels uploaded after it, and no per-glyph
//            GPU pin is needed.
//   atlases  two texture arrays: Mono (R8) and Color (RGBA8); Instance.page is the slice
//
// Files that implement this interface:
//   gpu.odin             this API and its contract checks
//   d3d11_windows.odin   device at feature level 11_0 (hardware, else WARP); DXGI flip-model swap
//                        chains with FRAME_LATENCY_WAITABLE_OBJECT and maximum latency 1;
//                        Present(1, 0); atlas arrays; dynamic instance and table buffers
//                        (WRITE_DISCARD); one buffer per retained layer; DXGI_ERROR_DEVICE_REMOVED
//                        mapped to Device_Lost; offscreen render targets for capture
//   dcomp_windows.odin   DirectComposition bindings (IDCompositionDevice, Target, Visual):
//                        composition swap chains with stretch scaling and premultiplied alpha,
//                        for resize without stale edges
//   shaders/ui.hlsl      compiled offline into shaders/ui_vs.dxbc and ui_ps.dxbc and embedded
//                        with #load: no compiler runs at startup
//   metal_darwin.odin    MTLDevice and queue, CAMetalLayer drawables, shared-storage buffers
//   shaders/ui.metal     compiled into ui.metallib on macOS builds and embedded
//   gl_linux.odin        OpenGL 3.3 core through the platform's function pointers
//   shaders/ui.glsl      GLSL 330, compiled by the driver at startup (drivers cache it)
package gpu

import "core:image"
import "trellis:draw"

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
	max_instances:   int, // per frame, across windows; 0 = 262_144
}

// The device and everything created on it. Shared by every window of a host.
Device :: struct {
	desc:     Device_Desc,
	surfaces: [MAX_SURFACES]Surface_State,
	layers:   [draw.RETAINED_MAX_LAYERS]Layer_State,
	backend:  rawptr, // the OS file's state: ID3D11Device and context; MTLDevice; GL function table
}

MAX_SURFACES :: 8

Surface :: distinct u32 // 0 = invalid

Surface_State :: struct {
	alive:   bool,
	target:  Target,
	size_px: [2]i32,
	backend: rawptr, // swap chain, CAMetalLayer, GL drawable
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

// SDL owns the context; the backend draws through these.
Gl_Target :: struct {
	window:           rawptr,
	get_proc_address: proc "c" (name: cstring) -> rawptr,
	make_current:     proc "c" (window: rawptr) -> bool,
	swap:             proc "c" (window: rawptr),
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

Status :: enum u8 {
	Ok,
	Occluded, // nothing visible to draw into (minimized); not an error
	Device_Lost, // the host recreates the device and re-uploads from CPU copies
}

Error :: enum u8 {
	None,
	No_Adapter,
	Device_Failed,
	Surface_Failed,
	Shader_Failed,
	Out_Of_Memory,
	Device_Lost, // the device was lost and could not be recreated: the host gives up
}

// Hardware first; if that fails, the software adapter. Creates the atlas arrays.
device_create :: proc(desc: Device_Desc) -> (^Device, Error) {
	unimplemented()
}

device_destroy :: proc(d: ^Device) {
	unimplemented()
}

surface_create :: proc(d: ^Device, target: Target, size_px: [2]i32) -> (Surface, Error) {
	unimplemented()
}

surface_destroy :: proc(d: ^Device, s: Surface) {
	unimplemented()
}

// Idempotent: the same size twice does nothing. Resizing a swap chain is one of
// the places a lost device shows up, so it reports a Status like the draw calls.
surface_resize :: proc(d: ^Device, s: Surface, size_px: [2]i32) -> Status {
	unimplemented()
}

// The OS object that signals when this surface can accept a new frame
// (Windows: the swap chain's frame-latency waitable). nil elsewhere.
surface_waitable :: proc(d: ^Device, s: Surface) -> rawptr {
	unimplemented()
}

// Applies list.uploads to the atlas arrays. Device-global and always applied,
// even for a frame that is not presented, because the atlas is shared by windows.
upload :: proc(d: ^Device, list: ^draw.List) -> Status {
	unimplemented()
}

// Brings every layer's GPU buffer up to date: uploads dirty ranges, creates
// buffers for new layers, frees buffers whose generation is gone. Idempotent.
retained_sync :: proc(d: ^Device, store: ^draw.Retained_Store) -> Status {
	unimplemented()
}

// Draws the list's commands in order into the surface and presents. One
// instanced draw per Cmd_Instances run (instances, clips, and xforms uploaded
// with WRITE_DISCARD) and one per Cmd_Retained.
render :: proc(d: ^Device, s: Surface, list: ^draw.List) -> Status {
	unimplemented()
}

// Reads back the surface's last rendered frame as RGBA8.
capture :: proc(d: ^Device, s: Surface, allocator := context.allocator) -> (image.Image, Error) {
	unimplemented()
}

// For tests and agents: renders a self-contained list (every atlas page in its
// uploads, as uitest.last_draw provides) on a fresh offscreen device, by
// default the software adapter, and returns the pixels. Save with
// core:image/png's save procedure.
capture_list :: proc(list: ^draw.List, store: ^draw.Retained_Store, adapter := Adapter.Software, allocator := context.allocator) -> (image.Image, Error) {
	unimplemented()
}
