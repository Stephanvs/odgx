#+private
package gpu

import "core:image"
import "core:mem"
import win32 "core:sys/windows"
import "core:time"
import d3d11 "vendor:directx/d3d11"
import dxgi "vendor:directx/dxgi"
import "trellis:draw"

@(rodata)
VERTEX_SHADER := #load("shaders/ui_vs.dxbc")
@(rodata)
PIXEL_SHADER := #load("shaders/ui_ps.dxbc")

// The drivers device_create tries, in order, for each Adapter.
@(rodata)
ADAPTER_DRIVERS := [Adapter][]d3d11.DRIVER_TYPE {
	.Hardware = {.HARDWARE, .WARP},
	.Software = {.WARP},
}

// The per-frame tables the vertex shader reads, in register order t0, t1, t2.
Table :: enum {
	Instances,
	Clips,
	Xforms,
}

@(rodata)
TABLE_STRIDE := [Table]int {
	.Instances = size_of(draw.Instance),
	.Clips     = size_of(draw.Rect),
	.Xforms    = size_of(draw.Xform),
}

// draw.List holds at most this many clips and transforms.
TABLE_ENTRY_LIMIT :: 65_535

#assert(MAX_INSTANCES * size_of(draw.Instance) <= d3d11.REQ_RESOURCE_SIZE_IN_MEGABYTES_EXPRESSION_A_TERM * 1024 * 1024)

@(rodata)
ATLAS_FORMAT := [draw.Atlas_Kind]dxgi.FORMAT {
	.Mono  = .R8_UNORM,
	.Color = .R8G8B8A8_UNORM,
}

TARGET_FORMAT :: dxgi.FORMAT.B8G8R8A8_UNORM
SWAP_CHAIN_FLAGS :: dxgi.SWAP_CHAIN{.FRAME_LATENCY_WAITABLE_OBJECT}

// The cbuffer `Draw` of ui.hlsl, rewritten before each instanced draw.
Draw_Constants :: struct {
	target_size:         [2]f32,
	first_instance:      u32,
	retained:            b32, // a Cmd_Retained: retained_clip_xform replaces each instance's indices
	retained_clip_xform: u32, // clip in bits 0..15, xform in bits 16..31
	retained_opacity:    f32, // a Cmd_Retained's opacity, applied to each instance as draw.fade does
	_:                   [2]u32,
}
#assert(size_of(Draw_Constants) == 32)

Structured_Buffer :: struct {
	buffer:   ^d3d11.IBuffer,
	view:     ^d3d11.IShaderResourceView,
	capacity: int, // elements
}

Atlas :: struct {
	texture: ^d3d11.ITexture2D,
	view:    ^d3d11.IShaderResourceView,
}

D3D11_Device :: struct {
	device:        ^d3d11.IDevice,
	ctx:           ^d3d11.IDeviceContext,
	factory:       ^dxgi.IFactory2,
	vertex_shader: ^d3d11.IVertexShader,
	pixel_shader:  ^d3d11.IPixelShader,
	blend:         ^d3d11.IBlendState,
	rasterizer:    ^d3d11.IRasterizerState,
	sampler:       ^d3d11.ISamplerState,
	constants:     ^d3d11.IBuffer,
	tables:        [Table]Structured_Buffer,
	atlases:       [draw.Atlas_Kind]Atlas,
	// Created with the first window surface, so an offscreen device never loads
	// it. It belongs to no Direct3D device: a surface that moves to another
	// device keeps its target and visual on it.
	composition:   ^IDCompositionDevice,
}

// One retained layer's instances: a default-usage structured buffer, rewritten
// by dirty range with UpdateSubresource.
D3D11_Layer :: struct {
	buffer: ^d3d11.IBuffer,
	view:   ^d3d11.IShaderResourceView,
}

D3D11_Surface :: struct {
	swap_chain: ^dxgi.ISwapChain2, // nil for an offscreen target
	target:     ^d3d11.ITexture2D, // what render draws into: the back buffer or the offscreen texture
	view:       ^d3d11.IRenderTargetView,
	// Composition only: the window's target, the visual that shows the swap
	// chain, and the composition device both live on. A surface that moved from
	// another device shares all three with the surface it moved from.
	window:      ^IDCompositionTarget,
	visual:      ^IDCompositionVisual,
	composition: ^IDCompositionDevice,
	// A moved surface whose first frame has not been presented yet: the visual
	// still shows the old surface's swap chain. `waitable` says when the first
	// present has reached the compositor.
	takes_over:  bool,
	waitable:    win32.HANDLE,
	// Composition only. A resize scales the visual at once, so the frame on
	// screen fills the new size. Each present carries the inverse of that scale
	// as the swap chain's own matrix, so a frame shows at 1:1 the moment it
	// arrives. Neither change waits for the other, and no composed frame mixes
	// a new scale with an old frame.
	stretch:    [2]f32, // the visual's scale
	shown:      Shown_Frame,
}

