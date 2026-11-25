#+private
package gpu

// OpenGL 3.3 core. Which context the device's objects live in is decided by the
// first surface, because on Linux the context of a window belongs to the
// platform (SDL creates it, on EGL or GLX) and does not exist until a window
// does, while the host creates the device before it opens a window:
//   Offscreen_Target  the device makes a context of its own through EGL with no
//                     display server (Mesa's software device for .Software), for
//                     capture_list and tests
//   Gl_Target         the device uses the platform's context, which every window
//                     of the platform shares, through the procedures the target
//                     carries
// A device bound to one kind refuses a surface of the other with Surface_Failed.
//
// Every surface draws into a framebuffer object of its own. A window surface
// then copies it into the window's back buffer and swaps, so capture always
// reads the surface's framebuffer and never a back buffer, whose contents a
// swap leaves undefined.
//
// Every GL error a procedure meets counts as a lost device, the rule the
// Direct3D backend follows for every failed call.

import "core:fmt"
import "core:image"
import "core:mem"
import "core:strings"
import "core:sync"
import "core:time"
import gl "vendor:OpenGL"
import "vendor:egl"
import "odgx:draw"

@(rodata)
SHADER_SOURCE := #load("shaders/ui.glsl", string)

// draw.List holds at most this many clips and transforms.
TABLE_ENTRY_LIMIT :: 65_535

// The per-frame tables the vertex shader reads as buffer textures, one RGBA32F
// texel per entry, on texture units 0 and 1. The atlases use units 2 and 3.
Gl_Table :: enum {
	Clips,
	Xforms,
}

@(rodata)
TABLE_UNIFORM := [Gl_Table]cstring {
	.Clips  = "clips",
	.Xforms = "xforms",
}

@(rodata)
ATLAS_UNIFORM := [draw.Atlas_Kind]cstring {
	.Mono  = "mono_atlas",
	.Color = "color_atlas",
}

Gl_Atlas_Format :: struct {
	internal: i32,
	format:   u32,
}

@(rodata)
ATLAS_FORMAT := [draw.Atlas_Kind]Gl_Atlas_Format {
	.Mono  = {gl.R8, gl.RED},
	.Color = {gl.RGBA8, gl.RGBA},
}

// The uniforms of ui.glsl that change per draw.
Gl_Uniform :: enum {
	Target_Size,
	Retained,
	Retained_Clip_Xform,
	Retained_Opacity,
}

@(rodata)
UNIFORM_NAME := [Gl_Uniform]cstring {
	.Target_Size         = "target_size",
	.Retained            = "retained",
	.Retained_Clip_Xform = "retained_clip_xform",
	.Retained_Opacity    = "retained_opacity",
}

// Who owns the GL context the device's objects live in.
Gl_Owner :: union {
	Egl_Context, // the device's own, for offscreen surfaces
	Gl_Target, // the platform's, for window surfaces; `window` is nil
}

Egl_Context :: struct {
	display: egl.Display,
	ctx:     egl.Context,
}

Gl_Device :: struct {
	owner:        Gl_Owner, // nil until the first surface binds the device
	// The window whose drawable the platform's context was last made current
	// with, so uploads between frames need no switch. Nil: the platform's own.
	window:       rawptr,
	program:      u32,
	vertex_array: u32,
	uniforms:     [Gl_Uniform]i32,
	instances:    u32, // GL_ARRAY_BUFFER of max_instances instances, rewritten each frame
	tables:       [Gl_Table]Gl_Buffer_Texture,
	atlases:      [draw.Atlas_Kind]u32,
	// The transform table as the shader reads it: draw.Xform is 12 bytes, and
	// GL 3.3 has no three-component buffer texture, so each is widened to four
	// floats here before it is uploaded.
	xforms:       [][4]f32,
}

Gl_Buffer_Texture :: struct {
	buffer:   u32,
	texture:  u32,
	capacity: int, // entries
}

Gl_Surface :: struct {
	framebuffer: u32,
	color:       u32, // the RGBA8 texture the framebuffer draws into
	window:      rawptr, // nil offscreen
}