// The last frame presented to a composition swap chain.
Shown_Frame :: struct {
	size_px: [2]i32, // 0 before the first present
	undo:    [2]f32, // the scale it was presented with: the inverse of the visual's at that time
}

@(rodata)
SWAP_CHAIN_ALPHA := [Presentation]dxgi.ALPHA_MODE {
	.Offscreen   = .UNSPECIFIED,
	.Window      = .IGNORE,
	.Composition = .PREMULTIPLIED,
}

_device_create_impl :: proc(d: ^Device) -> Error {
	b := new(D3D11_Device)
	if b == nil {return .Out_Of_Memory}
	d.backend = b
	lap := time.tick_now()
	err := create_device(b, d.desc, &d.adapter)
	d.created_in[.Device] = time.tick_lap_time(&lap)
	if err == .None {err = create_pipeline(b)}
	d.created_in[.Pipeline] = time.tick_lap_time(&lap)
	if err == .None {err = create_tables(b, d.desc.max_instances)}
	d.created_in[.Buffers] = time.tick_lap_time(&lap)
	for kind in draw.Atlas_Kind {
		if err == .None {err = create_atlas(b, d, kind)}
	}
	d.created_in[.Atlases] = time.tick_lap_time(&lap)
	if err != .None {_device_destroy_impl(d)}
	return err
}

_device_destroy_impl :: proc(d: ^Device) {
	b := (^D3D11_Device)(d.backend)
	if b == nil {return}
	if b.ctx != nil {b.ctx->ClearState()}
	for &atlas in b.atlases {
		release(&atlas.view)
		release(&atlas.texture)
	}
	for &table in b.tables {
		release(&table.view)
		release(&table.buffer)
	}
	release(&b.composition)
	release(&b.constants)
	release(&b.sampler)
	release(&b.rasterizer)
	release(&b.blend)
	release(&b.pixel_shader)
	release(&b.vertex_shader)
	release(&b.factory)
	release(&b.ctx)
	release(&b.device)
	free(b)
	d.backend = nil
}

create_device :: proc(b: ^D3D11_Device, desc: Device_Desc, adapter_used: ^Adapter) -> Error {
	levels := [1]d3d11.FEATURE_LEVEL{._11_0}
	hr: win32.HRESULT
	found: for driver in ADAPTER_DRIVERS[desc.adapter] {
		// The debug layer exists only where the Graphics Tools are installed; without it, run plain.
		for debug in ([]bool{true, false} if desc.debug else []bool{false}) {
			flags := d3d11.CREATE_DEVICE_FLAGS{.BGRA_SUPPORT}
			if debug {flags += {.DEBUG}}
			hr = d3d11.CreateDevice(nil, driver, nil, flags, &levels[0], 1, d3d11.SDK_VERSION, &b.device, nil, &b.ctx)
			if hr >= 0 {
				adapter_used^ = .Hardware if driver == .HARDWARE else .Software
				break found
			}
		}
	}
	if b.device == nil {return error_of(hr, .No_Adapter)}

	dxgi_device: ^dxgi.IDevice
	if hr = b.device->QueryInterface(dxgi.IDevice_UUID, (^rawptr)(&dxgi_device)); hr < 0 {return error_of(hr, .Device_Failed)}
	defer dxgi_device->Release()
	adapter: ^dxgi.IAdapter
	if hr = dxgi_device->GetAdapter(&adapter); hr < 0 {return error_of(hr, .Device_Failed)}
	defer adapter->Release()
	if hr = adapter->GetParent(dxgi.IFactory2_UUID, (^rawptr)(&b.factory)); hr < 0 {return error_of(hr, .Device_Failed)}
	return .None
}