Gl_Layer :: struct {
	buffer: u32,
}

// The GL entry points are process-wide, so they are loaded once, from the
// first context any device binds. Through libglvnd every loader (EGL's, GLX's,
// SDL's) hands out the same dispatch functions, which follow whichever context
// is current on the calling thread.
gl_loaded: sync.Once
gl_loader: proc "c" (name: cstring) -> rawptr

load_gl :: proc(loader: proc "c" (name: cstring) -> rawptr) {
	gl_loader = loader
	sync.once_do(&gl_loaded, proc() {
		gl.load_up_to(3, 3, proc(p: rawptr, name: cstring) {(^rawptr)(p)^ = gl_loader(name)})
	})
}

egl_get_proc_address :: proc "c" (name: cstring) -> rawptr {
	return egl.GetProcAddress(name)
}

_device_create_impl :: proc(d: ^Device) -> Error {
	b := new(Gl_Device)
	if b == nil {return .Out_Of_Memory}
	b.xforms = make([][4]f32, TABLE_ENTRY_LIMIT)
	if b.xforms == nil {
		free(b)
		return .Out_Of_Memory
	}
	d.backend = b
	d.adapter = d.desc.adapter
	return .None
}

_device_destroy_impl :: proc(d: ^Device) {
	b := (^Gl_Device)(d.backend)
	if b == nil {return}
	if b.owner != nil && make_current(b) {
		for &atlas in b.atlases {if atlas != 0 {gl.DeleteTextures(1, &atlas)}}
		for &table in b.tables {
			if table.texture != 0 {gl.DeleteTextures(1, &table.texture)}
			if table.buffer != 0 {gl.DeleteBuffers(1, &table.buffer)}
		}
		if b.instances != 0 {gl.DeleteBuffers(1, &b.instances)}
		if b.vertex_array != 0 {gl.DeleteVertexArrays(1, &b.vertex_array)}
		if b.program != 0 {gl.DeleteProgram(b.program)}
	}
	if owner, ok := b.owner.(Egl_Context); ok {
		egl.MakeCurrent(owner.display, egl.NO_SURFACE, egl.NO_SURFACE, egl.NO_CONTEXT)
		egl.DestroyContext(owner.display, owner.ctx)
	}
	delete(b.xforms)
	free(b)
	d.backend = nil
}

// Makes the device's context current on this thread. With the platform's
// context, the drawable is the window last drawn, or the platform's own.
make_current :: proc(b: ^Gl_Device) -> bool {
	switch owner in b.owner {
	case Egl_Context:
		if egl.GetCurrentContext() == owner.ctx {return true}
		return bool(egl.MakeCurrent(owner.display, egl.NO_SURFACE, egl.NO_SURFACE, owner.ctx))
	case Gl_Target:
		return owner.make_current(b.window)
	}
	return false
}

// Binds the device to the context `target` calls for, on the first surface,
// and creates every GL object of the device in it. A later surface must call
// for the same kind of context.
bind :: proc(d: ^Device, target: Target) -> Error {
	b := (^Gl_Device)(d.backend)
	_, offscreen := target.(Offscreen_Target)
	if b.owner != nil {
		_, own := b.owner.(Egl_Context)
		return .None if own == offscreen else .Surface_Failed
	}
	lap := time.tick_now()
	if offscreen {
		owner, err := create_egl_context(d.desc.adapter, &d.adapter)
		if err != .None {return err}
		b.owner = owner
		load_gl(egl_get_proc_address)
	} else {
		owner := target.(Gl_Target)
		owner.window = nil
		b.owner = owner
		if !owner.make_current(nil) {
			b.owner = nil
			return .Device_Failed
		}
		load_gl(owner.get_proc_address)
		d.adapter = .Software if is_software_renderer() else .Hardware
	}
	d.created_in[.Device] = time.tick_lap_time(&lap)
	err := create_pipeline(b)
	d.created_in[.Pipeline] = time.tick_lap_time(&lap)
	if err == .None {err = create_buffers(b, d.desc.max_instances)}
	d.created_in[.Buffers] = time.tick_lap_time(&lap)
	for kind in draw.Atlas_Kind {
		if err == .None {err = create_atlas(b, d, kind)}
	}
	d.created_in[.Atlases] = time.tick_lap_time(&lap)
	if err == .None {err = gl_error(.Device_Failed)}
	return err
}

// Mesa names its software rasterizers in GL_RENDERER.
is_software_renderer :: proc() -> bool {
	renderer := string(gl.GetString(gl.RENDERER))
	return strings.contains(renderer, "llvmpipe") || strings.contains(renderer, "softpipe") || strings.contains(renderer, "lavapipe")
}

// EGL names from extensions the binding does not carry.
EGL_PLATFORM_SURFACELESS_MESA :: egl.Platform(0x31DD)
EGL_CONTEXT_MAJOR_VERSION :: 0x3098
EGL_CONTEXT_MINOR_VERSION :: 0x30FB
EGL_CONTEXT_OPENGL_PROFILE_MASK :: 0x30FD
EGL_NO_CONFIG :: egl.Config(uintptr(0))

Egl_Device :: distinct rawptr
Query_Devices :: proc "c" (max_devices: i32, devices: [^]Egl_Device, count: ^i32) -> egl.Boolean
Query_Device_String :: proc "c" (device: Egl_Device, name: i32) -> cstring

// A context with no window and no display server. Software takes Mesa's
// software device, so captures are the same on every machine; Hardware takes
// the first device that is not software, and else the software one, and
// `adapter_used` says which it got.
create_egl_context :: proc(adapter: Adapter, adapter_used: ^Adapter) -> (Egl_Context, Error) {
	display := egl.NO_DISPLAY
	query_devices := Query_Devices(egl.GetProcAddress("eglQueryDevicesEXT"))
	query_string := Query_Device_String(egl.GetProcAddress("eglQueryDeviceStringEXT"))
	if query_devices != nil && query_string != nil {
		devices: [16]Egl_Device
		count: i32
		if query_devices(len(devices), &devices[0], &count) {
			chosen: Egl_Device
			for want in ([]Adapter{adapter, .Software}) {
				for device in devices[:int(count)] {
					extensions := string(query_string(device, egl.EXTENSIONS))
					software := strings.contains(extensions, "EGL_MESA_device_software")
					if software == (want == .Software) {
						chosen = device
						adapter_used^ = want
						break
					}
				}
				if chosen != nil {break}
			}
			if chosen != nil {display = egl.GetPlatformDisplay(.DEVICE_EXT, rawptr(chosen), nil)}
		}
	}
	if display == egl.NO_DISPLAY {
		display = egl.GetPlatformDisplay(EGL_PLATFORM_SURFACELESS_MESA, nil, nil)
		adapter_used^ = adapter
	}
	if display == egl.NO_DISPLAY {return {}, .No_Adapter}
	major, minor: i32
	if !egl.Initialize(display, &major, &minor) {return {}, .No_Adapter}
	if !egl.BindAPI(egl.OPENGL_API) {return {}, .Device_Failed}
	attributes := [?]i32 {
		EGL_CONTEXT_MAJOR_VERSION, 3,
		EGL_CONTEXT_MINOR_VERSION, 3,
		EGL_CONTEXT_OPENGL_PROFILE_MASK, egl.CONTEXT_OPENGL_CORE_PROFILE_BIT,
		egl.NONE,
	}
	ctx := egl.CreateContext(display, EGL_NO_CONFIG, egl.NO_CONTEXT, &attributes[0])
	if ctx == egl.NO_CONTEXT {
		return {}, .Out_Of_Memory if egl.GetError() == egl.BAD_ALLOC else .Device_Failed
	}
	if !egl.MakeCurrent(display, egl.NO_SURFACE, egl.NO_SURFACE, ctx) {
		egl.DestroyContext(display, ctx)
		return {}, .Device_Failed
	}
	return {display, ctx}, .None
}