create_pipeline :: proc(b: ^D3D11_Device) -> Error {
	if hr := b.device->CreateVertexShader(raw_data(VERTEX_SHADER), len(VERTEX_SHADER), nil, &b.vertex_shader); hr < 0 {return error_of(hr, .Shader_Failed)}
	if hr := b.device->CreatePixelShader(raw_data(PIXEL_SHADER), len(PIXEL_SHADER), nil, &b.pixel_shader); hr < 0 {return error_of(hr, .Shader_Failed)}

	blend := d3d11.BLEND_DESC{}
	blend.RenderTarget[0] = {
		BlendEnable           = true,
		SrcBlend              = .ONE,
		DestBlend             = .INV_SRC_ALPHA,
		BlendOp               = .ADD,
		SrcBlendAlpha         = .ONE,
		DestBlendAlpha        = .INV_SRC_ALPHA,
		BlendOpAlpha          = .ADD,
		RenderTargetWriteMask = 0xF,
	}
	if hr := b.device->CreateBlendState(&blend, &b.blend); hr < 0 {return error_of(hr, .Device_Failed)}

	rasterizer := d3d11.RASTERIZER_DESC {
		FillMode = .SOLID,
		CullMode = .NONE,
	}
	if hr := b.device->CreateRasterizerState(&rasterizer, &b.rasterizer); hr < 0 {return error_of(hr, .Device_Failed)}

	sampler := d3d11.SAMPLER_DESC {
		Filter         = .MIN_MAG_MIP_LINEAR,
		AddressU       = .CLAMP,
		AddressV       = .CLAMP,
		AddressW       = .CLAMP,
		ComparisonFunc = .NEVER,
	}
	if hr := b.device->CreateSamplerState(&sampler, &b.sampler); hr < 0 {return error_of(hr, .Device_Failed)}

	constants := d3d11.BUFFER_DESC {
		ByteWidth      = size_of(Draw_Constants),
		Usage          = .DYNAMIC,
		BindFlags      = {.CONSTANT_BUFFER},
		CPUAccessFlags = {.WRITE},
	}
	if hr := b.device->CreateBuffer(&constants, nil, &b.constants); hr < 0 {return error_of(hr, .Device_Failed)}
	return .None
}

create_tables :: proc(b: ^D3D11_Device, max_instances: int) -> Error {
	capacity := [Table]int {
		.Instances = max_instances,
		.Clips     = TABLE_ENTRY_LIMIT,
		.Xforms    = TABLE_ENTRY_LIMIT,
	}
	for &table, kind in b.tables {
		desc := d3d11.BUFFER_DESC {
			ByteWidth           = u32(capacity[kind] * TABLE_STRIDE[kind]),
			Usage               = .DYNAMIC,
			BindFlags           = {.SHADER_RESOURCE},
			CPUAccessFlags      = {.WRITE},
			MiscFlags           = {.BUFFER_STRUCTURED},
			StructureByteStride = u32(TABLE_STRIDE[kind]),
		}
		if hr := b.device->CreateBuffer(&desc, nil, &table.buffer); hr < 0 {return error_of(hr, .Device_Failed)}
		// From the buffer as created, so render never copies more than it holds.
		table.capacity = int(desc.ByteWidth) / TABLE_STRIDE[kind]
		view := d3d11.SHADER_RESOURCE_VIEW_DESC {
			Format        = .UNKNOWN,
			ViewDimension = .BUFFER,
		}
		view.Buffer.NumElements = u32(table.capacity)
		if hr := b.device->CreateShaderResourceView(table.buffer, &view, &table.view); hr < 0 {return error_of(hr, .Device_Failed)}
	}
	return .None
}

create_atlas :: proc(b: ^D3D11_Device, d: ^Device, kind: draw.Atlas_Kind) -> Error {
	page_size, pages := atlas_shape(d.desc, kind)
	atlas := &b.atlases[kind]
	desc := d3d11.TEXTURE2D_DESC {
		Width      = u32(page_size),
		Height     = u32(page_size),
		MipLevels  = 1,
		ArraySize  = u32(pages),
		Format     = ATLAS_FORMAT[kind],
		SampleDesc = {Count = 1},
		Usage      = .DEFAULT,
		BindFlags  = {.SHADER_RESOURCE},
	}
	if hr := b.device->CreateTexture2D(&desc, nil, &atlas.texture); hr < 0 {return error_of(hr, .Device_Failed)}
	// An explicit array view, so a one-page atlas still binds as Texture2DArray.
	view := d3d11.SHADER_RESOURCE_VIEW_DESC {
		Format        = ATLAS_FORMAT[kind],
		ViewDimension = .TEXTURE2DARRAY,
	}
	view.Texture2DArray = {MipLevels = 1, ArraySize = u32(pages)}
	if hr := b.device->CreateShaderResourceView(atlas.texture, &view, &atlas.view); hr < 0 {return error_of(hr, .Device_Failed)}
	return .None
}