create_pipeline :: proc(b: ^Gl_Device) -> Error {
	vertex := compile_shader(gl.VERTEX_SHADER, "#version 330 core\n#define VERTEX\n#line 1\n") or_return
	defer gl.DeleteShader(vertex)
	fragment := compile_shader(gl.FRAGMENT_SHADER, "#version 330 core\n#define FRAGMENT\n#line 1\n") or_return
	defer gl.DeleteShader(fragment)
	b.program = gl.CreateProgram()
	gl.AttachShader(b.program, vertex)
	gl.AttachShader(b.program, fragment)
	gl.LinkProgram(b.program)
	linked: i32
	gl.GetProgramiv(b.program, gl.LINK_STATUS, &linked)
	if linked == 0 {
		log: [4096]u8
		length: i32
		gl.GetProgramInfoLog(b.program, len(log), &length, &log[0])
		fmt.eprintfln("gpu: ui.glsl does not link:\n%s", string(log[:length]))
		return .Shader_Failed
	}
	gl.UseProgram(b.program)
	for name, uniform in UNIFORM_NAME {b.uniforms[uniform] = gl.GetUniformLocation(b.program, name)}
	for name, table in TABLE_UNIFORM {gl.Uniform1i(gl.GetUniformLocation(b.program, name), i32(table))}
	for name, kind in ATLAS_UNIFORM {gl.Uniform1i(gl.GetUniformLocation(b.program, name), i32(len(Gl_Table) + int(kind)))}

	gl.GenVertexArrays(1, &b.vertex_array)
	gl.BindVertexArray(b.vertex_array)
	for attribute in u32(0) ..< 4 {
		gl.EnableVertexAttribArray(attribute)
		gl.VertexAttribDivisor(attribute, 1)
	}
	gl.Disable(gl.DEPTH_TEST)
	gl.Disable(gl.CULL_FACE)
	gl.Enable(gl.BLEND)
	gl.BlendFuncSeparate(gl.ONE, gl.ONE_MINUS_SRC_ALPHA, gl.ONE, gl.ONE_MINUS_SRC_ALPHA)
	gl.BlendEquation(gl.FUNC_ADD)
	return .None
}

compile_shader :: proc(stage: u32, prelude: cstring) -> (u32, Error) {
	shader := gl.CreateShader(stage)
	sources := [2]cstring{prelude, cstring(raw_data(SHADER_SOURCE))}
	lengths := [2]i32{-1, i32(len(SHADER_SOURCE))}
	gl.ShaderSource(shader, len(sources), &sources[0], &lengths[0])
	gl.CompileShader(shader)
	compiled: i32
	gl.GetShaderiv(shader, gl.COMPILE_STATUS, &compiled)
	if compiled == 0 {
		log: [4096]u8
		length: i32
		gl.GetShaderInfoLog(shader, len(log), &length, &log[0])
		fmt.eprintfln("gpu: ui.glsl does not compile for %s:\n%s", "VERTEX" if stage == gl.VERTEX_SHADER else "FRAGMENT", string(log[:length]))
		gl.DeleteShader(shader)
		return 0, .Shader_Failed
	}
	return shader, .None
}

create_buffers :: proc(b: ^Gl_Device, max_instances: int) -> Error {
	gl.GenBuffers(1, &b.instances)
	gl.BindBuffer(gl.ARRAY_BUFFER, b.instances)
	gl.BufferData(gl.ARRAY_BUFFER, max_instances * size_of(draw.Instance), nil, gl.STREAM_DRAW)
	limit: i32
	gl.GetIntegerv(gl.MAX_TEXTURE_BUFFER_SIZE, &limit)
	for &table, kind in b.tables {
		table.capacity = min(TABLE_ENTRY_LIMIT, int(limit))
		gl.GenBuffers(1, &table.buffer)
		gl.BindBuffer(gl.TEXTURE_BUFFER, table.buffer)
		gl.BufferData(gl.TEXTURE_BUFFER, table.capacity * size_of([4]f32), nil, gl.STREAM_DRAW)
		gl.GenTextures(1, &table.texture)
		gl.ActiveTexture(gl.TEXTURE0 + u32(kind))
		gl.BindTexture(gl.TEXTURE_BUFFER, table.texture)
		gl.TexBuffer(gl.TEXTURE_BUFFER, gl.RGBA32F, table.buffer)
	}
	return gl_error(.Device_Failed)
}