_surface_create_impl :: proc(d: ^Device, state: ^Surface_State) -> Error {
	b := (^D3D11_Device)(d.backend)
	sb := new(D3D11_Surface)
	if sb == nil {return .Out_Of_Memory}
	state.backend = sb
	err := Error.None
	switch t in state.target {
	case Offscreen_Target:
		state.presentation = .Offscreen
		err = create_offscreen_target(b, sb, state.size_px)
	case Hwnd_Target:
		state.presentation = .Composition
		err = create_swap_chain(b, sb, t, state.size_px, .Composition)
		// Where composition cannot be set up, the window gets a swap chain of its own.
		if err == .Surface_Failed {
			release_surface(b, sb)
			state.presentation = .Window
			err = create_swap_chain(b, sb, t, state.size_px, .Window)
		}
	case Metal_Layer_Target, Gl_Target:
		err = .Surface_Failed
	}
	if err != .None {_surface_destroy_impl(d, state)}
	return err
}

_surface_move_impl :: proc(from: ^Device, old: ^Surface_State, to: ^Device, state: ^Surface_State) -> Error {
	b := (^D3D11_Device)(to.backend)
	sb := new(D3D11_Surface)
	if sb == nil {return .Out_Of_Memory}
	state.backend = sb
	err := create_swap_chain(b, sb, state.target.(Hwnd_Target), state.size_px, .Composition, (^D3D11_Surface)(old.backend))
	if err != .None {_surface_destroy_impl(to, state)}
	return err
}

_surface_destroy_impl :: proc(d: ^Device, state: ^Surface_State) {
	b := (^D3D11_Device)(d.backend)
	sb := (^D3D11_Surface)(state.backend)
	if sb == nil {return}
	release_surface(b, sb)
	free(sb)
	state.backend = nil
}

// Releases everything the surface holds and leaves it zeroed.
release_surface :: proc(b: ^D3D11_Device, sb: ^D3D11_Surface) {
	b.ctx->OMSetRenderTargets(0, nil, nil)
	release_frame_views(sb)
	release(&sb.visual)
	release(&sb.window)
	release(&sb.composition)
	release(&sb.swap_chain)
	if sb.waitable != nil {win32.CloseHandle(sb.waitable)}
	sb^ = {}
}

_surface_resize_impl :: proc(d: ^Device, state: ^Surface_State, size_px: [2]i32) -> Status {
	b := (^D3D11_Device)(d.backend)
	sb := (^D3D11_Surface)(state.backend)
	// ResizeBuffers fails while anything still refers to the old buffers.
	b.ctx->OMSetRenderTargets(0, nil, nil)
	release_frame_views(sb)
	if sb.swap_chain == nil {
		return .Ok if create_offscreen_target(b, sb, size_px) == .None else .Device_Lost
	}
	if sb.visual != nil {
		if status := stretch_shown_frame(b, sb, size_px); status != .Ok {return status}
	}
	b.ctx->Flush()
	hr := sb.swap_chain->ResizeBuffers(0, u32(size_px.x), u32(size_px.y), .UNKNOWN, SWAP_CHAIN_FLAGS)
	if hr < 0 {return status_of(hr)}
	return .Ok if create_back_buffer_views(b, sb) == .None else .Device_Lost
}

// Scales the visual so that the frame on screen fills `size_px`, and commits
// that at once: the compositor shows it before the next frame is rendered.
stretch_shown_frame :: proc(b: ^D3D11_Device, sb: ^D3D11_Surface, size_px: [2]i32) -> Status {
	if sb.shown.size_px.x == 0 || sb.shown.size_px.y == 0 {return .Ok}
	on_screen := [2]f32{f32(sb.shown.size_px.x), f32(sb.shown.size_px.y)} * sb.shown.undo
	sb.stretch = [2]f32{f32(size_px.x), f32(size_px.y)} / on_screen
	scale := dxgi.MATRIX_3X2_F {
		_11 = sb.stretch.x,
		_22 = sb.stretch.y,
	}
	if hr := sb.visual->SetTransform(&scale); hr < 0 {return status_of(hr)}
	return status_of(sb.composition->Commit())
}

create_offscreen_target :: proc(b: ^D3D11_Device, sb: ^D3D11_Surface, size_px: [2]i32) -> Error {
	desc := d3d11.TEXTURE2D_DESC {
		Width      = u32(size_px.x),
		Height     = u32(size_px.y),
		MipLevels  = 1,
		ArraySize  = 1,
		Format     = TARGET_FORMAT,
		SampleDesc = {Count = 1},
		Usage      = .DEFAULT,
		BindFlags  = {.RENDER_TARGET},
	}
	if hr := b.device->CreateTexture2D(&desc, nil, &sb.target); hr < 0 {return error_of(hr, .Surface_Failed)}
	if hr := b.device->CreateRenderTargetView(sb.target, nil, &sb.view); hr < 0 {return error_of(hr, .Surface_Failed)}
	return .None
}

// A flip-model swap chain: two B8G8R8A8_UNORM buffers with no sRGB view, a
// frame-latency waitable, and a maximum latency of one frame. For .Composition
// it is made for composition, with premultiplied alpha, and a visual of the
// window's composition target shows it; for .Window it is bound to the window.
// Flip-sequential, not flip-discard: only a sequential swap chain lets the
// presented buffer be read, so capture reads it there and render copies nothing.
// With `shown_by`, the surface of another device that the window shows, the new
// swap chain shares that surface's target and visual, and takes the visual over
// at its first present.
create_swap_chain :: proc(b: ^D3D11_Device, sb: ^D3D11_Surface, target: Hwnd_Target, size_px: [2]i32, presentation: Presentation, shown_by: ^D3D11_Surface = nil) -> Error {
	hwnd := dxgi.HWND(target.hwnd)
	desc := dxgi.SWAP_CHAIN_DESC1 {
		Width       = u32(size_px.x),
		Height      = u32(size_px.y),
		Format      = TARGET_FORMAT,
		SampleDesc  = {Count = 1},
		BufferUsage = {.RENDER_TARGET_OUTPUT},
		BufferCount = 2,
		Scaling     = .STRETCH,
		SwapEffect  = .FLIP_SEQUENTIAL,
		AlphaMode   = SWAP_CHAIN_ALPHA[presentation],
		Flags       = SWAP_CHAIN_FLAGS,
	}
	swap_chain: ^dxgi.ISwapChain1
	hr: win32.HRESULT
	if presentation == .Composition {
		if b.composition == nil && shown_by == nil {
			if hr = DCompositionCreateDevice2(nil, IDCompositionDevice_UUID, (^rawptr)(&b.composition)); hr < 0 {return error_of(hr, .Surface_Failed)}
		}
		hr = b.factory->CreateSwapChainForComposition((^dxgi.IUnknown)(b.device), &desc, nil, &swap_chain)
	} else {
		hr = b.factory->CreateSwapChainForHwnd((^dxgi.IUnknown)(b.device), hwnd, &desc, nil, nil, &swap_chain)
	}
	if hr < 0 {return error_of(hr, .Surface_Failed)}
	defer swap_chain->Release()
	if hr = swap_chain->QueryInterface(dxgi.ISwapChain2_UUID, (^rawptr)(&sb.swap_chain)); hr < 0 {return error_of(hr, .Surface_Failed)}
	if hr = sb.swap_chain->SetMaximumFrameLatency(1); hr < 0 {return error_of(hr, .Surface_Failed)}
	if presentation == .Composition && shown_by != nil {
		sb.composition, sb.window, sb.visual = shown_by.composition, shown_by.window, shown_by.visual
		sb.composition->AddRef()
		sb.window->AddRef()
		sb.visual->AddRef()
		sb.waitable = sb.swap_chain->GetFrameLatencyWaitableObject()
		if sb.waitable == nil {return .Surface_Failed}
		// The waitable starts signaled. Taken now, it next signals once the first present reached the compositor.
		win32.WaitForSingleObject(sb.waitable, 0)
		sb.takes_over = true
		// Until the first present, a resize stretches the old surface's frame.
		sb.stretch, sb.shown = shown_by.stretch, shown_by.shown
	} else if presentation == .Composition {
		sb.composition = b.composition
		sb.composition->AddRef()
		// Topmost: above anything GDI draws into the window.
		if hr = sb.composition->CreateTargetForHwnd(hwnd, true, &sb.window); hr < 0 {return error_of(hr, .Surface_Failed)}
		if hr = sb.composition->CreateVisual(&sb.visual); hr < 0 {return error_of(hr, .Surface_Failed)}
		if hr = sb.visual->SetContent((^win32.IUnknown)(sb.swap_chain)); hr < 0 {return error_of(hr, .Surface_Failed)}
		if hr = sb.window->SetRoot(sb.visual); hr < 0 {return error_of(hr, .Surface_Failed)}
		if hr = sb.composition->Commit(); hr < 0 {return error_of(hr, .Surface_Failed)}
		sb.stretch = {1, 1}
		sb.shown.undo = {1, 1}
	} else {
		b.factory->MakeWindowAssociation(hwnd, {.NO_ALT_ENTER})
	}
	return create_back_buffer_views(b, sb)
}