create_atlas :: proc(b: ^Gl_Device, d: ^Device, kind: draw.Atlas_Kind) -> Error {
	page_size, pages := atlas_shape(d.desc, kind)
	format := ATLAS_FORMAT[kind]
	gl.GenTextures(1, &b.atlases[kind])
	gl.ActiveTexture(gl.TEXTURE0 + u32(len(Gl_Table) + int(kind)))
	gl.BindTexture(gl.TEXTURE_2D_ARRAY, b.atlases[kind])
	gl.TexParameteri(gl.TEXTURE_2D_ARRAY, gl.TEXTURE_MIN_FILTER, gl.LINEAR)
	gl.TexParameteri(gl.TEXTURE_2D_ARRAY, gl.TEXTURE_MAG_FILTER, gl.LINEAR)
	gl.TexParameteri(gl.TEXTURE_2D_ARRAY, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE)
	gl.TexParameteri(gl.TEXTURE_2D_ARRAY, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE)
	gl.TexParameteri(gl.TEXTURE_2D_ARRAY, gl.TEXTURE_MAX_LEVEL, 0)
	gl.TexImage3D(gl.TEXTURE_2D_ARRAY, 0, format.internal, page_size, page_size, i32(pages), 0, format.format, gl.UNSIGNED_BYTE, nil)
	return gl_error(.Device_Failed)
}

_surface_create_impl :: proc(d: ^Device, state: ^Surface_State) -> Error {
	if err := bind(d, state.target); err != .None {return err}
	b := (^Gl_Device)(d.backend)
	sb := new(Gl_Surface)
	if sb == nil {return .Out_Of_Memory}
	state.backend = sb
	if t, ok := state.target.(Gl_Target); ok {
		sb.window = t.window
		state.presentation = .Window
	} else {
		state.presentation = .Offscreen
	}
	if !make_current(b) {
		_surface_destroy_impl(d, state)
		return .Device_Lost
	}
	gl.GenFramebuffers(1, &sb.framebuffer)
	gl.GenTextures(1, &sb.color)
	err := size_framebuffer(sb, state.size_px)
	if err != .None {_surface_destroy_impl(d, state)}
	return err
}

// Gives the surface's color texture the size and attaches it.
size_framebuffer :: proc(sb: ^Gl_Surface, size_px: [2]i32) -> Error {
	gl.ActiveTexture(gl.TEXTURE0 + u32(len(Gl_Table) + len(draw.Atlas_Kind)))
	gl.BindTexture(gl.TEXTURE_2D, sb.color)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST)
	gl.TexImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, size_px.x, size_px.y, 0, gl.RGBA, gl.UNSIGNED_BYTE, nil)
	gl.BindFramebuffer(gl.FRAMEBUFFER, sb.framebuffer)
	gl.FramebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, sb.color, 0)
	complete := gl.CheckFramebufferStatus(gl.FRAMEBUFFER) == gl.FRAMEBUFFER_COMPLETE
	gl.BindFramebuffer(gl.FRAMEBUFFER, 0)
	if err := gl_error(.Surface_Failed); err != .None {return err}
	return .None if complete else .Surface_Failed
}

_surface_move_impl :: proc(from: ^Device, old: ^Surface_State, to: ^Device, state: ^Surface_State) -> Error {
	return .Surface_Failed
}

_surface_destroy_impl :: proc(d: ^Device, state: ^Surface_State) {
	b := (^Gl_Device)(d.backend)
	sb := (^Gl_Surface)(state.backend)
	if sb == nil {return}
	if sb.window != nil && b.window == sb.window {b.window = nil}
	if make_current(b) {
		if sb.framebuffer != 0 {gl.DeleteFramebuffers(1, &sb.framebuffer)}
		if sb.color != 0 {gl.DeleteTextures(1, &sb.color)}
	}
	free(sb)
	state.backend = nil
}