create_back_buffer_views :: proc(b: ^D3D11_Device, sb: ^D3D11_Surface) -> Error {
	if hr := sb.swap_chain->GetBuffer(0, d3d11.ITexture2D_UUID, (^rawptr)(&sb.target)); hr < 0 {return error_of(hr, .Surface_Failed)}
	if hr := b.device->CreateRenderTargetView(sb.target, nil, &sb.view); hr < 0 {return error_of(hr, .Surface_Failed)}
	return .None
}

release_frame_views :: proc(sb: ^D3D11_Surface) {
	release(&sb.view)
	release(&sb.target)
}

_upload_impl :: proc(d: ^Device, list: ^draw.List) -> Status {
	b := (^D3D11_Device)(d.backend)
	for u in list.uploads {
		if u.rect.z == 0 || u.rect.w == 0 {continue}
		box := d3d11.BOX {
			left   = u32(u.rect.x),
			top    = u32(u.rect.y),
			right  = u32(u.rect.x + u.rect.z),
			bottom = u32(u.rect.y + u.rect.w),
			back   = 1,
		}
		subresource := d3d11.CalcSubresource(0, u32(u.page), 1)
		b.ctx->UpdateSubresource(b.atlases[u.atlas].texture, subresource, &box, raw_data(u.pixels), u32(u.stride), 0)
	}
	return .Ok
}

_layer_create_impl :: proc(d: ^Device, state: ^Layer_State) -> Status {
	b := (^D3D11_Device)(d.backend)
	layer := new(D3D11_Layer)
	if layer == nil {return .Device_Lost}
	state.backend = layer
	desc := d3d11.BUFFER_DESC {
		ByteWidth           = u32(state.capacity * size_of(draw.Instance)),
		Usage               = .DEFAULT,
		BindFlags           = {.SHADER_RESOURCE},
		MiscFlags           = {.BUFFER_STRUCTURED},
		StructureByteStride = size_of(draw.Instance),
	}
	if hr := b.device->CreateBuffer(&desc, nil, &layer.buffer); hr < 0 {return status_of(hr)}
	view := d3d11.SHADER_RESOURCE_VIEW_DESC {
		Format        = .UNKNOWN,
		ViewDimension = .BUFFER,
	}
	view.Buffer.NumElements = u32(state.capacity)
	if hr := b.device->CreateShaderResourceView(layer.buffer, &view, &layer.view); hr < 0 {return status_of(hr)}
	return .Ok
}

_layer_destroy_impl :: proc(d: ^Device, state: ^Layer_State) {
	layer := (^D3D11_Layer)(state.backend)
	if layer == nil {return}
	release(&layer.view)
	release(&layer.buffer)
	free(layer)
	state.backend = nil
}

_layer_write_impl :: proc(d: ^Device, state: ^Layer_State, first: int, instances: []draw.Instance) -> Status {
	b := (^D3D11_Device)(d.backend)
	layer := (^D3D11_Layer)(state.backend)
	box := d3d11.BOX {
		left   = u32(first * size_of(draw.Instance)),
		right  = u32((first + len(instances)) * size_of(draw.Instance)),
		bottom = 1,
		back   = 1,
	}
	b.ctx->UpdateSubresource(layer.buffer, 0, &box, raw_data(instances), 0, 0)
	return .Ok
}

_render_impl :: proc(d: ^Device, state: ^Surface_State, list: ^draw.List) -> Status {
	b := (^D3D11_Device)(d.backend)
	sb := (^D3D11_Surface)(state.backend)
	ctx := b.ctx

	instance_count := min(len(list.instances), b.tables[.Instances].capacity)
	write_table(b, .Instances, mem.slice_to_bytes(list.instances[:instance_count])) or_return
	write_table(b, .Clips, mem.slice_to_bytes(list.clips[:])) or_return
	write_table(b, .Xforms, mem.slice_to_bytes(list.xforms[:])) or_return

	clear := [4]f32{f32(list.clear.r), f32(list.clear.g), f32(list.clear.b), 255} * (f32(list.clear.a) / (255 * 255))
	ctx->OMSetRenderTargets(1, &sb.view, nil)
	ctx->ClearRenderTargetView(sb.view, &clear)
	viewport := d3d11.VIEWPORT {
		Width    = f32(state.size_px.x),
		Height   = f32(state.size_px.y),
		MaxDepth = 1,
	}
	ctx->RSSetViewports(1, &viewport)
	ctx->RSSetState(b.rasterizer)
	ctx->OMSetBlendState(b.blend, nil, 0xFFFF_FFFF)
	ctx->IASetInputLayout(nil)
	ctx->IASetPrimitiveTopology(.TRIANGLESTRIP)
	ctx->VSSetShader(b.vertex_shader, nil, 0)
	ctx->PSSetShader(b.pixel_shader, nil, 0)
	ctx->VSSetConstantBuffers(0, 1, &b.constants)
	tables := [Table]^d3d11.IShaderResourceView{}
	for table, kind in b.tables {tables[kind] = table.view}
	ctx->VSSetShaderResources(0, len(tables), &tables[Table(0)])
	atlases := [draw.Atlas_Kind]^d3d11.IShaderResourceView{}
	for atlas, kind in b.atlases {atlases[kind] = atlas.view}
	ctx->PSSetShaderResources(3, len(atlases), &atlases[draw.Atlas_Kind(0)])
	ctx->PSSetSamplers(0, 1, &b.sampler)

	target_size := [2]f32{f32(state.size_px.x), f32(state.size_px.y)}
	for cmd in list.cmds {
		switch c in cmd {
		case draw.Cmd_Instances:
			first := int(c.first)
			count := min(int(c.count), instance_count - first)
			if count <= 0 {continue}
			constants := Draw_Constants {
				target_size    = target_size,
				first_instance = c.first,
			}
			write_buffer(b, b.constants, mem.ptr_to_bytes(&constants)) or_return
			ctx->DrawInstanced(4, u32(count), 0, 0)
		case draw.Cmd_Retained:
			layer := synced_layer(d, c.layer)
			if layer == nil {continue}
			count := min(int(c.count), layer.capacity - int(c.first))
			if count <= 0 {continue}
			constants := Draw_Constants {
				target_size         = target_size,
				first_instance      = c.first,
				retained            = true,
				retained_clip_xform = u32(c.clip) | u32(c.xform) << 16,
				retained_opacity    = c.opacity,
			}
			write_buffer(b, b.constants, mem.ptr_to_bytes(&constants)) or_return
			ctx->VSSetShaderResources(0, 1, &(^D3D11_Layer)(layer.backend).view)
			ctx->DrawInstanced(4, u32(count), 0, 0)
			ctx->VSSetShaderResources(0, 1, &b.tables[.Instances].view)
		}
	}

	if sb.swap_chain == nil {return .Ok}
	if sb.visual != nil {
		undo := [2]f32{1, 1} / sb.stretch
		// A moved surface's `shown` is the old swap chain's; its own has no matrix yet.
		if undo != sb.shown.undo || sb.takes_over {
			scale := dxgi.MATRIX_3X2_F {
				_11 = undo.x,
				_22 = undo.y,
			}
			if hr := sb.swap_chain->SetMatrixTransform(&scale); hr < 0 {return status_of(hr)}
		}
		sb.shown = {state.size_px, undo}
	}
	hr := sb.swap_chain->Present(1, {})
	if hr == dxgi.STATUS_OCCLUDED {return .Occluded}
	if hr >= 0 && sb.takes_over {return take_over_visual(sb)}
	return status_of(hr)
}

// The longest a moved surface's first present may take to reach the
// compositor. A display that sends no refresh may never signal it, and nobody
// sees that display anyway.
TAKE_OVER_WAIT_MS :: 100

// Shows a moved surface's swap chain in the window's visual once its first
// present has reached the compositor. That present carried the inverse of the
// visual's scale, so the frame shows at 1:1. Changing the content before then
// shows nothing for a composition pass: the FF1 prototype saw black in 7 of 80
// moves without the wait, and none in 80 with it.
take_over_visual :: proc(sb: ^D3D11_Surface) -> Status {
	win32.WaitForSingleObject(sb.waitable, TAKE_OVER_WAIT_MS)
	if hr := sb.visual->SetContent((^win32.IUnknown)(sb.swap_chain)); hr < 0 {return status_of(hr)}
	if hr := sb.composition->Commit(); hr < 0 {return status_of(hr)}
	sb.takes_over = false
	return .Ok
}