_surface_resize_impl :: proc(d: ^Device, state: ^Surface_State, size_px: [2]i32) -> Status {
	b := (^Gl_Device)(d.backend)
	if !make_current(b) {return .Device_Lost}
	return .Ok if size_framebuffer((^Gl_Surface)(state.backend), size_px) == .None else .Device_Lost
}

_upload_impl :: proc(d: ^Device, list: ^draw.List) -> Status {
	b := (^Gl_Device)(d.backend)
	if len(list.uploads) == 0 {return .Ok}
	if b.owner == nil {
		// Nothing is bound yet, so no surface exists: an offscreen use, as
		// capture_list's order of calls never produces. Bind as offscreen.
		if bind(d, Offscreen_Target{}) != .None {return .Device_Lost}
	}
	if !make_current(b) {return .Device_Lost}
	for u in list.uploads {write_atlas(b, u)}
	return gl_status()
}

// Copies one upload into its atlas. GL counts a row's length in texels, so a
// stride that holds no whole number of texels goes up one row at a time.
write_atlas :: proc(b: ^Gl_Device, u: draw.Texture_Upload) {
	if u.rect.z == 0 || u.rect.w == 0 {return}
	format := ATLAS_FORMAT[u.atlas]
	texel := ATLAS_TEXEL_BYTES[u.atlas]
	gl.ActiveTexture(gl.TEXTURE0 + u32(len(Gl_Table) + int(u.atlas)))
	gl.BindTexture(gl.TEXTURE_2D_ARRAY, b.atlases[u.atlas])
	gl.PixelStorei(gl.UNPACK_ALIGNMENT, 1)
	if u.stride % texel == 0 {
		gl.PixelStorei(gl.UNPACK_ROW_LENGTH, i32(u.stride / texel))
		gl.TexSubImage3D(gl.TEXTURE_2D_ARRAY, 0, u.rect.x, u.rect.y, i32(u.page), u.rect.z, u.rect.w, 1, format.format, gl.UNSIGNED_BYTE, raw_data(u.pixels))
		gl.PixelStorei(gl.UNPACK_ROW_LENGTH, 0)
		return
	}
	for row in 0 ..< int(u.rect.w) {
		gl.TexSubImage3D(gl.TEXTURE_2D_ARRAY, 0, u.rect.x, u.rect.y + i32(row), i32(u.page), u.rect.z, 1, 1, format.format, gl.UNSIGNED_BYTE, raw_data(u.pixels[row * u.stride:]))
	}
}

_layer_create_impl :: proc(d: ^Device, state: ^Layer_State) -> Status {
	b := (^Gl_Device)(d.backend)
	if b.owner == nil || !make_current(b) {return .Device_Lost}
	layer := new(Gl_Layer)
	if layer == nil {return .Device_Lost}
	state.backend = layer
	gl.GenBuffers(1, &layer.buffer)
	gl.BindBuffer(gl.ARRAY_BUFFER, layer.buffer)
	gl.BufferData(gl.ARRAY_BUFFER, state.capacity * size_of(draw.Instance), nil, gl.STATIC_DRAW)
	return gl_status()
}

_layer_destroy_impl :: proc(d: ^Device, state: ^Layer_State) {
	b := (^Gl_Device)(d.backend)
	layer := (^Gl_Layer)(state.backend)
	if layer == nil {return}
	if layer.buffer != 0 && b.owner != nil && make_current(b) {gl.DeleteBuffers(1, &layer.buffer)}
	free(layer)
	state.backend = nil
}

_layer_write_impl :: proc(d: ^Device, state: ^Layer_State, first: int, instances: []draw.Instance) -> Status {
	b := (^Gl_Device)(d.backend)
	if !make_current(b) {return .Device_Lost}
	layer := (^Gl_Layer)(state.backend)
	gl.BindBuffer(gl.ARRAY_BUFFER, layer.buffer)
	gl.BufferSubData(gl.ARRAY_BUFFER, first * size_of(draw.Instance), len(instances) * size_of(draw.Instance), raw_data(instances))
	return gl_status()
}