write_table :: proc(b: ^D3D11_Device, table: Table, bytes: []u8) -> Status {
	if len(bytes) == 0 {return .Ok}
	return write_buffer(b, b.tables[table].buffer, bytes)
}

write_buffer :: proc(b: ^D3D11_Device, buffer: ^d3d11.IBuffer, bytes: []u8) -> Status {
	mapped: d3d11.MAPPED_SUBRESOURCE
	if hr := b.ctx->Map(buffer, 0, .WRITE_DISCARD, {}, &mapped); hr < 0 {return status_of(hr)}
	mem.copy(mapped.pData, raw_data(bytes), len(bytes))
	b.ctx->Unmap(buffer, 0)
	return .Ok
}

_capture_impl :: proc(d: ^Device, state: ^Surface_State, allocator := context.allocator) -> (image.Image, Error) {
	b := (^D3D11_Device)(d.backend)
	sb := (^D3D11_Surface)(state.backend)
	source := sb.target
	if sb.swap_chain != nil {
		// A present rotates the swap chain's buffers: buffer 0 is the next
		// frame's, and the frame on screen is buffer 1, which may be read.
		if hr := sb.swap_chain->GetBuffer(1, d3d11.ITexture2D_UUID, (^rawptr)(&source)); hr < 0 {return {}, error_of(hr, .Device_Failed)}
	}
	defer if source != sb.target {source->Release()}
	desc: d3d11.TEXTURE2D_DESC
	source->GetDesc(&desc)
	desc.Usage = .STAGING
	desc.BindFlags = {}
	desc.CPUAccessFlags = {.READ}
	desc.MiscFlags = {}
	staging: ^d3d11.ITexture2D
	if hr := b.device->CreateTexture2D(&desc, nil, &staging); hr < 0 {return {}, error_of(hr, .Device_Failed)}
	defer staging->Release()
	b.ctx->CopyResource(staging, source)
	mapped: d3d11.MAPPED_SUBRESOURCE
	if hr := b.ctx->Map(staging, 0, .READ, {}, &mapped); hr < 0 {return {}, error_of(hr, .Device_Failed)}
	defer b.ctx->Unmap(staging, 0)

	width, height := int(desc.Width), int(desc.Height)
	pixels, alloc_err := make([dynamic]u8, width * height * 4, allocator)
	if alloc_err != nil {return {}, .Out_Of_Memory}
	rows := ([^]u8)(mapped.pData)
	for y in 0 ..< height {
		row := rows[y * int(mapped.RowPitch):][:width * 4]
		for x in 0 ..< width {
			bgra := row[x * 4:][:4]
			pixels[(y * width + x) * 4 + 0] = bgra[2]
			pixels[(y * width + x) * 4 + 1] = bgra[1]
			pixels[(y * width + x) * 4 + 2] = bgra[0]
			pixels[(y * width + x) * 4 + 3] = bgra[3]
		}
	}
	return image.Image{width = width, height = height, channels = 4, depth = 8, pixels = pixels}, .None
}

// For the procedures that return a Status, every failed call is a lost device:
// DXGI_ERROR_DEVICE_REMOVED and DXGI_ERROR_DEVICE_RESET are the ones a running
// program meets, and the host's answer to any failure is to recreate the device.
status_of :: proc(hr: win32.HRESULT) -> Status {
	return .Ok if hr >= 0 else .Device_Lost
}

// For the procedures that return an Error, what a failed call means: a lost
// device, exhausted memory, or else `otherwise`, the calling procedure's own value.
error_of :: proc(hr: win32.HRESULT, otherwise: Error) -> Error {
	switch hr {
	case dxgi.ERROR_DEVICE_REMOVED, dxgi.ERROR_DEVICE_RESET:
		return .Device_Lost
	case E_OUTOFMEMORY:
		return .Out_Of_Memory
	}
	return otherwise
}

// win32.E_OUTOFMEMORY is untyped and too large for an HRESULT.
E_OUTOFMEMORY :: transmute(win32.HRESULT)u32(win32.E_OUTOFMEMORY)

release :: proc(object: ^^$T) {
	if object^ != nil {
		object^->Release()
		object^ = nil
	}
}