_render_impl :: proc(d: ^Device, state: ^Surface_State, list: ^draw.List) -> Status {
	b := (^Gl_Device)(d.backend)
	sb := (^Gl_Surface)(state.backend)
	if sb.window != nil {b.window = sb.window}
	if !make_current(b) {return .Device_Lost}

	instance_count := min(len(list.instances), d.desc.max_instances)
	gl.BindBuffer(gl.ARRAY_BUFFER, b.instances)
	gl.BufferData(gl.ARRAY_BUFFER, d.desc.max_instances * size_of(draw.Instance), nil, gl.STREAM_DRAW)
	if instance_count > 0 {
		gl.BufferSubData(gl.ARRAY_BUFFER, 0, instance_count * size_of(draw.Instance), raw_data(list.instances))
	}
	clip_count := min(len(list.clips), b.tables[.Clips].capacity)
	write_table(b.tables[.Clips], mem.slice_to_bytes(list.clips[:clip_count]))
	xform_count := min(len(list.xforms), b.tables[.Xforms].capacity)
	for xform, i in list.xforms[:xform_count] {b.xforms[i] = {xform.scale, xform.offset.x, xform.offset.y, 0}}
	write_table(b.tables[.Xforms], mem.slice_to_bytes(b.xforms[:xform_count]))

	gl.BindFramebuffer(gl.FRAMEBUFFER, sb.framebuffer)
	gl.Viewport(0, 0, state.size_px.x, state.size_px.y)
	clear := [4]f32{f32(list.clear.r), f32(list.clear.g), f32(list.clear.b), 255} * (f32(list.clear.a) / (255 * 255))
	gl.ClearColor(clear.r, clear.g, clear.b, clear.a)
	gl.Clear(gl.COLOR_BUFFER_BIT)
	gl.UseProgram(b.program)
	gl.BindVertexArray(b.vertex_array)
	for table, kind in b.tables {
		gl.ActiveTexture(gl.TEXTURE0 + u32(kind))
		gl.BindTexture(gl.TEXTURE_BUFFER, table.texture)
	}
	for atlas, kind in b.atlases {
		gl.ActiveTexture(gl.TEXTURE0 + u32(len(Gl_Table) + int(kind)))
		gl.BindTexture(gl.TEXTURE_2D_ARRAY, atlas)
	}
	gl.Uniform2f(b.uniforms[.Target_Size], f32(state.size_px.x), f32(state.size_px.y))

	for cmd in list.cmds {
		switch c in cmd {
		case draw.Cmd_Instances:
			count := min(int(c.count), instance_count - int(c.first))
			if count <= 0 {continue}
			gl.Uniform1ui(b.uniforms[.Retained], 0)
			point_instances(b.instances, int(c.first))
			gl.DrawArraysInstanced(gl.TRIANGLE_STRIP, 0, 4, i32(count))
		case draw.Cmd_Retained:
			layer := synced_layer(d, c.layer)
			if layer == nil {continue}
			count := min(int(c.count), layer.capacity - int(c.first))
			if count <= 0 {continue}
			gl.Uniform1ui(b.uniforms[.Retained], 1)
			gl.Uniform1ui(b.uniforms[.Retained_Clip_Xform], u32(c.clip) | u32(c.xform) << 16)
			gl.Uniform1f(b.uniforms[.Retained_Opacity], c.opacity)
			point_instances((^Gl_Layer)(layer.backend).buffer, int(c.first))
			gl.DrawArraysInstanced(gl.TRIANGLE_STRIP, 0, 4, i32(count))
		}
	}

	if sb.window != nil {
		gl.BindFramebuffer(gl.READ_FRAMEBUFFER, sb.framebuffer)
		gl.BindFramebuffer(gl.DRAW_FRAMEBUFFER, 0)
		w, h := state.size_px.x, state.size_px.y
		// Row 0 of the frame is the top of the window, which GL stores last.
		gl.BlitFramebuffer(0, 0, w, h, 0, h, w, 0, gl.COLOR_BUFFER_BIT, gl.NEAREST)
		gl.BindFramebuffer(gl.FRAMEBUFFER, 0)
		if status := gl_status(); status != .Ok {return status}
		(b.owner.(Gl_Target)).swap(sb.window)
		return .Ok
	}
	gl.BindFramebuffer(gl.FRAMEBUFFER, 0)
	return gl_status()
}

// Points the four instance attributes at `buffer` from instance `first` on.
// GL 3.3 has no base instance, so each draw moves the pointers instead.
point_instances :: proc(buffer: u32, first: int) {
	STRIDE :: i32(size_of(draw.Instance))
	base := uintptr(first * size_of(draw.Instance))
	gl.BindBuffer(gl.ARRAY_BUFFER, buffer)
	gl.VertexAttribPointer(0, 4, gl.FLOAT, false, STRIDE, base + offset_of(draw.Instance, rect))
	gl.VertexAttribPointer(1, 4, gl.FLOAT, false, STRIDE, base + offset_of(draw.Instance, data))
	gl.VertexAttribIPointer(2, 4, gl.UNSIGNED_INT, STRIDE, base + offset_of(draw.Instance, color))
	gl.VertexAttribIPointer(3, 4, gl.UNSIGNED_INT, STRIDE, base + offset_of(draw.Instance, clip))
}

write_table :: proc(table: Gl_Buffer_Texture, bytes: []u8) {
	gl.BindBuffer(gl.TEXTURE_BUFFER, table.buffer)
	gl.BufferData(gl.TEXTURE_BUFFER, table.capacity * size_of([4]f32), nil, gl.STREAM_DRAW)
	if len(bytes) > 0 {gl.BufferSubData(gl.TEXTURE_BUFFER, 0, len(bytes), raw_data(bytes))}
}

_capture_impl :: proc(d: ^Device, state: ^Surface_State, allocator := context.allocator) -> (image.Image, Error) {
	b := (^Gl_Device)(d.backend)
	sb := (^Gl_Surface)(state.backend)
	if !make_current(b) {return {}, .Device_Lost}
	width, height := int(state.size_px.x), int(state.size_px.y)
	pixels, alloc_err := make([dynamic]u8, width * height * 4, allocator)
	if alloc_err != nil {return {}, .Out_Of_Memory}
	gl.BindFramebuffer(gl.READ_FRAMEBUFFER, sb.framebuffer)
	gl.PixelStorei(gl.PACK_ALIGNMENT, 1)
	gl.ReadPixels(0, 0, i32(width), i32(height), gl.RGBA, gl.UNSIGNED_BYTE, raw_data(pixels))
	gl.BindFramebuffer(gl.READ_FRAMEBUFFER, 0)
	if err := gl_error(.Device_Failed); err != .None {
		delete(pixels)
		return {}, err
	}
	return image.Image{width = width, height = height, channels = 4, depth = 8, pixels = pixels}, .None
}

// Drains the GL error queue. Any error is a lost device, the way every failed
// Direct3D call is.
gl_status :: proc() -> Status {
	return .Ok if gl_error(.Device_Lost) == .None else .Device_Lost
}

// Drains the GL error queue: exhausted memory, a lost context, or else
// `otherwise`, the calling procedure's own value.
gl_error :: proc(otherwise: Error) -> Error {
	result := Error.None
	for _ in 0 ..< 16 {
		code := gl.GetError()
		if code == gl.NO_ERROR {break}
		switch code {
		case gl.OUT_OF_MEMORY:
			result = .Out_Of_Memory
		case gl.CONTEXT_LOST:
			result = .Device_Lost
		case:
			if result == .None {result = otherwise}
		}
	}
	return result
}

// The attributes read color, color2, and param as four words, and clip, xform,
// page, kind, and flags as the first two of the next four.
#assert(offset_of(draw.Instance, color2) == offset_of(draw.Instance, color) + 4)
#assert(offset_of(draw.Instance, param) == offset_of(draw.Instance, color) + 8)
#assert(offset_of(draw.Instance, xform) == offset_of(draw.Instance, clip) + 2)
#assert(offset_of(draw.Instance, page) == offset_of(draw.Instance, clip) + 4)
#assert(offset_of(draw.Instance, kind) == offset_of(draw.Instance, clip) + 6)
#assert(offset_of(draw.Instance, flags) == offset_of(draw.Instance, clip) + 7)
